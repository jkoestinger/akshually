//! The CLI's end of the local channel between short-lived CLI calls and the one running app
//! (ADR 0002): a Unix socket in the runtime dir, which the backend serves.

mod client;
pub mod proto;

pub use client::{ClientError, Connection, connect, raise_running};
pub use proto::{ErrorCode, ErrorReply, LocalOptions};
