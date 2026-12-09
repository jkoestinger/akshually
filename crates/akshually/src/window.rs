//! Opening the Window: `akshually app` becomes `akshually-shell`, the Tauri shell that starts the
//! backend and shows its pages in a webview (ADR 0005). It is a binary of its own, so that the CLI
//! and `akshually app --headless` never load WebKitGTK, which a server or a CI runner may lack.

use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::{Command, ExitCode, Stdio};

use anyhow::{Context, Result, bail};

use akshually_core::Paths;

use crate::embedded;

/// Names the shell's binary, when it isn't the `akshually-shell` beside this one.
const SHELL_ENV: &str = "AKSHUALLY_SHELL";
/// Tells the shell which binary serves the backend: this one.
const CLI_ENV: &str = "AKSHUALLY_CLI";

/// What to install, said as a single line so a CLI call that launched the app can quote it from
/// the app's log.
const WEBKIT_MISSING: &str = "the Window needs WebKitGTK 4.1 (webkit2gtk-4.1), which isn't installed: \
    on Debian or Ubuntu run `sudo apt install libwebkit2gtk-4.1-0`, on Fedora `sudo dnf install webkit2gtk4.1`, \
    on Arch `sudo pacman -S webkit2gtk-4.1`, on openSUSE `sudo zypper install libwebkit2gtk-4_1-0`; \
    `akshually app --headless` needs none of it";

/// Becomes the shell, which opens the Window and runs the backend until the Window closes.
pub(crate) fn open(paths: &Paths) -> Result<ExitCode> {
    let shell = find_shell(paths)?;
    check_loads(&shell)?;
    let exe = std::env::current_exe().and_then(|p| p.canonicalize()).context("can't find the akshually binary")?;
    // `exec` replaces this process, so the app is the shell for whoever launched it.
    let error = Command::new(&shell).env(CLI_ENV, exe).exec();
    Err(error).with_context(|| format!("can't start the Window, {}", shell.display()))
}

/// The shell: the environment's, else the one embedded in this binary (unpacked with the
/// backend), else the one installed beside it, as in a macOS bundle.
fn find_shell(paths: &Paths) -> Result<PathBuf> {
    if let Some(shell) = std::env::var_os(SHELL_ENV) {
        return Ok(PathBuf::from(shell));
    }
    if let Some(unpacked) = embedded::unpacked(paths)? {
        return Ok(unpacked.shell());
    }
    let exe = std::env::current_exe().and_then(|p| p.canonicalize()).context("can't find the akshually binary")?;
    let shell = exe.with_file_name("akshually-shell");
    if !shell.is_file() {
        bail!("can't find the Window's shell: there is no {} (or name one in {SHELL_ENV})", shell.display());
    }
    Ok(shell)
}

/// Starts the shell with `--version` to see that the system can load it. Without WebKitGTK the
/// dynamic loader refuses, in words that don't tell what to install.
fn check_loads(shell: &PathBuf) -> Result<()> {
    let probe = Command::new(shell)
        .arg("--version")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .output()
        .with_context(|| format!("can't start the Window, {}", shell.display()))?;
    if probe.status.success() {
        return Ok(());
    }
    let said = String::from_utf8_lossy(&probe.stderr);
    if probe.status.code() == Some(127) || said.contains("libwebkit2gtk") {
        bail!(WEBKIT_MISSING);
    }
    bail!("the Window's shell {} doesn't start: {}", shell.display(), said.trim());
}
