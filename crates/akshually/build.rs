//! With the `embedded` feature, names the payload to embed (`AKSHUALLY_PAYLOAD`, made by
//! `packaging/payload.sh`) and the hash of its content, which keys the directory it unpacks to.

use std::fmt::Write;
use std::path::PathBuf;

use sha2::{Digest, Sha256};

fn main() {
    println!("cargo:rerun-if-env-changed=AKSHUALLY_PAYLOAD");
    if std::env::var_os("CARGO_FEATURE_EMBEDDED").is_none() {
        return;
    }
    let Some(path) = std::env::var_os("AKSHUALLY_PAYLOAD").map(PathBuf::from) else {
        panic!("the `embedded` feature needs AKSHUALLY_PAYLOAD, the path of the payload packaging/payload.sh makes");
    };
    let path = path.canonicalize().unwrap_or_else(|e| panic!("can't find the payload {}: {e}", path.display()));
    println!("cargo:rerun-if-changed={}", path.display());
    let bytes = std::fs::read(&path).unwrap_or_else(|e| panic!("can't read the payload {}: {e}", path.display()));
    let hash = Sha256::digest(&bytes).iter().fold(String::new(), |mut hex, byte| {
        let _ = write!(hex, "{byte:02x}");
        hex
    });
    println!("cargo:rustc-env=AKSHUALLY_PAYLOAD_PATH={}", path.display());
    println!("cargo:rustc-env=AKSHUALLY_PAYLOAD_HASH={hash}");
}
