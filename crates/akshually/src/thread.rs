//! Threads, the Comments inside them, their Anchors, and the Rounds that carry them from the
//! human to the agent, as the backend sends them over the socket and `review` prints them.

use std::fmt;
use std::ops::RangeInclusive;

use serde::{Deserialize, Serialize};

/// Which side of a file's diff a line number counts on.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Side {
    /// The file at the Changeset's base.
    Old,
    /// The file as the agent left it.
    New,
}

/// Where a Thread is attached.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Anchor {
    /// Lines `start..=end` (1-based) of `path` on `side`.
    Lines {
        /// Path of the file in the Changeset.
        path: String,
        /// Which side of the Changeset (`Old` or `New`) the line numbers refer to.
        side: Side,
        /// First anchored line (1-based, inclusive).
        start: u32,
        /// Last anchored line (1-based, inclusive).
        end: u32,
    },
    /// The whole of `path`.
    File {
        /// Path of the file in the Changeset.
        path: String,
    },
    /// The Review as a whole.
    Review,
    /// A Walkthrough as a whole (e.g. `W1`).
    Walkthrough {
        /// Walkthrough identifier within the Session (`W1`, `W2`, …).
        walkthrough: String,
    },
    /// A specific Step of a Walkthrough.
    Step {
        /// Walkthrough identifier within the Session (`W1`, `W2`, …).
        walkthrough: String,
        /// Stable Step identifier (`step_id`).
        step: String,
    },
    /// Lines `start..=end` (1-based) of `path` inside a Step's code.
    StepLines {
        /// Walkthrough identifier within the Session (`W1`, `W2`, …).
        walkthrough: String,
        /// Stable Step identifier (`step_id`).
        step: String,
        /// Repository-relative file path.
        path: String,
        /// First anchored line (1-based, inclusive).
        start: u32,
        /// Last anchored line (1-based, inclusive).
        end: u32,
    },
}

impl Anchor {
    /// The lines `range` (1-based, inclusive) of `path` on `side`.
    pub fn lines(side: Side, path: impl Into<String>, range: RangeInclusive<u32>) -> Self {
        Anchor::Lines { path: path.into(), side, start: *range.start(), end: *range.end() }
    }

    /// The whole of `path`.
    pub fn file(path: impl Into<String>) -> Self {
        Anchor::File { path: path.into() }
    }
}

/// The one wording of where a Thread is: `lib.rs, new line 3`, `lib.rs, old lines 1-2`,
/// `lib.rs, whole file` or `whole Review`.
impl fmt::Display for Anchor {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Anchor::Lines { path, side, start, end } if start == end => write!(f, "{path}, {side} line {start}"),
            Anchor::Lines { path, side, start, end } => write!(f, "{path}, {side} lines {start}-{end}"),
            Anchor::File { path } => write!(f, "{path}, whole file"),
            Anchor::Review => f.write_str("whole Review"),
            Anchor::Walkthrough { walkthrough } => write!(f, "Walkthrough {walkthrough}"),
            Anchor::Step { walkthrough, step } => write!(f, "Walkthrough {walkthrough}, Step {step}"),
            Anchor::StepLines { walkthrough, step, path, start, end } if start == end => {
                write!(f, "Walkthrough {walkthrough}, Step {step}, {path} line {start}")
            }
            Anchor::StepLines { walkthrough, step, path, start, end } => {
                write!(f, "Walkthrough {walkthrough}, Step {step}, {path} lines {start}-{end}")
            }
        }
    }
}

impl fmt::Display for Side {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Side::Old => "old",
            Side::New => "new",
        })
    }
}

/// Names a Thread within its Session, stable across Rounds (`T1`, `T2`, …).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(transparent)]
pub struct ThreadId(String);

impl ThreadId {
    /// Wraps a raw Thread identifier such as `"T1"`.
    pub fn new(id: impl Into<String>) -> Self {
        ThreadId(id.into())
    }
}

