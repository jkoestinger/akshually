//! Running the app: starting the Elixir backend, which serves the CLI's socket and the Window's
//! pages (ADR 0005). The backend holds all the review logic; this binary only starts it.

use std::net::TcpListener;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

use anyhow::{Context, Result, bail};

use akshually_core::{Paths, ipc};

use crate::embedded;
use crate::window;

/// The directory of a backend's release (`MIX_ENV=prod mix release`, in `backend/`), which a
/// developer names to run it instead of the one in the bundle or in the binary.
const BACKEND_ENV: &str = "AKSHUALLY_BACKEND";
/// The port the Window's pages are served on, for a URL that stays the same between runs; a free
/// one is picked otherwise.
const PORT_ENV: &str = "AKSHUALLY_PORT";

/// `akshually app`: serves the CLI and the Window's pages until the process is stopped, by
/// becoming the backend. Does nothing, successfully, when an app already serves this state.
///
/// Unless `headless`, this hands over to the Tauri shell, which shows the Window and stops the
/// backend when it closes. Headless, the backend serves the pages for a browser, which they
/// are open to on loopback, and WebKitGTK is not needed.
pub(crate) fn run(paths: &Paths, headless: bool) -> Result<ExitCode> {
    // The backend refuses a socket that answers too; asking first keeps the second launch quiet.
    if ipc::connect(paths).is_ok() {
        return Ok(ExitCode::SUCCESS);
    }
    if !headless {
        return window::open(paths);
    }
    let release = find_release(paths)?;
    let port = port()?;
    println!("akshually: serving the Window at http://127.0.0.1:{port}");
    // `exec` replaces this process, so a signal sent to the app reaches the backend itself.
    let error = Command::new(release.join("bin/akshually"))
        .arg("start")
        .env("AKSHUALLY_STATE_DIR", &paths.state)
        .env("AKSHUALLY_RUNTIME_DIR", &paths.runtime)
        .env(PORT_ENV, port.to_string())
        .exec();
    Err(error).with_context(|| format!("can't start the akshually backend in {}", release.display()))
}

/// The backend's release directory: the one the environment names, else the one in the bundle
/// this binary is in, else the one embedded in this binary, which is unpacked first if need be.
fn find_release(paths: &Paths) -> Result<PathBuf> {
    if let Some(dir) = std::env::var_os(BACKEND_ENV).map(PathBuf::from) {
        if !is_release(&dir) {
            bail!("{} is not a release of the akshually backend: it has no bin/akshually", dir.display());
        }
        return Ok(dir);
    }
    if let Some(dir) = embedded::bundled_release() {
        return Ok(dir);
    }
    if let Some(unpacked) = embedded::unpacked(paths)? {
        return Ok(unpacked.release());
    }
    bail!("can't find the akshually backend: set {BACKEND_ENV} to the directory of its release (`mix release`)");
}

fn is_release(dir: &Path) -> bool {
    dir.join("bin/akshually").is_file()
}

/// The port from the environment, else a free loopback one. Another program could take a free
/// port before the backend binds it, which the backend reports by not starting.
fn port() -> Result<u16> {
    if let Some(port) = std::env::var_os(PORT_ENV) {
        return port.to_string_lossy().parse().with_context(|| format!("{PORT_ENV} is not a port number"));
    }
    let listener = TcpListener::bind(("127.0.0.1", 0)).context("can't find a free port")?;
    Ok(listener.local_addr().context("can't read the free port")?.port())
}
