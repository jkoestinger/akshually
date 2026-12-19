//! The shell's hold on the backend (ADR 0005): starting it with a free port and a token of this
//! launch only, waiting until it serves, and stopping it. The backend ends with its stdin: the
//! shell keeps the pipe's write end, so the end of the Window, and the end of the shell by any
//! means, close it. It also does what the backend asks of the shell: desktop notifications, and
//! installing and restarting into an Update (ADR 0003).

#![warn(clippy::unwrap_used)] // Tests may unwrap; production code may not (CODING_STANDARDS.md).

mod link;
mod relaunch;
mod serve;
mod updates;

pub use link::LinkError;
pub use relaunch::{RelaunchError, relaunch};
pub use serve::{Desktop, serve};
pub use updates::{CHECK_EVERY, InstallError, Updates, check_and_report, watch_updates};

use std::fs::File;
use std::io::{self, Read};
use std::net::{Ipv4Addr, SocketAddr, TcpStream};
use std::process::{Child, ChildStdin, Command, ExitStatus, Stdio};
use std::time::{Duration, Instant};

use akshually::backend_start::{PORT_ENV, free_port};
use thiserror::Error;

/// The environment variable that carries the token the Window opens its pages with.
const TOKEN_ENV: &str = "AKSHUALLY_TOKEN";
/// Tells the backend to stop when its stdin closes, which is how the shell ends it.
const EXIT_ON_EOF_ENV: &str = "AKSHUALLY_EXIT_ON_STDIN_EOF";
/// How often to look whether the backend serves, or has stopped.
const POLL: Duration = Duration::from_millis(20);
/// How long to wait for one connection to the backend's port while waiting for it to serve.
const CONNECT_TIMEOUT: Duration = Duration::from_millis(200);

/// A running backend that the shell started.
pub struct Backend {
    child: Child,
    /// The write end of the backend's stdin; closing it asks the backend to stop.
    stdin: Option<ChildStdin>,
    port: u16,
    token: String,
}

/// Why a backend couldn't be started.
#[derive(Debug, Error)]
pub enum LaunchError {
    /// Picking a free loopback port failed.
    #[error("can't find a free port")]
    Port(#[source] io::Error),
    /// Generating the per-launch Window token failed.
    #[error("can't make a token for this launch")]
    Token(#[source] io::Error),
    /// Spawning the backend executable failed.
    #[error("can't start the backend {program:?}")]
    Start {
        /// The backend executable that failed to start.
        program: std::ffi::OsString,
        /// The underlying I/O error from spawning the process.
        #[source]
        source: io::Error,
    },
}

/// Why a backend isn't serving.
#[derive(Debug, Error)]
pub enum ReadyError {
    /// It stopped first, as when another app already serves the same state directory.
    #[error("the backend stopped before it served ({0})")]
    Exited(ExitStatus),
    /// It didn't serve in time.
    #[error("the backend didn't serve in time")]
    TimedOut,
}

impl Backend {
    /// Runs `command` as the backend, with a free loopback port, a token for this launch and its
    /// stdin piped from here; its output stays where the shell's goes.
    pub fn launch(mut command: Command) -> Result<Backend, LaunchError> {
        let port = free_port().map_err(LaunchError::Port)?;
        let token = new_token().map_err(LaunchError::Token)?;
        let mut child = command
            .env(PORT_ENV, port.to_string())
            .env(TOKEN_ENV, &token)
            .env(EXIT_ON_EOF_ENV, "1")
            .stdin(Stdio::piped())
            .spawn()
            .map_err(|source| LaunchError::Start { program: command.get_program().to_owned(), source })?;
        let stdin = child.stdin.take();
        Ok(Backend { child, stdin, port, token })
    }

    /// The port the backend serves the pages on.
    pub fn port(&self) -> u16 {
        self.port
    }

    /// The token of this launch.
    pub fn token(&self) -> &str {
        &self.token
    }

    /// The address the Window opens: the backend trades the token for a cookie there.
    pub fn window_url(&self) -> String {
        format!("http://127.0.0.1:{}/?token={}", self.port, self.token)
    }

    /// Waits until the backend accepts connections on its port.
    pub fn wait_ready(&mut self, timeout: Duration) -> Result<(), ReadyError> {
        let deadline = Instant::now() + timeout;
        let address = SocketAddr::from((Ipv4Addr::LOCALHOST, self.port));
        loop {
            // Looked at first: a port someone else holds mustn't pass for the backend's.
            if let Some(status) = self.exited() {
                return Err(ReadyError::Exited(status));
            }
            if TcpStream::connect_timeout(&address, CONNECT_TIMEOUT).is_ok() {
                return Ok(());
            }
            if Instant::now() >= deadline {
                return Err(ReadyError::TimedOut);
            }
            std::thread::sleep(POLL);
        }
    }

    /// How the backend ended, if it has.
    pub fn exited(&mut self) -> Option<ExitStatus> {
        self.child.try_wait().ok().flatten()
    }

    /// Stops the backend: closes its stdin, waits up to `grace` for it to finish (which frees
    /// its port and socket), then kills it.
    pub fn stop(mut self, grace: Duration) {
        self.stdin = None;
        let deadline = Instant::now() + grace;
        while self.exited().is_none() {
            if Instant::now() >= deadline {
                // Already gone is fine; there is nothing else to do about a failure to kill.
                let _ = self.child.kill();
                let _ = self.child.wait();
                return;
            }
            std::thread::sleep(POLL);
        }
    }
}

/// 32 random bytes as hex, from the system's source.
fn new_token() -> io::Result<String> {
    let mut bytes = [0u8; 32];
    File::open("/dev/urandom").and_then(|mut random| random.read_exact(&mut bytes))?;
    Ok(bytes.iter().map(|b| format!("{b:02x}")).collect())
}

/// The class the Window presents, as the Wayland app id and the X11 `WM_CLASS`: the name of the
/// desktop entry (`StartupWMClass` in `packaging/linux`), which is how the desktop matches the
/// Window to the launcher's icon. The old app presented the same.
pub const WINDOW_CLASS: &str = "akshually";

/// Makes the Window present [`WINDOW_CLASS`]. GTK takes the class from the program's name, which
/// is the binary's (`akshually-shell`) unless it is set first, so this runs before anything
/// initialises GTK. Tauri sets no application id of its own unless asked to.
#[cfg(target_os = "linux")]
pub fn present_window_class() {
    gtk::glib::set_prgname(Some(WINDOW_CLASS));
}
