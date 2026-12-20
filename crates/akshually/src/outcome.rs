//! What the agent's blocking `review` call receives when the human acts, as the backend sends
//! it over the socket and `review` prints it.

use std::fmt;

use serde::{Deserialize, Serialize};

use crate::Round;

/// What the agent's blocking `review` call receives when the human acts.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "outcome", rename_all = "snake_case")]
pub enum Outcome {
    /// The human handed over a Round of feedback; the Session goes on.
    Round(Round),
    /// The Verdict: the human approved the agent's local work.
    Approved,
    /// The human closed the Session without a Verdict; the agent should stop.
    Abandoned {
        /// What became of each Pull Request of a Stack of more than one; empty otherwise.
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        pull_requests: Vec<MemberOutcome>,
    },
    /// The human Published their Review of a Pull Request with `verdict`; `url` is the review
    /// on the Forge. Of a Stack, they are the topmost Published Member's.
    Published {
        /// The Verdict given at Publish.
        verdict: Verdict,
        /// The URL of the Published Review on the Forge.
        url: String,
        /// What became of each Pull Request of a Stack of more than one, in Stack order; empty
        /// otherwise.
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        pull_requests: Vec<MemberOutcome>,
    },
    /// The human closed a co-review of local work or a standalone Walkthrough, which has no
    /// Verdict: a normal end.
    Closed {
        /// The standalone Walkthrough Session ID, when closing a standalone Walkthrough.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        session: Option<String>,
    },
}

/// What became of one Pull Request of a Stack when its Session ended.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemberOutcome {
    /// How the agent names it, as its Forge does: `acme/web #482`, `platform/infra !97`.
    pub name: String,
    /// Its web page.
    pub url: String,
    /// The Verdict of its Review, when the human Published it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub verdict: Option<Verdict>,
    /// Its Review on the Forge, when the human Published it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub review: Option<String>,
}

/// How the human ends a Review of a Pull Request, at Publish.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Verdict {
    /// The Pull Request can merge as far as the human is concerned.
    Approve,
    /// It needs changes before it can merge.
    RequestChanges,
    /// Comments only, neither approving nor asking for changes (the Forge's "Comment").
    Feedback,
}

impl fmt::Display for Verdict {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Verdict::Approve => "approve",
            Verdict::RequestChanges => "request changes",
            Verdict::Feedback => "feedback",
        })
    }
}
