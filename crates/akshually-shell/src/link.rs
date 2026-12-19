//! The shell's link to the backend, over the socket the CLI uses (protocol 3): the `shell` op
//! attaches it and the connection then carries one line per request of the backend; what the
//! shell tells the backend goes in one-shot requests of their own.

use std::io::{self, BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::time::Duration;

use akshually::Paths;
use akshually::ipc::proto::VERSION as PROTOCOL;
use serde_json::{Value, json};
use thiserror::Error;

/// How long the backend has to answer a one-shot request: it answers at once.
const REPLY_TIMEOUT: Duration = Duration::from_secs(10);

/// Why the link to the backend failed.
#[derive(Debug, Error)]
pub enum LinkError {
    /// Connecting to the backend's Unix socket failed.
    #[error("can't reach the backend's socket")]
    Connect(#[source] io::Error),
    /// Configuring the socket's read timeout failed.
    #[error("can't set the read timeout")]
    Timeout(#[source] io::Error),
    /// Writing a request line to the backend failed.
    #[error("can't write to the backend")]
    Write(#[source] io::Error),
    /// Reading a message line from the backend failed.
    #[error("can't read from the backend")]
    Read(#[source] io::Error),
    /// Parsing a JSON line from the backend failed.
    #[error("the backend's message makes no sense")]
    Malformed(#[source] serde_json::Error),
    /// The backend rejected the shell's attach handshake.
    #[error("the backend refused the shell: {0}")]
    Refused(String),
    /// The backend answered a one-shot request with an error.
    #[error("{0}")]
    Failed(String),
    /// The backend's reply contained neither an `ok` nor an `err` field.
    #[error("the backend's reply is neither ok nor an error")]
    NoReply,
}

/// What the backend asks of the shell.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum Request {
    /// Show a desktop notification, if the Window is not focused.
    Notify { title: String, body: String },
    /// Install the Release found by the last check.
    Install,
    /// Restart the app into the installed Update.
    Restart,
    /// Raise the Window: akshually was launched again while it runs. The launch's XDG activation
    /// token lets the compositor allow it.
    Show { activation_token: Option<String> },
}

/// What the shell tells the backend about the Update.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum Report {
    /// A newer Release than this install exists.
    Available(String),
    /// The Release is installed.
    Installed(String),
    /// Installing failed, for this reason.
    Failed(String),
}

/// The attached connection the backend's requests arrive on.
pub(crate) struct Link {
    lines: BufReader<UnixStream>,
}

impl Link {
    /// Attaches to the backend serving `paths`, as the shell that launched it (`token`).
    pub(crate) fn attach(paths: &Paths, token: &str) -> Result<Link, LinkError> {
        let mut stream = UnixStream::connect(paths.socket()).map_err(LinkError::Connect)?;
        write_line(&mut stream, &json!({"v": PROTOCOL, "op": "shell", "token": token}))?;
        let mut lines = BufReader::new(stream);
        read_reply(&mut lines).map_err(|error| match error {
            LinkError::Failed(message) => LinkError::Refused(message),
            other => other,
        })?;
        Ok(Link { lines })
    }

    /// The next request of the backend, waiting for it; `None` when the backend hung up.
    pub(crate) fn next_request(&mut self) -> Result<Option<Request>, LinkError> {
        loop {
            let mut line = String::new();
            if self.lines.read_line(&mut line).map_err(LinkError::Read)? == 0 {
                return Ok(None);
            }
            let message: Value = serde_json::from_str(&line).map_err(LinkError::Malformed)?;
            let text = |key: &str| message[key].as_str().unwrap_or_default().to_owned();
            match message["event"].as_str() {
                Some("notify") => return Ok(Some(Request::Notify { title: text("title"), body: text("body") })),
                Some("install") => return Ok(Some(Request::Install)),
                Some("restart") => return Ok(Some(Request::Restart)),
                Some("show") => {
                    let activation_token = message["activation_token"].as_str().map(str::to_owned);
                    return Ok(Some(Request::Show { activation_token }));
                }
                // A newer backend may ask for more than this shell knows; it can't be answered.
                _ => {}
            }
        }
    }
}

/// Tells the backend serving `paths` how the Update stands.
pub(crate) fn report(paths: &Paths, report: &Report) -> Result<(), LinkError> {
    let request = match report {
        Report::Available(version) => json!({"v": PROTOCOL, "op": "update_available", "version": version}),
        Report::Installed(version) => json!({"v": PROTOCOL, "op": "update_installed", "version": version}),
        Report::Failed(message) => json!({"v": PROTOCOL, "op": "update_failed", "message": message}),
    };
    let mut stream = UnixStream::connect(paths.socket()).map_err(LinkError::Connect)?;
    stream.set_read_timeout(Some(REPLY_TIMEOUT)).map_err(LinkError::Timeout)?;
    write_line(&mut stream, &request)?;
    read_reply(&mut BufReader::new(stream))
}

fn write_line(stream: &mut UnixStream, value: &Value) -> Result<(), LinkError> {
    writeln!(stream, "{value}").map_err(LinkError::Write)
}

/// Reads one reply line: `Ok` for an `ok`, the backend's message for an `err`.
fn read_reply(lines: &mut BufReader<UnixStream>) -> Result<(), LinkError> {
    let mut line = String::new();
    lines.read_line(&mut line).map_err(LinkError::Read)?;
    let reply: Value = serde_json::from_str(&line).map_err(LinkError::Malformed)?;
    if reply.get("ok").is_some() {
        return Ok(());
    }
    match reply["err"]["message"].as_str() {
        Some(message) => Err(LinkError::Failed(message.to_owned())),
        None => Err(LinkError::NoReply),
    }
}
