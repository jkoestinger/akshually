//! `akshually-shell`: the Window. `akshually app` hands over to it. It starts the backend (the
//! `akshually app --headless` beside it) on a free loopback port with a token of this launch
//! only, opens a Tauri webview on the backend's pages, and stops the backend when the Window
//! closes.

#![warn(clippy::unwrap_used)] // Tests may unwrap; production code may not (CODING_STANDARDS.md).

use std::path::PathBuf;
use std::process::{Command, ExitCode};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use anyhow::{Context, Result, bail};
use tauri::{AppHandle, Manager, RunEvent, WebviewUrl, WebviewWindowBuilder};

use akshually_core::backend::{CLI_ENV, current_exe};
use akshually_core::update::{Releases, Updater, clear_replaced, installed_exe};
use akshually_core::{Paths, Settings, ipc};
use akshually_shell::{Backend, CHECK_EVERY, Desktop, ReadyError, Updates, relaunch, serve, watch_updates};

/// How long the backend has to start serving: it migrates its database first.
const START_TIMEOUT: Duration = Duration::from_secs(30);
/// How long the backend has to stop on its own, which frees its port and socket, before it is killed.
const STOP_GRACE: Duration = Duration::from_secs(5);
/// The Window's title: the app's name, as people read it (GLOSSARY.md).
const WINDOW_TITLE: &str = "Akshually";
/// The size the Window opens at.
const WINDOW_WIDTH: f64 = 1280.0;
const WINDOW_HEIGHT: f64 = 800.0;
/// How often to look whether the backend died under the open Window.
const WATCH: Duration = Duration::from_millis(250);

/// The identifier of the macOS bundle, which notifications are sent as.
#[cfg(target_os = "macos")]
const BUNDLE_IDENTIFIER: &str = "io.github.jkoestinger.akshually";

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
    // Before GTK starts: the Window's class is the desktop entry's, not the binary's name.
    #[cfg(target_os = "linux")]
    akshually_shell::present_window_class();
    // Without this macOS shows a notification as Finder's. The name is the bundle's identifier
    // (`packaging/macos/Info.plist`). Only the first call counts, so a failure is no news.
    #[cfg(target_os = "macos")]
    let _ = notify_rust::set_application(BUNDLE_IDENTIFIER);
    // One app serves a state directory: the backend refuses a socket that answers, and asking
    // first keeps a second launch quiet.
    if ipc::raise_running(&Paths::from_env()) {
        return Ok(());
    }
    // No backend runs, so none runs from a bundle an Update replaced.
    if let Ok(exe) = cli().and_then(|cli| Ok(cli.canonicalize()?)) {
        clear_replaced(&installed_exe(&exe));
    }
    let mut command = Command::new(cli()?);
    command.args(["app", "--headless"]);
    let mut backend = Backend::launch(command)?;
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
    let token = backend.token().to_owned();
    let paths = Paths::from_env();
    // The update replaces the `akshually` install: the shell itself runs from an unpacked copy.
    let cli = cli()?.canonicalize().context("can't find the akshually install")?;
    let updates = Arc::new(Updates::new(Updater::new(Releases::from_env(), cli.clone()), Settings::file_from_env()));
    let backend = Arc::new(Mutex::new(Some(backend)));
    let restarting = Arc::new(AtomicBool::new(false));

    let watched = backend.clone();
    let restartable = backend.clone();
    let watching_restart = restarting.clone();
    let app = tauri::Builder::default()
        .setup(move |app| {
            let window = WebviewWindowBuilder::new(app, "main", WebviewUrl::External(url))
                .title(WINDOW_TITLE)
                .inner_size(WINDOW_WIDTH, WINDOW_HEIGHT)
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
                    // A restart stops the backend on purpose, and exits when it is done.
                    if watching_restart.load(Ordering::SeqCst) {
                        continue;
                    }
                    let gone = watched.lock().map_or(true, |mut b| b.as_mut().is_none_or(|b| b.exited().is_some()));
                    if gone {
                        handle.exit(1);
                        return;
                    }
                }
            });

            // What the backend asks of the shell, and the check for a newer Release (ADR 0003).
            let desktop: Arc<dyn Desktop> = Arc::new(AppDesktop {
                handle: app.handle().clone(),
                backend: restartable,
                restarting,
                paths: paths.clone(),
                installed: installed_exe(&cli),
            });
            let served = paths.clone();
            let checked = updates.clone();
            std::thread::spawn(move || {
                if let Err(error) = serve(&served, &token, updates, desktop) {
                    eprintln!("akshually: the link to the backend ended: {error:#}");
                }
            });
            watch_updates(paths, checked, CHECK_EVERY);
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

