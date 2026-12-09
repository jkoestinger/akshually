//! `akshually-shell`: the Window. `akshually app` hands over to it. It starts the backend (the
//! `akshually app --headless` beside it) on a free loopback port with a token of this launch
//! only, opens a Tauri webview on the backend's pages, and stops the backend when the Window
//! closes.

#![warn(clippy::unwrap_used)] // Tests may unwrap; production code may not (CODING_STANDARDS.md).

use std::path::PathBuf;
use std::process::ExitCode;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use anyhow::{Context, Result, bail};
use tauri::{RunEvent, WebviewUrl, WebviewWindowBuilder};

use akshually_core::{Paths, ipc};
use akshually_shell::{Backend, Launch, ReadyError};

/// Names the `akshually` binary to run as the backend, when it isn't the one beside the shell.
const CLI_ENV: &str = "AKSHUALLY_CLI";
/// How long the backend has to start serving: it migrates its database first.
const START_TIMEOUT: Duration = Duration::from_secs(30);
/// How long the backend has to stop on its own, which frees its port and socket, before it is killed.
const STOP_GRACE: Duration = Duration::from_secs(5);
/// How often to look whether the backend died under the open Window.
const WATCH: Duration = Duration::from_millis(250);

fn main() -> ExitCode {
    // `akshually app` runs this to see that the system can load the shell at all.
    if std::env::args().nth(1).as_deref() == Some("--version") {
        println!("akshually-shell {}", env!("CARGO_PKG_VERSION"));
        return ExitCode::SUCCESS;
    }
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("akshually: {error:#}");
            ExitCode::FAILURE
        }
    }
}

fn run() -> Result<()> {
    // One app serves a state directory: the backend refuses a socket that answers, and asking
    // first keeps a second launch quiet.
    if ipc::connect(&Paths::from_env()).is_ok() {
        return Ok(());
    }
    let mut backend = Backend::launch(Launch::new(cli()?).args(["app", "--headless"]))?;
    match backend.wait_ready(START_TIMEOUT) {
        Ok(()) => {}
        // Another launch won the race to the socket, so this one has nothing to show.
        Err(ReadyError::Exited(_)) if ipc::connect(&Paths::from_env()).is_ok() => return Ok(()),
        Err(ReadyError::Exited(status)) => bail!("the akshually backend stopped before it served ({status})"),
        Err(ReadyError::TimedOut) => {
            backend.stop(STOP_GRACE);
            bail!("the akshually backend didn't start serving in {} seconds", START_TIMEOUT.as_secs());
        }
    }
    let url = backend.window_url().parse().context("the backend's address is not a URL")?;
    let backend = Arc::new(Mutex::new(Some(backend)));

    let watched = backend.clone();
    let app = tauri::Builder::default()
        .setup(move |app| {
            let window = WebviewWindowBuilder::new(app, "main", WebviewUrl::External(url))
                .title("akshually")
                .inner_size(1280.0, 800.0)
                .build()?;
            // The Window has no menu of its own to offer on Linux.
            #[cfg(target_os = "linux")]
            window.hide_menu()?;
            #[cfg(not(target_os = "linux"))]
            let _ = window;

            // The backend can end under the open Window, as when something kills it.
            let handle = app.handle().clone();
            std::thread::spawn(move || {
                loop {
                    std::thread::sleep(WATCH);
                    let gone = watched.lock().map_or(true, |mut b| b.as_mut().is_none_or(|b| b.exited().is_some()));
                    if gone {
                        handle.exit(1);
                        return;
                    }
                }
            });
            Ok(())
        })
        .build(tauri::generate_context!())
        .context("can't open the Window")?;

    app.run(move |_, event| {
        if let RunEvent::Exit = event
            && let Ok(mut slot) = backend.lock()
            && let Some(backend) = slot.take()
        {
            backend.stop(STOP_GRACE);
        }
    });
    Ok(())
}

/// The `akshually` binary that serves the backend: the one beside this shell, which is how both
/// are installed, unless the environment names another.
fn cli() -> Result<PathBuf> {
    if let Some(path) = std::env::var_os(CLI_ENV) {
        return Ok(PathBuf::from(path));
    }
    let shell = std::env::current_exe().and_then(|p| p.canonicalize()).context("can't find the akshually shell")?;
    let beside = shell.with_file_name("akshually");
    if !beside.is_file() {
        bail!("can't find the akshually binary beside the shell, at {}", beside.display());
    }
    Ok(beside)
}
