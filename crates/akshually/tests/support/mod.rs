//! Run the `akshually` binary as a subprocess against a fake app: the test binds the socket in a
//! temp dir, answers each connection with the reply it scripted, and records the requests it got.
//! What the real app does with a request is the backend's, and `backend/test/e2e/cli_test.exs`
//! pins the binary against the real backend; here the CLI's own side is pinned.

#![allow(dead_code)] // Each test binary uses part of the harness.

pub(crate) mod fixtures;

use std::collections::HashMap;
use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixListener;
use std::path::Path;
use std::process::{Child, Command, Output, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde_json::{Value, json};

use akshually::Paths;
use fixtures::{TestDirs, wait_until};

pub(crate) const TIMEOUT: Duration = Duration::from_secs(10);

/// The Pull Request the co-review tests name.
pub(crate) const PR_URL: &str = "https://forge.test/acme/web/pull/7";

/// The protocol version the CLI speaks.
pub(crate) const PROTOCOL: u32 = akshually::ipc::proto::VERSION;

/// What the fake app answers a request with.
#[derive(Clone, Debug)]
pub(crate) enum Answer {
    /// `{"v":3,"ok":body}`.
    Ok(Value),
    /// `{"v":3,"err":{"code":code,"message":message}}`.
    Err(&'static str, &'static str),
    /// This line, as it is.
    Raw(String),
    /// Closes the connection without a word, as an app that restarts does.
    Hangup,
}

/// An app on the socket of its own temp dir. It answers every request with an empty `ok` unless
/// told otherwise (a `draft` with the Thread `T1`), and a `review` it answers with an outcome it
/// then waits for the acknowledgement of, as the backend does.
pub(crate) struct FakeApp {
    pub dirs: TestDirs,
    requests: Arc<Mutex<Vec<Value>>>,
    served: Arc<AtomicUsize>,
}

impl FakeApp {
    pub(crate) fn start() -> Self {
        Self::answering(vec![])
    }

    /// An app that answers the request with each `op` as given.
    pub(crate) fn answering(answers: Vec<(&str, Answer)>) -> Self {
        let dirs = TestDirs::new();
        let paths = paths(&dirs);
        std::fs::create_dir_all(&paths.runtime).expect("create the runtime dir");
        let listener = UnixListener::bind(paths.socket()).expect("bind the socket");
        let answers: HashMap<String, Answer> = answers.into_iter().map(|(op, a)| (op.to_owned(), a)).collect();
        let (requests, served) = (Arc::new(Mutex::new(Vec::new())), Arc::new(AtomicUsize::new(0)));
        let (log, count) = (requests.clone(), served.clone());
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(stream) = stream else { return };
                let (answers, log, count) = (answers.clone(), log.clone(), count.clone());
                std::thread::spawn(move || {
                    serve(stream, &answers, &log);
                    count.fetch_add(1, Ordering::SeqCst);
                });
            }
        });
        FakeApp { dirs, requests, served }
    }

    pub(crate) fn paths(&self) -> Paths {
        paths(&self.dirs)
    }

    /// `akshually args` in `cwd`, which must find this app rather than launch one.
    pub(crate) fn akshually(&self, cwd: &Path, args: &[&str]) -> Command {
        self.akshually_at(Path::new(env!("CARGO_BIN_EXE_akshually")), cwd, args)
    }

    /// `akshually`, running the binary at `program`, such as a copy installed for an update.
    pub(crate) fn akshually_at(&self, program: &Path, cwd: &Path, args: &[&str]) -> Command {
        let mut cmd = akshually_at(program, &self.dirs, cwd, args);
        cmd.env("AKSHUALLY_NO_LAUNCH", "1");
        cmd
    }

    /// Runs `akshually args` in `cwd` to its end, with no input.
    pub(crate) fn run(&self, cwd: &Path, args: &[&str]) -> Output {
        finish(self.akshually(cwd, args).spawn().expect("spawn akshually"))
    }

    /// Every request received so far, in order.
    pub(crate) fn requests(&self) -> Vec<Value> {
        self.requests.lock().expect("the request log").clone()
    }

    /// The one request received, as the CLI call that sent it has ended: it sends its request
    /// before it reads the reply, which is after the app logged it.
    pub(crate) fn only_request(&self) -> Value {
        let mut requests = self.requests();
        assert_eq!(requests.len(), 1, "requests: {requests:?}");
        requests.remove(0)
    }

    /// Waits until the app has dealt with `connections` connections to the end: for a `review`,
    /// until the CLI acknowledged the outcome or went away without.
    pub(crate) fn wait_for_connections(&self, connections: usize) {
        wait_until(TIMEOUT, "the app to deal with the connections", || {
            (self.served.load(Ordering::SeqCst) >= connections).then_some(())
        });
    }
}

