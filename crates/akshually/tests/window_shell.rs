//! `akshually app` opens the Window by handing over to `akshually-shell`, which needs WebKitGTK on
//! Linux. Here the shell is a fake script (`AKSHUALLY_SHELL`), so what is tested is the hand-over
//! and what a missing WebKitGTK looks like to the person or the agent who ran `akshually`.

mod support;

use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};

use serde_json::json;
use support::fixtures::{TestDirs, fake_cli, wait_for_file};
use support::{FakeApp, PROTOCOL, finish};

/// What the dynamic loader says when the shell can't be started for lack of WebKitGTK.
const NO_WEBKIT: &str = r#"
echo "akshually-shell: error while loading shared libraries: libwebkit2gtk-4.1.so.0: cannot open shared object file: No such file or directory" >&2
exit 127
"#;

fn shell_that_records(dir: &Path) -> (PathBuf, PathBuf) {
    let record = dir.join("shell-ran");
    let body = format!(
        r#"[ "$1" = --version ] && exit 0
echo "$AKSHUALLY_CLI" > "{}"
exit 0
"#,
        record.display()
    );
    (fake_cli(&dir.join("akshually-shell"), &body), record)
}

fn akshually(dirs: &TestDirs, cwd: &Path, args: &[&str], shell: &Path) -> Command {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_akshually"));
    cmd.args(args)
        .current_dir(cwd)
        .env("AKSHUALLY_STATE_DIR", dirs.state())
        .env("AKSHUALLY_RUNTIME_DIR", dirs.runtime())
        .env("AKSHUALLY_CONFIG", dirs.config())
        .env("AKSHUALLY_SHELL", shell)
        // No dialog or notification program to find, so no test shows one to whoever runs it.
        .env("PATH", dirs.path().join("no-tools"))
        .env_remove("AKSHUALLY_BACKEND")
        .env_remove("AKSHUALLY_HEADLESS")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    cmd
}

fn stderr(out: &Output) -> String {
    String::from_utf8_lossy(&out.stderr).into_owned()
}

#[test]
fn the_app_is_the_shell_started_with_the_cli_it_serves() {
    let dirs = TestDirs::new();
    let (shell, record) = shell_that_records(dirs.path());

    let out = finish(akshually(&dirs, dirs.path(), &["app"], &shell).spawn().unwrap());

    assert!(out.status.success(), "stderr: {}", stderr(&out));
    let cli = fs::read_to_string(record).expect("the shell ran");
    assert_eq!(cli.trim(), env!("CARGO_BIN_EXE_akshually"));
}

#[test]
fn no_command_opens_the_app_too() {
    let dirs = TestDirs::new();
    let (shell, record) = shell_that_records(dirs.path());

    let out = finish(akshually(&dirs, dirs.path(), &[], &shell).spawn().unwrap());

    assert!(out.status.success(), "stderr: {}", stderr(&out));
    assert!(record.exists(), "the shell never ran");
}

#[test]
fn the_app_that_is_already_running_gets_no_second_window_and_is_asked_to_show_its_own() {
    let app = FakeApp::start();
    let (shell, record) = shell_that_records(app.dirs.path());

    let out = finish(
        app.akshually(app.dirs.path(), &["app"])
            .env("AKSHUALLY_SHELL", &shell)
            .env_remove("XDG_ACTIVATION_TOKEN")
            .spawn()
            .unwrap(),
    );

    assert!(out.status.success(), "stderr: {}", stderr(&out));
    assert!(!record.exists(), "a second shell was started");
    assert_eq!(app.only_request(), json!({ "v": PROTOCOL, "op": "show" }));
}

#[test]
fn without_webkit_the_app_says_what_to_install_for_the_common_distributions() {
    let dirs = TestDirs::new();
    let shell = fake_cli(&dirs.path().join("akshually-shell"), NO_WEBKIT);

    let out = finish(akshually(&dirs, dirs.path(), &["app"], &shell).spawn().unwrap());

    assert_eq!(out.status.code(), Some(1));
    let said = stderr(&out);
    for wanted in ["webkit2gtk-4.1", "apt install", "dnf install", "pacman -S", "zypper install", "--headless"] {
        assert!(said.contains(wanted), "{wanted:?} missing from: {said}");
    }
    assert_eq!(said.trim().lines().count(), 1, "one line, so a launching call can quote it: {said}");
}

#[test]
fn without_webkit_and_no_terminal_the_human_is_shown_what_to_install() {
    let dirs = TestDirs::new();
    let shell = fake_cli(&dirs.path().join("akshually-shell"), NO_WEBKIT);
    // The only dialog program on `PATH` is this one, which records what it was asked to show.
    let tools = dirs.path().join("tools");
    fs::create_dir_all(&tools).unwrap();
    let shown = dirs.path().join("shown");
    fake_cli(&tools.join("zenity"), &format!("echo \"$@\" > \"{}\"", shown.display()));
    let mut app = akshually(&dirs, dirs.path(), &["app"], &shell);

    // The test's stderr is a pipe: no terminal for the message to be read in.
    let out = finish(app.env("PATH", &tools).spawn().unwrap());

    assert_eq!(out.status.code(), Some(1));
    let said = wait_for_file(&shown);
    for wanted in ["webkit2gtk-4.1", "apt install", "--headless"] {
        assert!(said.contains(wanted), "{wanted:?} missing from the dialog: {said}");
    }
}

#[test]
fn without_webkit_a_cli_call_fails_with_that_error_instead_of_hanging() {
    let dirs = TestDirs::new();
    let shell = fake_cli(&dirs.path().join("akshually-shell"), NO_WEBKIT);

    let out = finish(akshually(&dirs, dirs.path(), &["review"], &shell).spawn().unwrap());

    assert_eq!(out.status.code(), Some(1));
    let said = stderr(&out);
    assert!(said.contains("webkit2gtk-4.1") && said.contains("apt install"), "stderr: {said}");
}

#[test]
fn a_headless_app_needs_no_shell_and_so_no_webkit() {
    let dirs = TestDirs::new();
    let shell = fake_cli(&dirs.path().join("akshually-shell"), NO_WEBKIT);

    let out = finish(akshually(&dirs, dirs.path(), &["app", "--headless"], &shell).spawn().unwrap());

    // It gets as far as wanting the backend's release, which this test doesn't give it.
    let said = stderr(&out);
    assert!(said.contains("AKSHUALLY_BACKEND") && !said.contains("webkit"), "stderr: {said}");
}

#[test]
fn launching_the_app_that_is_running_raises_its_window_with_the_launchs_activation_token() {
    let app = FakeApp::start();
    let (shell, _record) = shell_that_records(app.dirs.path());

    let out = finish(
        app.akshually(app.dirs.path(), &["app"])
            .env("AKSHUALLY_SHELL", &shell)
            .env("XDG_ACTIVATION_TOKEN", "token-1")
            .spawn()
            .unwrap(),
    );

    assert!(out.status.success(), "stderr: {}", stderr(&out));
    let expected = json!({ "v": PROTOCOL, "op": "show", "activation_token": "token-1" });
    assert_eq!(app.only_request(), expected, "the window was not raised");
}
