//! The shell's side of the update (ADR 0003): looking for a newer Release and installing it over
//! the `akshually` install. Only the shell checks, at launch and daily, never a CLI call.

use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use akshually_core::update::{Release, UpdateError, Updater, Version};
use akshually_core::{Paths, Settings};

use crate::link::{Report, report};

/// How often the running app looks for a newer Release.
pub const CHECK_EVERY: Duration = Duration::from_secs(24 * 60 * 60);

/// Why installing the Update failed.
#[derive(Debug, thiserror::Error)]
pub enum InstallError {
    /// No check found a Release, so there is nothing to install.
    #[error("no newer release has been found, so there is nothing to install")]
    NothingFound,
    /// Downloading or installing it failed.
    #[error(transparent)]
    Update(#[from] UpdateError),
}

/// Looks for a newer Release and installs it, remembering the one the last check found.
pub struct Updates {
    updater: Updater,
    /// The config file, read at every check: `check_for_updates = false` stops it.
    settings_file: PathBuf,
    found: Mutex<Option<Release>>,
}

impl Updates {
    /// Updates the install `updater` replaces, honouring the settings in `settings_file`.
    pub fn new(updater: Updater, settings_file: PathBuf) -> Self {
        Updates { updater, settings_file, found: Mutex::new(None) }
    }

    /// The version of a Release newer than the running install, if there is one; `None` without
    /// a request when `check_for_updates` is off. A stable install is offered stable Releases
    /// only, a pre-release the newest of any. Blocks on the network.
    pub fn check(&self) -> Result<Option<Version>, UpdateError> {
        // A config the app can't read is the backend's to report; the check runs as by default.
        if !Settings::load(&self.settings_file).unwrap_or_default().check_for_updates {
            return Ok(None);
        }
        let release = self.updater.newer()?;
        let version = release.as_ref().map(|r| r.version.clone());
        if let Ok(mut found) = self.found.lock() {
            *found = release;
        }
        Ok(version)
    }

    /// Installs the Release the last check found over the install, and returns its version.
    /// Blocks on the network.
    pub fn install(&self) -> Result<Version, InstallError> {
        let release = self.found.lock().ok().and_then(|found| found.clone()).ok_or(InstallError::NothingFound)?;
        self.updater.install(&release)?;
        Ok(release.version)
    }
}

/// Checks once and tells the backend about a newer Release. A failure is only logged: the human
/// can't act on it, and the next check is a day away.
pub fn check_and_report(paths: &Paths, updates: &Updates) {
    match updates.check() {
        Ok(Some(version)) => {
            if let Err(error) = report(paths, &Report::Available(version.to_string())) {
                eprintln!("akshually: can't tell the backend about version {version}: {error:#}");
            }
        }
        Ok(None) => {}
        Err(error) => eprintln!("akshually: couldn't look for a newer release: {error}"),
    }
}

/// Checks now and then every `every`, on a thread of its own, until the process ends.
pub fn watch_updates(paths: Paths, updates: Arc<Updates>, every: Duration) {
    std::thread::spawn(move || {
        loop {
            check_and_report(&paths, &updates);
            std::thread::sleep(every);
        }
    });
}