/// Reads the request from `stream` and answers it as `answers` says.
fn serve(stream: std::os::unix::net::UnixStream, answers: &HashMap<String, Answer>, log: &Mutex<Vec<Value>>) {
    let mut reader = BufReader::new(stream.try_clone().expect("clone the connection"));
    let mut stream = stream;
    let mut line = String::new();
    if reader.read_line(&mut line).unwrap_or(0) == 0 {
        return;
    }
    let request: Value = serde_json::from_str(&line).expect("the CLI sends JSON");
    let op = request["op"].as_str().unwrap_or_default().to_owned();
    log.lock().expect("the request log").push(request);
    let answer = answers.get(&op).cloned().unwrap_or_else(|| match op.as_str() {
        "draft" => Answer::Ok(json!({ "thread": "T1" })),
        _ => Answer::Ok(json!({})),
    });
    let reply = match &answer {
        Answer::Ok(body) => json!({ "v": PROTOCOL, "ok": body }).to_string(),
        Answer::Err(code, message) => json!({ "v": PROTOCOL, "err": { "code": code, "message": message } }).to_string(),
        Answer::Raw(line) => line.clone(),
        Answer::Hangup => return,
    };
    if writeln!(stream, "{reply}").is_err() {
        return;
    }
    // A `review` or `walkthrough`'s outcome is acknowledged once the CLI has printed it.
    if (op == "review" || op == "walkthrough") && matches!(answer, Answer::Ok(_)) {
        let mut ack = String::new();
        if reader.read_line(&mut ack).unwrap_or(0) > 0 {
            log.lock().expect("the request log").push(serde_json::from_str(&ack).expect("the CLI sends JSON"));
            let _ = writeln!(stream, r#"{{"v":{PROTOCOL},"ok":{{}}}}"#);
        }
    }
}

/// `akshually args` in `cwd`, with state and runtime dirs and config file from `dirs`, so it never
/// touches the user's own.
pub(crate) fn akshually_at(program: &Path, dirs: &TestDirs, cwd: &Path, args: &[&str]) -> Command {
    let mut cmd = Command::new(program);
    cmd.args(args)
        .current_dir(cwd)
        .env("AKSHUALLY_STATE_DIR", dirs.state())
        .env("AKSHUALLY_RUNTIME_DIR", dirs.runtime())
        .env("AKSHUALLY_CONFIG", dirs.config())
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    cmd
}

fn paths(dirs: &TestDirs) -> Paths {
    Paths::new(dirs.state(), dirs.runtime())
}

/// Runs `command` with `input` piped on its stdin and waits for it, as [`finish`] does.
pub(crate) fn finish_with_stdin(mut command: Command, input: &[u8]) -> Output {
    let mut child = command.stdin(Stdio::piped()).spawn().expect("spawn akshually");
    child.stdin.take().expect("stdin is piped").write_all(input).expect("write akshually's stdin");
    finish(child)
}

/// Waits for a spawned CLI call to finish, failing the test if it takes too long.
pub(crate) fn finish(child: Child) -> Output {
    let pid = child.id();
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || tx.send(child.wait_with_output()));
    match rx.recv_timeout(TIMEOUT) {
        Ok(output) => output.expect("wait for akshually"),
        Err(_) => {
            let _ = Command::new("kill").arg(pid.to_string()).status();
            panic!("akshually (pid {pid}) didn't exit");
        }
    }
}

/// What the CLI printed on stdout, after checking it exited 0.
pub(crate) fn stdout_of(out: &Output) -> String {
    assert_eq!(out.status.code(), Some(0), "stderr: {}", String::from_utf8_lossy(&out.stderr));
    String::from_utf8(out.stdout.clone()).expect("UTF-8")
}

/// What the CLI printed on stderr.
pub(crate) fn stderr_of(out: &Output) -> String {
    String::from_utf8_lossy(&out.stderr).into_owned()
}
