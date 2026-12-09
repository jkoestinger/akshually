//! On macOS the backend's release sits inside `Akshually.app` next to the binary, and the shell
//! beside it in `Contents/MacOS`: `akshually app` finds both there, with nothing set in the
//! environment. The tests lay a bundle out on any system and run a copy of the binary in it.

mod support;

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use support::fixtures::{TestDirs, fake_cli};

/// A bundle with a copy of `akshually` in it and a fake release that records its arguments and
/// the state directory it was given.
fn bundle(dir: &Path, record: &Path) -> PathBuf {
    let macos = dir.join("Akshually.app/Contents/MacOS");
    let release_bin = dir.join("Akshually.app/Contents/Resources/backend/bin");
    fs::create_dir_all(&macos).unwrap();
    fs::create_dir_all(&release_bin).unwrap();
    let exe = macos.join("akshually");
    fs::copy(env!("CARGO_BIN_EXE_akshually"), &exe).unwrap();
    fs::set_permissions(&exe, fs::Permissions::from_mode(0o755)).unwrap();
    fake_cli(&release_bin.join("akshually"), &format!("echo \"$@ $AKSHUALLY_STATE_DIR\" > '{}'\n", record.display()));
    exe
}

fn app(exe: &Path, dirs: &TestDirs, args: &[&str]) -> Command {
    let mut cmd = Command::new(exe);
    cmd.args(args)
        .env("AKSHUALLY_STATE_DIR", dirs.state())
        .env("AKSHUALLY_RUNTIME_DIR", dirs.runtime())
        .env_remove("AKSHUALLY_BACKEND")
        .env_remove("AKSHUALLY_SHELL")
        .stdin(Stdio::null());
    cmd
}

#[test]
fn the_headless_app_runs_the_release_inside_the_bundle() {
    let dirs = TestDirs::new();
    let record = dirs.path().join("backend-ran");
    let exe = bundle(dirs.path(), &record);

    let out = app(&exe, &dirs, &["app", "--headless"]).output().unwrap();

    assert!(out.status.success(), "stderr: {}", String::from_utf8_lossy(&out.stderr));
    let ran = fs::read_to_string(record).expect("the release ran");
    assert_eq!(ran.trim(), format!("start {}", dirs.state().display()));
}

#[test]
fn the_app_hands_over_to_the_shell_inside_the_bundle() {
    let dirs = TestDirs::new();
    let exe = bundle(dirs.path(), &dirs.path().join("unused"));
    let record = dirs.path().join("shell-ran");
    fake_cli(
        &exe.with_file_name("akshually-shell"),
        &format!("[ \"$1\" = --version ] && exit 0\necho \"$AKSHUALLY_CLI\" > '{}'\n", record.display()),
    );

    let out = app(&exe, &dirs, &["app"]).output().unwrap();

    assert!(out.status.success(), "stderr: {}", String::from_utf8_lossy(&out.stderr));
    assert_eq!(
        fs::read_to_string(record).expect("the shell ran").trim(),
        exe.canonicalize().unwrap().to_str().unwrap()
    );
}
