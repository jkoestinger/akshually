//! Where the backend and the shell are, besides the ones a developer names in the environment:
//! inside the macOS bundle, or embedded in the Linux binary (ADR 0005).

use std::path::PathBuf;

use akshually::payload::Unpacked;
use akshually_core::Paths;
use akshually_core::backend::{RELEASE_BINARY, current_exe};

/// The backend's release in the bundle this binary is in (`Akshually.app/Contents/Resources/backend`),
/// if it is in one.
pub(crate) fn bundled_release() -> Option<PathBuf> {
    let exe = current_exe().ok()?;
    let release = exe.parent()?.parent()?.join("Resources/backend");
    release.join(RELEASE_BINARY).is_file().then_some(release)
}

/// The payload embedded in this binary, unpacked into the state directory.
#[cfg(feature = "embedded")]
pub(crate) fn unpacked(paths: &Paths) -> anyhow::Result<Option<Unpacked>> {
    use anyhow::Context;

    static PAYLOAD: &[u8] = include_bytes!(env!("AKSHUALLY_PAYLOAD_PATH"));
    let root = paths.state.join("backend");
    let unpacked = akshually::payload::unpack(PAYLOAD, env!("AKSHUALLY_PAYLOAD_HASH"), &root)
        .context("can't start the akshually backend")?;
    Ok(Some(unpacked))
}

/// A binary built without a payload (a developer's, or macOS's) has none.
#[cfg(not(feature = "embedded"))]
pub(crate) fn unpacked(_paths: &Paths) -> anyhow::Result<Option<Unpacked>> {
    Ok(None)
}
