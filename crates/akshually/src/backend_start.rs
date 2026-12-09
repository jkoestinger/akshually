//! What the CLI and the shell agree on about starting the backend (ADR 0005): the environment
//! variables they pass to each other, where a release keeps its executable, and the two small
//! things both need to do it.

use std::io;
use std::net::{Ipv4Addr, TcpListener};
use std::path::PathBuf;

/// The environment variable that carries the port the backend serves the Window's pages on.
pub const PORT_ENV: &str = "AKSHUALLY_PORT";
/// Names the `akshually` binary that serves the backend, which the shell starts it with.
pub const CLI_ENV: &str = "AKSHUALLY_CLI";
/// The backend's executable, relative to the directory of its release.
pub const RELEASE_BINARY: &str = "bin/akshually";

/// A free loopback port. Another program could take it before the backend binds it, which the
/// backend reports by not starting.
pub fn free_port() -> io::Result<u16> {
    Ok(TcpListener::bind((Ipv4Addr::LOCALHOST, 0))?.local_addr()?.port())
}

/// The running executable's real path, symlinks resolved: `/proc/self/exe` names a binary an
/// Update has replaced "(deleted)", so the path is resolved at startup.
pub fn current_exe() -> io::Result<PathBuf> {
    std::env::current_exe()?.canonicalize()
}
