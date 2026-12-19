//! The backend and the shell packed into the Linux binary, unpacked to disk on first run. The
//! directory is named by a hash of the payload, so a rebuilt binary never runs the backend an
//! older one unpacked, and copies of other versions are removed (ADR 0005).

use std::fs;
use std::io::{Read, Write};
use std::os::unix::fs::DirBuilderExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, SystemTime};

/// The prefix of the directory a payload is unpacked into before it is renamed to its key, so
/// that a directory with the key's name is always complete.
const TEMP_PREFIX: &str = ".unpack-";
/// How old an unfinished unpack must be to count as a crashed one: an unpack takes seconds, and
/// another instance may be in the middle of one.
const STALE_UNPACK: Duration = Duration::from_secs(3600);

/// Why a payload couldn't be unpacked.
#[derive(Debug, thiserror::Error)]
pub enum PayloadError {
    /// Unpacking the embedded payload into `path` failed.
    #[error("can't unpack the akshually backend into {}: {reason}", path.display())]
    Unpack {
        /// The target root directory for unpacking.
        path: PathBuf,
        /// What went wrong while creating, extracting or moving the payload.
        reason: String,
    },
}

/// A payload unpacked on disk.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Unpacked {
    dir: PathBuf,
}

impl Unpacked {
    /// The directory this payload was unpacked into.
    pub fn dir(&self) -> &Path {
        &self.dir
    }

    /// The backend's release, with `bin/akshually` in it.
    pub fn release(&self) -> PathBuf {
        self.dir.join("release")
    }

    /// The Tauri shell.
    pub fn shell(&self) -> PathBuf {
        self.dir.join("akshually-shell")
    }
}

/// Makes `payload` (a `.tar.gz` of `release/` and `akshually-shell`) available under `root/key`,
/// unpacking it unless that directory is there, and removes whatever else is in `root`, such as
/// the copies of other versions. `key` names the payload's content.
pub fn unpack(payload: &[u8], key: &str, root: &Path) -> Result<Unpacked, PayloadError> {
    let fail = |reason: String| PayloadError::Unpack { path: root.to_owned(), reason };
    let target = root.join(key);

    fs::DirBuilder::new().recursive(true).mode(0o700).create(root).map_err(|e| fail(e.to_string()))?;
    if !target.is_dir() {
        let scratch = tempfile::Builder::new()
            .prefix(TEMP_PREFIX)
            .tempdir_in(root)
            .map_err(|e| fail(format!("can't make a directory to unpack in: {e}")))?;
        extract(payload, scratch.path()).map_err(fail)?;
        // Another instance may have got there first, which is as good: `scratch` then goes.
        match fs::rename(scratch.path(), &target) {
            Ok(()) => {
                // Renamed away, so there is nothing to clean up.
                let _ = scratch.keep();
            }
            Err(_) if target.is_dir() => {}
            Err(e) => return Err(fail(e.to_string())),
        }
    }
    prune(root, key);
    Ok(Unpacked { dir: target })
}

/// Unpacks the `.tar.gz` into `into`, with the system's `tar`, as the updater does. `-m`: the
/// files' times are those of the build machine, whose clock may be ahead of this one.
fn extract(payload: &[u8], into: &Path) -> Result<(), String> {
    let mut tar = Command::new("tar")
        .args(["-xzmf", "-", "-C"])
        .arg(into)
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| format!("can't run tar: {e}"))?;
    let mut stdin = tar.stdin.take().ok_or("can't write to tar")?;
    // Read tar's messages while the payload is written: a full pipe of them would stop tar
    // reading, and us writing.
    let mut stderr = tar.stderr.take().ok_or("can't read from tar")?;
    let messages = std::thread::spawn(move || {
        let mut text = String::new();
        let _ = stderr.read_to_string(&mut text);
        text
    });
    // A broken pipe means tar gave up; its status and message say why, so the write's own
    // error only matters when tar succeeded.
    let written = stdin.write_all(payload);
    drop(stdin);
    let status = tar.wait().map_err(|e| format!("can't wait for tar: {e}"))?;
    let messages = messages.join().unwrap_or_default();
    if !status.success() {
        return Err(format!("tar failed: {}", messages.trim()));
    }
    written.map_err(|e| format!("can't write to tar: {e}"))
}

/// Removes everything in `root` but `keep`, the unpacks that may be in progress and the copies a
/// process runs from. Best-effort:
/// a copy that can't be removed stays for the next start.
fn prune(root: &Path, keep: &str) {
    let Ok(entries) = fs::read_dir(root) else { return };
    for entry in entries.flatten() {
        let name = entry.file_name();
        let name = name.to_string_lossy();
        let path = entry.path();
        if name == keep || (name.starts_with(TEMP_PREFIX) && !is_stale(&path)) || in_use(&path) {
            continue;
        }
        let _ = if path.is_dir() { fs::remove_dir_all(&path) } else { fs::remove_file(&path) };
    }
}

/// Whether a process runs a program from `dir`: the shell of an earlier version, or the backend
/// that is still shutting down after a Restart, which must not lose its files meanwhile. Looks at
/// `/proc`, where this payload's Linux is.
fn in_use(dir: &Path) -> bool {
    // `/proc` has resolved paths, and `dir` may be behind a symlink.
    let Ok(dir) = dir.canonicalize() else { return false };
    let Ok(processes) = fs::read_dir("/proc") else { return false };
    processes
        .flatten()
        .filter(|process| process.file_name().to_string_lossy().bytes().all(|b| b.is_ascii_digit()))
        .any(|process| fs::read_link(process.path().join("exe")).is_ok_and(|exe| exe.starts_with(&dir)))
}

fn is_stale(path: &Path) -> bool {
    fs::metadata(path)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|modified| SystemTime::now().duration_since(modified).ok())
        .is_some_and(|age| age > STALE_UNPACK)
}
