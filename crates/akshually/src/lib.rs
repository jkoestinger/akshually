//! What the `akshually` binary and the Tauri shell share, and what tests reach without running
//! them (ADR 0005): where akshually keeps its files, the line-JSON protocol the backend serves on
//! its socket, the Updater, and the wire types of what the backend hands the agent.

#![warn(clippy::unwrap_used)] // Tests may unwrap; production code may not (CODING_STANDARDS.md).

pub mod backend_start;
pub mod ipc;
mod outcome;
mod paths;
pub mod payload;
mod settings;
mod thread;
pub mod update;
pub mod walkthrough;

pub use ipc::LocalOptions;
pub use outcome::{MemberOutcome, Outcome, Verdict};
pub use paths::Paths;
pub use settings::{Settings, SettingsError};
pub use thread::{Anchor, Comment, NewComment, Party, PullRequestMark, Round, Side, Thread, ThreadId, fence_for};
pub use walkthrough::{WalkthroughValidationError, validate_walkthrough_json};
