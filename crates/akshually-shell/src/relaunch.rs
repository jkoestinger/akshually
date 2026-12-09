//! Restarting the app into an installed Update.

use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use akshually_core::{Paths, ipc};
use anyhow::{Context, Result};

use crate::Backend;

/// Stops `backend`, waits until its socket stops answering, and starts `installed app` on its
/// own. The new `akshually app` exits quietly while a socket answers, so the order matters.
/// The caller exits afterwards, which closes the Window.
pub fn relaunch(backend: Backend, paths: &Paths, installed: &Path, grace: Duration) -> Result<()> {
    backend.stop(grace);
    let deadline = Instant::now() + grace;
    while ipc::connect(paths).is_ok() && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(20));
    }
    Command::new(installed)
        .arg("app")
        // The new app finds its own binaries beside itself.
        .env_remove("AKSHUALLY_CLI")
        .stdin(Stdio::null())
        // A group of its own, so it outlives this shell.
        .process_group(0)
        .spawn()
        .with_context(|| format!("can't start the updated akshually at {}", installed.display()))?;
    Ok(())
}
