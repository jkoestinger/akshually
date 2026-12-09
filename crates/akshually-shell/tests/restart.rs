//! Restart after an Update: the old backend goes first, then the installed `akshually app` starts,
//! which would otherwise find the old app's socket answering and exit quietly.

use std::fs;
use std::path::Path;
use std::time::{Duration, Instant};

use akshually_core::Paths;
use akshually_shell::{Backend, Launch, relaunch};
use akshually_testkit::{TestDirs, fake_cli};

const BACKEND: &str = r#"
echo $$ > "$1/backend.pid"
cat > /dev/null
"#;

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

#[test]
fn restarting_stops_the_backend_and_then_runs_the_installed_app() {
    let dirs = TestDirs::new();
    let paths = Paths::new(dirs.state(), dirs.runtime());
    let backend = Backend::launch(Launch::new("sh").args(["-c", BACKEND, "backend"]).arg(dirs.path())).unwrap();
    wait_for_file(&dirs.path().join("backend.pid"));
    // Says whether the backend was still running when the installed binary started.
    let installed = fake_cli(
        &dirs.path().join("installed-akshually"),
        r#"if kill -0 "$(cat "$(dirname "$0")/backend.pid")" 2> /dev/null; then s=running; else s=stopped; fi
echo "$* backend $s" > "$(dirname "$0")/ran""#,
    );

    relaunch(backend, &paths, &installed, Duration::from_secs(5)).unwrap();

    assert_eq!(wait_for_file(&dirs.path().join("ran")).trim(), "app backend stopped");
}

/// Set in the copy of this test that runs with `AKSHUALLY_CLI` in its environment, as the shell
/// does: the environment of a test process can't be changed safely, so the test runs itself.
const CHILD: &str = "AKSHUALLY_TEST_RELAUNCH_CHILD";

#[test]
fn the_installed_app_is_not_told_to_run_the_old_cli() {
    if std::env::var_os(CHILD).is_none() {
        let out = std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--exact", "the_installed_app_is_not_told_to_run_the_old_cli", "--nocapture"])
            .env(CHILD, "1")
            .env("AKSHUALLY_CLI", "/the/old/install/akshually")
            .output()
            .unwrap();
        assert!(out.status.success(), "{}{}", String::from_utf8_lossy(&out.stdout), String::from_utf8_lossy(&out.stderr));
        return;
    }
    let dirs = TestDirs::new();
    let paths = Paths::new(dirs.state(), dirs.runtime());
    let backend = Backend::launch(Launch::new("sh").args(["-c", BACKEND, "backend"]).arg(dirs.path())).unwrap();
    wait_for_file(&dirs.path().join("backend.pid"));
    let installed = fake_cli(
        &dirs.path().join("installed-akshually"),
        r#"echo "cli=${AKSHUALLY_CLI-unset}" > "$(dirname "$0")/ran""#,
    );

    relaunch(backend, &paths, &installed, Duration::from_secs(5)).unwrap();

    assert_eq!(wait_for_file(&dirs.path().join("ran")).trim(), "cli=unset");
}
