//! The wire format: one JSON object per line, one request per connection, each answered by
//! exactly one reply (possibly after a long wait). The backend serves it (`Akshually.Socket`).
//!
//! ```jsonc
//! {"v":3,"op":"review","cwd":"/abs/repo","base":"main"} // client → app; options optional
//! {"v":3,"ok":{"outcome":"approved"}}                // app → client
//! {"v":3,"err":{"code":"version","message":"…"}}
//! ```
//!
//! `review` is the one exception: once the CLI has printed the outcome, it sends
//! `{"v":3,"op":"ack"}` on the same connection and the app replies `{"v":3,"ok":{}}`. A Round
//! or Verdict never acknowledged (the CLI died before printing it) goes to the next `review`.

use std::path::PathBuf;

use serde::{Deserialize, Serialize};

use crate::{Anchor, ThreadId};

/// Bumped on any incompatible change, so a newer CLI can tell an older running app apart.
pub const VERSION: u32 = 3;

/// Which local changes make up a Changeset; every field is optional.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
pub struct LocalOptions {
    /// Show the changes since HEAD's merge-base with this ref, instead of the default branch.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub base: Option<String>,
    /// Show exactly a commit range, `<from>..<to>` or `<from>...<to>` (since their
    /// merge-base), instead of the branch and its uncommitted changes.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub range: Option<String>,
    /// Include untracked, non-ignored files (`true`) or not, overriding the setting.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub untracked: Option<bool>,
}

/// What a CLI call asks of the running app.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub(crate) enum Request {
    /// Blocks until the human answers; replies with an `Outcome`. With `pr`, the agent
    /// co-reviews that Pull Request instead of asking for review of the local work in `cwd`.
    Review {
        cwd: PathBuf,
        #[serde(flatten)]
        local: LocalOptions,
        #[serde(skip_serializing_if = "Option::is_none")]
        pr: Option<String>,
    },
    /// Opens or reconnects to a standalone Walkthrough Session (blocking), or with `review: true`
    /// attaches/updates a Walkthrough on a Review Session non-blockingly (`{"walkthrough":"W1"}`).
    Walkthrough {
        cwd: PathBuf,
        #[serde(skip_serializing_if = "Option::is_none")]
        session: Option<String>,
        #[serde(skip_serializing_if = "Option::is_none")]
        review: Option<bool>,
        #[serde(skip_serializing_if = "Option::is_none")]
        pr: Option<String>,
        #[serde(skip_serializing_if = "Option::is_none")]
        id: Option<String>,
        #[serde(skip_serializing_if = "Option::is_none")]
        thread: Option<String>,
        #[serde(skip_serializing_if = "Option::is_none")]
        walkthrough: Option<serde_json::Value>,
    },
    /// The co-Reviewer adds a Draft at `anchor` on the Pull Request `pr`, or without one on
    /// the local work in `cwd`. Replies `{"thread":"T1"}` once the Draft is in the Session.
    Draft {
        cwd: PathBuf,
        #[serde(skip_serializing_if = "Option::is_none")]
        pr: Option<String>,
        anchor: Anchor,
        body: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        suggestion: Option<String>,
    },
    /// After a `review` replied: the CLI printed the outcome. Replies `{}`.
    Ack,
    /// Records the Session base; replies `{}` at once.
    Start { cwd: PathBuf },
    /// The agent replies to a Thread in the Session of `session`, `pr`, or without either of
    /// the local work in `cwd`. Replies `{}` at once.
    Reply {
        cwd: PathBuf,
        #[serde(skip_serializing_if = "Option::is_none")]
        pr: Option<String>,
        #[serde(skip_serializing_if = "Option::is_none")]
        session: Option<String>,
        thread: ThreadId,
        body: String,
    },
    /// The agent resolves a Thread in the Session of `session`, `pr`, or `cwd`. Replies `{}` at once.
    Resolve {
        cwd: PathBuf,
        #[serde(skip_serializing_if = "Option::is_none")]
        pr: Option<String>,
        #[serde(skip_serializing_if = "Option::is_none")]
        session: Option<String>,
        thread: ThreadId,
    },
    /// Launching the app again while it runs: bring its window up, activated with the launch's
    /// XDG activation token if it has one. Replies `{}` at once.
    Show {
        #[serde(skip_serializing_if = "Option::is_none")]
        activation_token: Option<String>,
    },
    /// `akshually update` installed `version` (such as `0.1.0`) over the running app's install:
    /// its update notice offers Restart. Replies `{}` at once.
    UpdateInstalled { version: String },
}

/// The app's answer to a request: `ok` with what the request returns, or `err`.
#[derive(Debug, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Reply {
    Ok(serde_json::Value),
    Err(ErrorReply),
}

/// Why the app refused or failed a request.
#[derive(Clone, Debug, PartialEq, Eq, Deserialize, thiserror::Error)]
#[error("{message}")]
pub struct ErrorReply {
    /// Machine-readable reason the request was refused or failed.
    pub code: ErrorCode,
    /// Human-readable error message from the backend.
    pub message: String,
}

/// The kind of an [`ErrorReply`], for the CLI to act on: every code the backend sends.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ErrorCode {
    /// The client and the running app speak different protocol versions.
    Version,
    /// The request couldn't be parsed.
    BadRequest,
    /// The app refused or failed the request.
    Failed,
    /// Another `review` call already waits on this Session.
    Busy,
    /// No Session matches the request's branch or Pull Request.
    NoSession,
    /// The Session has ended; the agent's next `review` collects its outcome.
    Ended,
    /// The request is not for this caller: a test-control request to an app not started for
    /// tests, or a shell link from something that isn't the shell of this launch.
    Forbidden,
}

impl ErrorReply {
    pub(crate) fn new(code: ErrorCode, message: impl Into<String>) -> Self {
        ErrorReply { code, message: message.into() }
    }
}

/// A request or reply with the protocol version alongside.
#[derive(Debug, Serialize, Deserialize)]
pub(crate) struct Envelope<T> {
    pub(crate) v: u32,
    #[serde(flatten)]
    pub(crate) body: T,
}

impl<T> Envelope<T> {
    pub(crate) fn new(body: T) -> Self {
        Envelope { v: VERSION, body }
    }
}
