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

pub use relaunch::relaunch;
pub use serve::{Desktop, serve};
pub use updates::{CHECK_EVERY, InstallError, Updates, check_and_report, watch_updates};

use std::ffi::OsString;
use std::fs::File;
use std::io::{self, Read};
use std::net::{Ipv4Addr, SocketAddr, TcpListener, TcpStream};
use std::process::{Child, ChildStdin, Command, ExitStatus, Stdio};
use std::time::{Duration, Instant};

use anyhow::{Context, Result};

/// The environment variable that carries the port the backend serves the Window's pages on.
const PORT_ENV: &str = "AKSHUALLY_PORT";
/// The environment variable that carries the token the Window opens its pages with.
const TOKEN_ENV: &str = "AKSHUALLY_TOKEN";
/// Tells the backend to stop when its stdin closes, which is how the shell ends it.
const EXIT_ON_EOF_ENV: &str = "AKSHUALLY_EXIT_ON_STDIN_EOF";
/// How often to look whether the backend serves, or has stopped.
const POLL: Duration = Duration::from_millis(20);

/// The command that runs a backend, and what is passed to it besides the shell's own settings.
pub struct Launch {
    command: Command,
}

impl Launch {
    /// Runs `program`.
    pub fn new(program: impl Into<OsString>) -> Self {
        Launch { command: Command::new(program.into()) }
    }

    /// Adds an argument.
    #[must_use]
    pub fn arg(mut self, arg: impl Into<OsString>) -> Self {
        self.command.arg(arg.into());
        self
    }

    /// Adds arguments.
    #[must_use]
    pub fn args<I, S>(mut self, args: I) -> Self
    where
        I: IntoIterator<Item = S>,
        S: Into<OsString>,
    {
        self.command.args(args.into_iter().map(Into::into));
        self
    }

    /// Sets an environment variable of the backend.
    #[must_use]
    pub fn env(mut self, key: impl Into<OsString>, value: impl Into<OsString>) -> Self {
        self.command.env(key.into(), value.into());
        self
    }
}

/// A running backend that the shell started.
pub struct Backend {
    child: Child,
    /// The write end of the backend's stdin; closing it asks the backend to stop.
    stdin: Option<ChildStdin>,
    port: u16,
    token: String,
}

/// Why a backend isn't serving.
#[derive(Debug)]
pub enum ReadyError {
    /// It stopped first, as when another app already serves the same state directory.
    Exited(ExitStatus),
    /// It didn't serve in time.
    TimedOut,
}

impl Backend {
    /// Starts the backend with a free loopback port, a token for this launch and its stdin
    /// piped from here; its output stays where the shell's goes.
    pub fn launch(launch: Launch) -> Result<Backend> {
        let port = free_port()?;
        let token = new_token()?;
        let mut command = launch.command;
        let mut child = command
            .env(PORT_ENV, port.to_string())
            .env(TOKEN_ENV, &token)
            .env(EXIT_ON_EOF_ENV, "1")
            .stdin(Stdio::piped())
            .spawn()
            .with_context(|| format!("can't start the backend {:?}", command.get_program()))?;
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
            if TcpStream::connect_timeout(&address, POLL * 10).is_ok() {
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

/// A free loopback port. Another program could take it before the backend binds it, which the
/// backend reports by not starting.
fn free_port() -> Result<u16> {
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).context("can't find a free port")?;
    Ok(listener.local_addr().context("can't read the free port")?.port())
}

/// 32 random bytes as hex, from the system's source.
fn new_token() -> Result<String> {
    let mut bytes = [0u8; 32];
    File::open("/dev/urandom")
        .and_then(|mut random| random.read_exact(&mut bytes))
        .map_err(|e: io::Error| anyhow::Error::new(e))
        .context("can't make a token for this launch")?;
    Ok(bytes.iter().map(|b| format!("{b:02x}")).collect())
}
