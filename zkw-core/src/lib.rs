//! zkw-core: Rust port of the zkw reference implementation.
//!
//! Two protocols live here. Build 8's (v0.4: P-521 with ML-KEM-1024, memo version 3) is in
//! `v04`; it must match the vectors in `tests/v04_*.json`, made by the Python model. The
//! protocol of builds 1 to 7 (v0.3: X25519 with ML-KEM-768, memo version 2) is in the other
//! modules and must match `tests/test_vectors.json`; chats made with it keep using it.
//! `both` holds one profile's chats of both kinds.
//! Not audited. Do not use with real funds or secrets yet.

pub mod both;
pub mod envelope;
pub mod error;
pub mod identity;
pub mod persist;
pub mod primitives;
pub mod ratchet;
pub mod session;
pub mod v04;
pub mod vault;

pub use error::{Error, Result};
pub use identity::{safety_number, Identity, Invite, PrekeyBundle, PrekeyStore};
pub use session::{Event, Inbox, Session};

/// What new chats speak. Chats made before build 8 stay on v0.3.
pub const PROTOCOL: &str = "zkw v0.4";
