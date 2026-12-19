//! Restarting the app into an installed Update.

use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use akshually::backend_start::CLI_ENV;
use akshually::{Paths, ipc};
use thiserror::Error;

use crate::Backend;

/// How often to look whether the old backend's socket has stopped answering.
const SOCKET_POLL: Duration = Duration::from_millis(20);

/// Why the app couldn't be restarted into the Update.
#[derive(Debug, Error)]
pub enum RelaunchError {
    /// Spawning the updated `akshually` binary failed.
    #[error("can't start the updated akshually at {}", path.display())]
    Start {
        /// Path of the updated `akshually` binary.
        path: PathBuf,
        /// The underlying I/O error from spawning the process.
        #[source]
        source: std::io::Error,
    },
}

/// Stops `backend`, waits until its socket stops answering, and starts `installed app` on its
/// own. The new `akshually app` exits quietly while a socket answers, so the order matters.
/// The caller exits afterwards, which closes the Window.
pub fn relaunch(backend: Backend, paths: &Paths, installed: &Path, grace: Duration) -> Result<(), RelaunchError> {
    backend.stop(grace);
    let deadline = Instant::now() + grace;
    while ipc::connect(paths).is_ok() && Instant::now() < deadline {
        std::thread::sleep(SOCKET_POLL);
    }
    Command::new(installed)
        .arg("app")
        // The new app finds its own binaries beside itself.
        .env_remove(CLI_ENV)
        .stdin(Stdio::null())
        // A group of its own, so it outlives this shell.
        .process_group(0)
        .spawn()
        .map_err(|source| RelaunchError::Start { path: installed.to_owned(), source })?;
    Ok(())
}
