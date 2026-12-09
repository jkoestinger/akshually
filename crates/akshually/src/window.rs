//! Opening the Window: `akshually app` becomes `akshually-shell`, the Tauri shell that starts the
//! backend and shows its pages in a webview (ADR 0005). It is a binary of its own, so that the CLI
//! and `akshually app --headless` never load WebKitGTK, which a server or a CI runner may lack.

use std::io::IsTerminal;
use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::{Command, ExitCode, Stdio};

use anyhow::{Context, Result, bail};

use akshually_core::Paths;
use akshually_core::backend::{CLI_ENV, current_exe};

use crate::embedded;

/// Names the shell's binary, when it isn't the `akshually-shell` beside this one.
const SHELL_ENV: &str = "AKSHUALLY_SHELL";

/// What to install, said as a single line so a CLI call that launched the app can quote it from
/// the app's log.
const WEBKIT_MISSING: &str = "the Window needs WebKitGTK 4.1 (webkit2gtk-4.1), which isn't installed: \
    on Debian or Ubuntu run `sudo apt install libwebkit2gtk-4.1-0`, on Fedora `sudo dnf install webkit2gtk4.1`, \
    on Arch `sudo pacman -S webkit2gtk-4.1`, on openSUSE `sudo zypper install libwebkit2gtk-4_1-0`; \
    `akshually app --headless` needs none of it, but it serves only the CLI and shows no Window";

/// The title of what tells the human the Window can't open.
const NOTICE_TITLE: &str = "Akshually can't open its Window";

/// Becomes the shell, which opens the Window and runs the backend until the Window closes. When
/// that fails and nobody reads stderr (a launch from the desktop entry, which has no terminal),
/// the human is told in a dialog or a notification, which need no WebKitGTK.
pub(crate) fn open(paths: &Paths) -> Result<ExitCode> {
    let opened = become_shell(paths);
    if let Err(error) = &opened
        && !std::io::stderr().is_terminal()
    {
        tell_the_human(&format!("{error:#}"));
    }
    opened
}

fn become_shell(paths: &Paths) -> Result<ExitCode> {
    let shell = find_shell(paths)?;
    check_loads(&shell)?;
    let exe = current_exe().context("can't find the akshually binary")?;
    // `exec` replaces this process, so the app is the shell for whoever launched it.
    let error = Command::new(&shell).env(CLI_ENV, exe).exec();
    Err(error).with_context(|| format!("can't start the Window, {}", shell.display()))
}

/// Shows `message` with the first of the programs a desktop has for it: a dialog (`zenity`,
/// `kdialog`) or a notification (`notify-send`). It doesn't wait for it, as a dialog stays until
/// it is closed and whoever launched this is waiting for it to end. Without any of them there is
/// nothing more to try: stderr has it.
fn tell_the_human(message: &str) {
    let programs: [(&str, Vec<&str>); 3] = [
        ("zenity", vec!["--error", "--no-markup", "--title", NOTICE_TITLE, "--text", message]),
        ("kdialog", vec!["--error", message, "--title", NOTICE_TITLE]),
        ("notify-send", vec![NOTICE_TITLE, message]),
    ];
    for (program, args) in programs {
        let shown = Command::new(program)
            .args(args)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            // A group of its own, so it outlives this process.
            .process_group(0)
            .spawn();
        if shown.is_ok() {
            return;
        }
    }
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
    let exe = current_exe().context("can't find the akshually binary")?;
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
