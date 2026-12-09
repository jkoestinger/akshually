//! The shell's side of the backend's life: it starts one with a free port and a token of this
//! launch only, learns when it serves, and stops it, whether the Window closes or the shell dies.
//! The backends here are `sh` scripts that behave like the real one in the ways that matter.

use std::fs;
use std::net::TcpListener;
use std::path::Path;
use std::time::{Duration, Instant};

use akshually_shell::{Backend, Launch, ReadyError};

/// A backend that records what the shell gave it, then runs until its stdin is closed.
const LISTENS_UNTIL_STDIN_CLOSES: &str = r#"
exec 2> /dev/null # a test that ends first has removed the directory
echo "$AKSHUALLY_PORT $AKSHUALLY_TOKEN $AKSHUALLY_EXIT_ON_STDIN_EOF" > "$1/env"
echo $$ > "$1/pid"
cat > /dev/null
echo closed > "$1/closed"
"#;

/// A backend that ignores its stdin.
const IGNORES_STDIN: &str = r#"
echo $$ > "$1/pid"
exec sleep 60
"#;

const EXITS_AT_ONCE: &str = "exit 3";

fn launch(dir: &Path, script: &str) -> Backend {
    Backend::launch(Launch::new("sh").args(["-c", script, "backend"]).arg(dir)).expect("launch the backend")
}

fn wait_for_file(path: &Path) -> String {
    let deadline = Instant::now() + Duration::from_secs(10);
    loop {
        if let Ok(text) = fs::read_to_string(path)
            && !text.is_empty()
        {
            return text;
        }
        assert!(Instant::now() < deadline, "{} never appeared", path.display());
        std::thread::sleep(Duration::from_millis(10));
    }
}

fn alive(pid: &str) -> bool {
    std::process::Command::new("kill").args(["-0", pid.trim()]).output().is_ok_and(|o| o.status.success())
}

#[test]
fn the_backend_gets_a_free_loopback_port_and_a_token_from_the_shell() {
    let dir = tempfile::tempdir().unwrap();
    let backend = launch(dir.path(), LISTENS_UNTIL_STDIN_CLOSES);

    let env = wait_for_file(&dir.path().join("env"));
    let [port, token, exit_on_eof] = env.split_whitespace().collect::<Vec<_>>().try_into().unwrap();
    assert_eq!(port, backend.port().to_string());
    assert_eq!(token, backend.token());
    assert_eq!(exit_on_eof, "1");
    assert!(token.len() >= 32, "the token is too short to guess: {token}");
    // The port was free: this process can bind it (the backend here doesn't).
    drop(TcpListener::bind(("127.0.0.1", backend.port())).expect("the port is free"));
}

#[test]
fn every_launch_has_its_own_token_and_the_window_opens_with_it() {
    let dir = tempfile::tempdir().unwrap();
    let first = launch(dir.path(), LISTENS_UNTIL_STDIN_CLOSES);
    let second = launch(dir.path(), LISTENS_UNTIL_STDIN_CLOSES);

    assert_ne!(first.token(), second.token());
    assert_eq!(first.window_url(), format!("http://127.0.0.1:{}/?token={}", first.port(), first.token()));
}

#[test]
fn it_is_ready_once_the_backend_accepts_connections() {
    let dir = tempfile::tempdir().unwrap();
    let mut backend = launch(dir.path(), LISTENS_UNTIL_STDIN_CLOSES);
    let _serving = TcpListener::bind(("127.0.0.1", backend.port())).expect("serve on the backend's port");

    backend.wait_ready(Duration::from_secs(10)).expect("ready");
}

#[test]
fn a_backend_that_exits_before_it_serves_is_reported_with_its_status() {
    let dir = tempfile::tempdir().unwrap();
    let mut backend = launch(dir.path(), EXITS_AT_ONCE);

    let error = backend.wait_ready(Duration::from_secs(10)).expect_err("not ready");
    assert!(matches!(error, ReadyError::Exited(status) if status.code() == Some(3)), "{error:?}");
}

#[test]
fn a_backend_that_never_serves_times_out() {
    let dir = tempfile::tempdir().unwrap();
    let mut backend = launch(dir.path(), LISTENS_UNTIL_STDIN_CLOSES);

    let error = backend.wait_ready(Duration::from_millis(100)).expect_err("not ready");
    assert!(matches!(error, ReadyError::TimedOut), "{error:?}");
}

#[test]
fn stopping_closes_its_stdin_and_waits_for_it_to_finish() {
    let dir = tempfile::tempdir().unwrap();
    let backend = launch(dir.path(), LISTENS_UNTIL_STDIN_CLOSES);
    wait_for_file(&dir.path().join("pid"));

    backend.stop(Duration::from_secs(10));

    assert!(dir.path().join("closed").exists(), "the backend saw its stdin close and finished");
}

#[test]
fn stopping_kills_a_backend_that_doesnt_stop_in_time() {
    let dir = tempfile::tempdir().unwrap();
    let backend = launch(dir.path(), IGNORES_STDIN);
    let pid = wait_for_file(&dir.path().join("pid"));

    let started = Instant::now();
    backend.stop(Duration::from_millis(200));

    assert!(started.elapsed() < Duration::from_secs(10));
    assert!(!alive(&pid), "the backend is still running");
}

#[test]
fn a_shell_that_goes_away_closes_the_backends_stdin() {
    // Killing the shell closes its end of the pipe as dropping the handle does.
    let dir = tempfile::tempdir().unwrap();
    let backend = launch(dir.path(), LISTENS_UNTIL_STDIN_CLOSES);
    wait_for_file(&dir.path().join("pid"));

    drop(backend);

    wait_for_file(&dir.path().join("closed"));
}

#[test]
fn it_says_when_the_backend_has_exited() {
    let dir = tempfile::tempdir().unwrap();
    let mut backend = launch(dir.path(), EXITS_AT_ONCE);

    let deadline = Instant::now() + Duration::from_secs(10);
    while backend.exited().is_none() {
        assert!(Instant::now() < deadline, "never exited");
        std::thread::sleep(Duration::from_millis(10));
    }
}