/// What the backend asks of the shell, done with the Window and the OS.
struct AppDesktop {
    handle: AppHandle,
    backend: Arc<Mutex<Option<Backend>>>,
    /// Set while a restart stops the backend, so the watcher doesn't take that for a crash.
    restarting: Arc<AtomicBool>,
    paths: Paths,
    /// The binary of the install, which an Update has replaced: what a restart runs.
    installed: PathBuf,
}

impl Desktop for AppDesktop {
    fn focused(&self) -> bool {
        self.handle.get_webview_window("main").and_then(|window| window.is_focused().ok()).unwrap_or(false)
    }

    fn notify(&self, title: &str, body: &str) {
        let (title, body) = (title.to_owned(), body.to_owned());
        // The D-Bus call blocks.
        std::thread::spawn(move || {
            // Icon by name and the desktop entry's name, so the shell shows the installed icon.
            let mut notification = notify_rust::Notification::new();
            notification.appname("Akshually").icon("akshually").summary(&title).body(&body);
            #[cfg(target_os = "linux")]
            notification.hint(notify_rust::Hint::DesktopEntry("akshually".into()));
            let _ = notification.show();
        });
    }

    fn show(&self, activation_token: Option<&str>) {
        let Some(window) = self.handle.get_webview_window("main") else { return };
        let token = activation_token.map(str::to_owned);
        // GTK may only be used on the main thread, which this is not.
        let _ = self.handle.run_on_main_thread(move || {
            // A launch's token lets the compositor allow the focus; the window is a GTK one.
            #[cfg(target_os = "linux")]
            if let (Some(token), Ok(gtk_window)) = (&token, window.gtk_window()) {
                gtk::prelude::GtkWindowExt::set_startup_id(&gtk_window, token);
            }
            #[cfg(not(target_os = "linux"))]
            let _ = token;
            let _ = window.show();
            let _ = window.unminimize();
            let _ = window.set_focus();
        });
    }

    fn restart(&self) {
        self.restarting.store(true, Ordering::SeqCst);
        let backend = self.backend.lock().ok().and_then(|mut slot| slot.take());
        let (handle, paths, installed) = (self.handle.clone(), self.paths.clone(), self.installed.clone());
        std::thread::spawn(move || {
            let restarted = match backend {
                Some(backend) => relaunch(backend, &paths, &installed, STOP_GRACE).map_err(anyhow::Error::new),
                None => Err(anyhow::anyhow!("the backend is already gone")),
            };
            match restarted {
                Ok(()) => handle.exit(0),
                Err(error) => {
                    eprintln!("akshually: can't restart: {error:#}");
                    handle.exit(1);
                }
            }
        });
    }
}

/// The `akshually` binary that serves the backend: the one beside this shell, which is how both
/// are installed, unless the environment names another.
fn cli() -> Result<PathBuf> {
    if let Some(path) = std::env::var_os(CLI_ENV) {
        return Ok(PathBuf::from(path));
    }
    let shell = current_exe().context("can't find the akshually shell")?;
    let beside = shell.with_file_name("akshually");
    if !beside.is_file() {
        bail!("can't find the akshually binary beside the shell, at {}", beside.display());
    }
    Ok(beside)
}