impl fmt::Display for ThreadId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// A conversation anchored to one place in a Changeset.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Thread {
    /// Stable identifier of this Thread within its Session.
    pub id: ThreadId,
    /// Where in the Changeset this Thread is attached.
    pub anchor: Anchor,
    /// The anchored code when the Thread was opened. An Outdated Thread shows it.
    pub excerpt: String,
    /// Comments carried in this Thread.
    pub comments: Vec<Comment>,
    /// Who marked it Resolved, while it is; either party can, and the human can reopen it.
    #[serde(default)]
    pub resolved: Option<Party>,
    /// Its Anchor no longer exists in the current Changeset; `anchor` is where it last was.
    #[serde(default)]
    pub outdated: bool,
    /// The human reopened it since the last Round, so the next Round tells the agent, even
    /// without a new Comment.
    #[serde(default)]
    pub reopened: bool,
    /// The human asked for a Walkthrough at this Anchor via "Ask for walkthrough".
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub walkthrough_requested: bool,
    /// Walkthrough IDs linked to this Thread via `walkthrough --review --thread` (e.g. `["W1"]`).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub walkthroughs: Vec<String>,
    /// Which Pull Request of a Stack it is on, in a Round handed to the agent.
    #[serde(default, flatten, skip_serializing_if = "Option::is_none")]
    pub pull_request: Option<PullRequestMark>,
}

/// The Pull Request of a Stack a Thread belongs to, as a Round tells the agent.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct PullRequestMark {
    /// Its web page.
    pub pull_request: String,
    /// How the agent names it, as its Forge does: `acme/web #482`, `platform/infra !97`.
    pub pull_request_name: String,
}

/// Who wrote a Comment.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Party {
    /// The human Reviewer.
    Human,
    /// The agent participating in the Session.
    Agent,
    /// Someone on the Forge, by login: a Comment that was on the Pull Request already.
    Other(String),
}

/// A single message inside a Thread.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Comment {
    /// Who wrote this Comment.
    pub author: Party,
    /// Markdown.
    pub body: String,
    /// The Round that carried it to the other side; `None` for a Comment that was on the Forge
    /// already.
    pub round: Option<u32>,
    /// Code proposed to replace the Thread's anchored lines (always new-side lines), whole.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub suggestion: Option<String>,
}

/// A backtick fence for a markdown code block holding `code`: longer than any backtick run in
/// `code`, so the code can't close it, and at least three backticks.
pub fn fence_for(code: &str) -> String {
    let longest = code.split(|c| c != '`').map(str::len).max().unwrap_or(0);
    "`".repeat(longest.max(2) + 1)
}

/// What a party writes to open a Thread: a markdown body, optionally with a code suggestion.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NewComment {
    /// Markdown body of the Comment.
    pub body: String,
    /// Optional replacement code for the Thread's anchored new-side lines.
    pub suggestion: Option<String>,
}

impl NewComment {
    /// Reads what someone wrote, taking the first closed ```` ```suggestion ```` fence (as on
    /// GitHub) out of the markdown as the suggestion.
    pub fn from_markdown(text: &str) -> Self {
        /// A backtick fence line's ticks and info string.
        fn fence_of(line: &str) -> Option<(&str, &str)> {
            let line = line.trim();
            let ticks = line.len() - line.trim_start_matches('`').len();
            (ticks >= 3).then(|| (&line[..ticks], line[ticks..].trim()))
        }
        let plain = |body: &str| NewComment { body: body.to_owned(), suggestion: None };
        let lines: Vec<&str> = text.split_inclusive('\n').collect();
        for (open, line) in lines.iter().enumerate() {
            let Some((ticks, "suggestion")) = fence_of(line) else { continue };
            let close = lines[open + 1..]
                .iter()
                .position(|l| fence_of(l).is_some_and(|(t, info)| t.len() >= ticks.len() && info.is_empty()));
            let Some(close) = close.map(|c| open + 1 + c) else { break };
            let (before, after) = (lines[..open].concat(), lines[close + 1..].concat());
            let parts = [before.trim_end(), after.trim_start()];
            let body = parts.iter().filter(|p| !p.is_empty()).copied().collect::<Vec<_>>().join("\n\n");
            return NewComment { suggestion: Some(lines[open + 1..close].concat()), ..plain(&body) };
        }
        plain(text)
    }
}

/// One batch of feedback handed over in one go: the Threads it touches, each holding only the
/// Comments this Round carries.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Round {
    /// Counts up from 1 within the Session.
    pub number: u32,
    /// The standalone Walkthrough Session ID, when this Round belongs to one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub session: Option<String>,
    /// Threads touched in this Round, each holding only the Comments this Round carries.
    pub threads: Vec<Thread>,
}
