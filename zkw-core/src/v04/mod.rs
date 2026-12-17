//! The build 8 protocol (draft): P-521 with ML-KEM-1024, keyed with SHA-512.
//!
//! Additive: no module beside this one changes, so today's chats keep working while this is
//! built. Not wired into `Inbox` or the FFI yet. Not audited.
pub mod invite;
pub mod primitives;
pub mod ratchet;
pub mod session;
pub(crate) mod store;
