//! The CLI's end of the local channel: one connection to the running app per request.

use std::io::{self, BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::path::Path;

use serde::de::{DeserializeOwned, IgnoredAny};

use super::proto::{Envelope, ErrorCode, ErrorReply, LocalOptions, Reply, Request, VERSION};
use crate::update::Version;
use crate::{Anchor, NewComment, Outcome, Paths, ThreadId};

/// Why a request to the running app failed.
#[derive(Debug, thiserror::Error)]
pub enum ClientError {
    /// Reading from or writing to the app's socket failed.
    #[error("lost the connection to akshually: {0}")]
    Io(#[from] io::Error),
    /// The CLI couldn't print what it received; the app keeps it for the next `review`.
    #[error("can't print the outcome, so the next `review` receives it again: {0}")]
    Print(io::Error),
    /// The app closed the connection before answering: it restarted, for an update, or quit.
    #[error("the akshually app restarted (or quit) before it answered; run the command again")]
    AppGone,
    /// The running app sent a reply that doesn't match the wire format.
    #[error("akshually sent a reply this CLI doesn't understand: {0}")]
    Protocol(String),
    /// The running app refused or failed the request.
    #[error(transparent)]
    App(#[from] ErrorReply),
}

/// An error on the connection to the app: the app closing it is [`ClientError::AppGone`].
fn on_socket(error: io::Error) -> ClientError {
    match error.kind() {
        io::ErrorKind::UnexpectedEof | io::ErrorKind::ConnectionReset | io::ErrorKind::BrokenPipe => {
            ClientError::AppGone
        }
        _ => ClientError::Io(error),
    }
}

/// Connects to the running app. `NotFound` or `ConnectionRefused` mean no app is running.
pub fn connect(paths: &Paths) -> io::Result<Connection> {
    Ok(Connection { stream: UnixStream::connect(paths.socket())? })
}

/// The environment variable a launcher from the desktop sets to let the app it starts take the
/// focus (XDG activation).
const ACTIVATION_TOKEN_ENV: &str = "XDG_ACTIVATION_TOKEN";

/// Launching the app while it runs: asks the running app to raise its Window, with this launch's
/// activation token. Returns whether an app is running, which has nothing more to do.
pub fn raise_running(paths: &Paths) -> bool {
    let Ok(connection) = connect(paths) else { return false };
    // The app is there even when it can't raise anything (a headless one has no Window).
    let _ = connection.show(std::env::var(ACTIVATION_TOKEN_ENV).ok());
    true
}

/// One connection to the running app, used for exactly one request.
pub struct Connection {
    stream: UnixStream,
}

impl Connection {
    /// Asks for review of the local work in `cwd` and blocks until the human answers, then
    /// hands the outcome to `deliver` (which prints it). It is acknowledged only once `deliver`
    /// succeeds; until then the app keeps it for the next `review` call.
    pub fn review(
        self,
        cwd: &Path,
        local: LocalOptions,
        deliver: impl FnOnce(&Outcome) -> io::Result<()>,
    ) -> Result<Outcome, ClientError> {
        self.wait(Request::Review { cwd: cwd.to_owned(), local, pr: None }, deliver)
    }

    /// As co-Reviewer of the Pull Request at `url`, hands the agent's Drafts to the human and
    /// blocks until the human Publishes or abandons, like `review`.
    pub fn co_review(
        self,
        url: &str,
        deliver: impl FnOnce(&Outcome) -> io::Result<()>,
    ) -> Result<Outcome, ClientError> {
        let request = Request::Review { cwd: Default::default(), local: LocalOptions::default(), pr: Some(url.into()) };
        self.wait(request, deliver)
    }

    /// Opens or reconnects to a standalone Walkthrough Session and blocks until the human
    /// answers or closes it, handing the outcome to `deliver` before acknowledging it.
    pub fn walkthrough(
        self,
        cwd: &Path,
        session: Option<&str>,
        walkthrough: Option<serde_json::Value>,
        deliver: impl FnOnce(&Outcome) -> io::Result<()>,
    ) -> Result<Outcome, ClientError> {
        let request = Request::Walkthrough {
            cwd: cwd.to_owned(),
            session: session.map(Into::into),
            review: None,
            pr: None,
            id: None,
            thread: None,
            walkthrough,
        };
        self.wait(request, deliver)
    }

    /// Attaches or updates a Walkthrough on a local or Pull Request Review Session and returns
    /// its Walkthrough ID (e.g. `W1`) immediately without blocking.
    pub fn attach_walkthrough(
        self,
        cwd: &Path,
        pr: Option<&str>,
        id: Option<&str>,
        thread: Option<&str>,
        walkthrough: serde_json::Value,
    ) -> Result<String, ClientError> {
        #[derive(serde::Deserialize)]
        struct Attached {
            walkthrough: String,
        }
        let request = Request::Walkthrough {
            cwd: cwd.to_owned(),
            session: None,
            review: Some(true),
            pr: pr.map(Into::into),
            id: id.map(Into::into),
            thread: thread.map(Into::into),
            walkthrough: Some(walkthrough),
        };
        self.call::<Attached>(request).map(|a| a.walkthrough)
    }

    /// Adds a co-Reviewer Draft at `anchor` on the Pull Request at `pr`, or without one on the
    /// local work in `cwd`, and returns its Thread.
    pub fn draft(
        self,
        cwd: &Path,
        pr: Option<&str>,
        anchor: Anchor,
        comment: NewComment,
    ) -> Result<ThreadId, ClientError> {
        #[derive(serde::Deserialize)]
        struct Drafted {
            thread: ThreadId,
        }
        let NewComment { body, suggestion } = comment;
        let request = Request::Draft { cwd: cwd.to_owned(), pr: pr.map(Into::into), anchor, body, suggestion };
        self.call::<Drafted>(request).map(|d| d.thread)
    }

    /// Sends a blocking `review` request, hands its outcome to `deliver`, then acknowledges it.
    fn wait(
        mut self,
        request: Request,
        deliver: impl FnOnce(&Outcome) -> io::Result<()>,
    ) -> Result<Outcome, ClientError> {
        self.send(request)?;
        let mut reader = BufReader::new(self.stream.try_clone()?);
        let outcome: Outcome = read_reply(&mut reader)?;
        deliver(&outcome).map_err(ClientError::Print)?;
        self.send(Request::Ack)?;
        read_reply::<IgnoredAny>(&mut reader)?;
        Ok(outcome)
    }

    /// Records the Session base for the local work in `cwd`.
    pub fn start(self, cwd: &Path) -> Result<(), ClientError> {
        self.call::<IgnoredAny>(Request::Start { cwd: cwd.to_owned() }).map(drop)
    }

    /// Replies to `thread` in the Session of `session`, `pr`, or without either of `cwd`,
    /// as the agent.
    pub fn reply(
        self,
        cwd: &Path,
        pr: Option<&str>,
        session: Option<&str>,
        thread: &ThreadId,
        body: &str,
    ) -> Result<(), ClientError> {
        let (cwd, pr, session, thread, body) =
            (cwd.to_owned(), pr.map(Into::into), session.map(Into::into), thread.clone(), body.to_owned());
        self.call::<IgnoredAny>(Request::Reply { cwd, pr, session, thread, body }).map(drop)
    }

    /// Resolves `thread` in the Session of `session`, `pr`, or without either of `cwd`, as
    /// the agent.
    pub fn resolve(
        self,
        cwd: &Path,
        pr: Option<&str>,
        session: Option<&str>,
        thread: &ThreadId,
    ) -> Result<(), ClientError> {
        let (cwd, pr, session, thread) = (cwd.to_owned(), pr.map(Into::into), session.map(Into::into), thread.clone());
        self.call::<IgnoredAny>(Request::Resolve { cwd, pr, session, thread }).map(drop)
    }

    /// Brings the running app's window up, activated with `activation_token` if given.
    pub fn show(self, activation_token: Option<String>) -> Result<(), ClientError> {
        self.call::<IgnoredAny>(Request::Show { activation_token }).map(drop)
    }

    /// Tells the running app that `akshually update` installed `version` over its install.
    pub fn update_installed(self, version: &Version) -> Result<(), ClientError> {
        self.call::<IgnoredAny>(Request::UpdateInstalled { version: version.to_string() }).map(drop)
    }

    fn call<T: DeserializeOwned>(mut self, request: Request) -> Result<T, ClientError> {
        self.send(request)?;
        read_reply(&mut BufReader::new(&self.stream))
    }

    fn send(&mut self, request: Request) -> Result<(), ClientError> {
        let mut line = serde_json::to_string(&Envelope::new(request)).expect("requests serialise");
        line.push('\n');
        self.stream.write_all(line.as_bytes()).map_err(on_socket)
    }
}

/// Reads one reply line, for a request whose `ok` carries a `T`.
fn read_reply<T: DeserializeOwned>(reader: &mut impl BufRead) -> Result<T, ClientError> {
    let mut reply = String::new();
    reader.read_line(&mut reply).map_err(on_socket)?;
    if reply.is_empty() {
        return Err(ClientError::AppGone);
    }
    let reply: Envelope<Reply> = serde_json::from_str(&reply).map_err(|e| ClientError::Protocol(e.to_string()))?;
    if reply.v != VERSION {
        return Err(ErrorReply::new(
            ErrorCode::Version,
            format!("the running akshually speaks protocol {}, this CLI {VERSION}; restart akshually", reply.v),
        )
        .into());
    }
    match reply.body {
        Reply::Ok(value) => serde_json::from_value(value).map_err(|e| ClientError::Protocol(e.to_string())),
        Reply::Err(error) => Err(error.into()),
    }
}
