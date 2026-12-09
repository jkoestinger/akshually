//! A backend's end of the socket, as far as the shell talks to it: it answers the `shell` op by
//! keeping the connection to write requests down, and answers every other op with an empty `ok`,
//! recording what it was asked.

#![allow(dead_code)] // Each test binary uses part of the harness.

use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::sync::{Arc, Mutex};
use std::time::Duration;

#[path = "../../../akshually/tests/support/fixtures.rs"]
pub(crate) mod fixtures;

use akshually::Paths;
use fixtures::wait_until;
use serde_json::Value;

pub(crate) struct FakeBackend {
    received: Arc<Mutex<Vec<Value>>>,
    link: Arc<Mutex<Option<UnixStream>>>,
}

impl FakeBackend {
    /// Serves the socket of `paths`.
    pub(crate) fn serve(paths: &Paths) -> Self {
        std::fs::create_dir_all(&paths.runtime).unwrap();
        let listener = UnixListener::bind(paths.socket()).unwrap();
        let received = Arc::new(Mutex::new(Vec::new()));
        let link = Arc::new(Mutex::new(None));
        let (log, held) = (received.clone(), link.clone());
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(stream) = stream else { return };
                let (log, held) = (log.clone(), held.clone());
                std::thread::spawn(move || {
                    let mut line = String::new();
                    BufReader::new(stream.try_clone().unwrap()).read_line(&mut line).unwrap();
                    let request: Value = serde_json::from_str(&line).unwrap();
                    let is_shell = request["op"] == "shell";
                    log.lock().unwrap().push(request);
                    let mut stream = stream;
                    writeln!(stream, r#"{{"v":3,"ok":{{}}}}"#).unwrap();
                    if is_shell {
                        *held.lock().unwrap() = Some(stream);
                    }
                });
            }
        });
        FakeBackend { received, link }
    }

    /// Asks the attached shell for `request`, once it has attached.
    pub(crate) fn ask(&self, request: &Value) {
        let mut stream = wait_until(Duration::from_secs(10), "the shell to attach", || {
            self.link.lock().unwrap().as_ref().map(|s| s.try_clone().unwrap())
        });
        writeln!(stream, "{request}").unwrap();
    }

    /// The first request with this `op` the backend got, waiting for it.
    pub(crate) fn report(&self, op: &str) -> Value {
        wait_until(Duration::from_secs(10), &format!("a `{op}` request"), || {
            self.received.lock().unwrap().iter().find(|r| r["op"] == op).cloned()
        })
    }

    /// Whether the backend got a request with this `op` by now.
    pub(crate) fn got(&self, op: &str) -> bool {
        self.received.lock().unwrap().iter().any(|r| r["op"] == op)
    }
}
