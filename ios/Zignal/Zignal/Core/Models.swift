import Foundation

/// Everything one profile keeps on disk. Stored only inside its encrypted profile file.
struct ProfileData: Codable, Equatable {
    var version = 1
    /// zkw-core inbox state, already sealed by the core with the profile's state key.
    var inbox: Data
    var contacts: [Contact] = []
    var messages: [ChatMessage] = []
    /// Sealed state of the on-device demo contact, if one was started.
    var demoContact: Data?
    /// When this profile's wallet was created, or for a restored profile the date the user
    /// picked. The wallet starts scanning the chain from about this point.
    var walletCreated: Date?
    /// Whether the user has opened the recovery phrase screen for this profile.
    var recoveryPhraseShown: Bool?
    /// True when this profile came from a recovery phrase: its wallet scans from
    /// `walletCreated` instead of starting at the current chain height.
    var walletRestored: Bool?
    /// Server and Tor choices for this profile's wallet. Saved in every profile made since
    /// Tor is on by default; nil in an older file means `WalletSettings.savedBeforeTorDefault`.
    var walletSettings: WalletSettings?
    /// Wallet transactions whose memos have already been read, oldest first. Lets every sync
    /// pick up exactly the transactions it hasn't seen yet, in whatever order they're found.
    var processedTransactions: [Data]?
    /// Zatoshis in each note made by the last "Prepare for chatting". Used to estimate how many
    /// messages can go out back to back without splitting again.
    var preparedNoteValue: Int64?
    /// True from the moment a panic PIN wipes the other profile until its files are confirmed
    /// gone. Kept inside this profile's sealed data, so nobody can see it without this
    /// profile's PIN. Nil otherwise.
    var wipePending: Bool?
    /// While `wipePending` is set: how many unlocks in a row have found nothing of the wiped
    /// profile left. The wipe counts as finished after two, so a wallet that wrote its files
    /// late is still caught. Nil otherwise.
    var wipeCleanPasses: Int?
    /// Fingerprints (`InviteCode.fingerprint`) of the invites this profile has accepted, oldest
    /// first. An invite works only once: accepting it again would only break the chat it
    /// started, so it's refused. Nil when there are none.
    var acceptedInvites: [Data]?
    /// True when this profile's file wasn't on the phone at unlock (for example after restoring
    /// a phone backup, which never holds it): the profile started again empty, and its wallet
    /// waits until the user picks roughly when it was created. Without a date it would start at
    /// the chain tip and miss the funds it already has. Nil otherwise.
    var walletDateNeeded: Bool?
    /// A block height typed when this profile's wallet was restored. The wallet scans from the
    /// earlier of it and `walletCreated` (see `WalletStart`). Nil when none was typed.
    var walletStartHeight: Int?
    /// Names the user typed for invites that nobody has answered yet (see `InviteName`),
    /// oldest first. Each goes to the contact when that invite's first message arrives, and
    /// is dropped once the invite is too old to be answered. Nil when there are none.
    var inviteNames: [InviteName]?
    /// True once the chain's time has passed `OlderChats.end`: chats from before build 8 are
    /// read-only from then on. Nil before that.
    var olderChatsEnded: Bool?
    /// Don't show the notice about older iOS versions before this date ("Not now", `OlderIOS`).
    /// Nil when that was never tapped.
    var olderIOSAskAfter: Date?
}

/// Profiles being restored from their recovery phrases, waiting for PINs to be set: the real
/// one, the decoy, or both. A profile without a phrase starts new.
struct RestoredProfile: Hashable, Sendable {
    /// The real profile's secret (the unlock PIN opens it), or nil when it starts new.
    let realSecret: Data?
    /// The decoy profile's secret (the duress PIN opens it), or nil when it starts new.
    let decoySecret: Data?
    /// The date picked, or nil (see `WalletStart`). Used for every restored profile.
    let created: Date?
    /// The block height typed, or nil. Used for every restored profile.
    let height: Int?
}

/// The name the user typed for the person an invite is for. It stays on this phone, inside the
/// encrypted profile: it is never put into the invite, a memo or a log.
struct InviteName: Codable, Hashable {
    /// The invite's ID: its last 16 bytes (`InviteCode.inviteID`). The first message of the
    /// chat that invite starts carries the same ID (`ZkwMemo.inviteID`).
    let id: Data
    var name: String
    /// The chain's time when the invite was made, in seconds, so the name can be dropped once
    /// the invite can no longer be answered (`InviteNames.lifetime`).
    let made: UInt64
}

struct Contact: Codable, Identifiable, Hashable {
    /// The contact's public identity key, used to find the chat; never shown. 67 bytes for a
    /// chat made with build 8 or later (P-521), 32 for one made before (see
    /// `ProfileSession.isOldChat`). The same person has a different key in each.
    let id: Data
    /// A local nickname. Stays on this phone; never sent to anyone.
    var name: String
    /// Marked by the user after comparing the safety number in person. It belongs to this chat
    /// only: a newer chat with the same person has its own number and starts unmarked.
    var verified = false
    var isDemo = false
    let added: Date
    /// In a chat from before build 8: don't suggest a new invite before this date ("Not now").
    /// Nil when that was never tapped, and in files saved before this existed.
    var newChatAskAfter: Date?
}

struct ChatMessage: Codable, Identifiable, Hashable {
    enum Status: String, Codable {
        /// Saved; the transaction is being built and broadcast.
        case sending
        /// Accepted by the server, not yet in a block.
        case sent
        /// Mined: the message is on the chain and readable by the contact.
        case delivered
        /// Not broadcast, or expired unmined. Can be sent again (`ProfileSession.retry`).
        case failed
        case received
    }

    let id: UUID
    let peer: Data
    let outgoing: Bool
    let text: String
    let date: Date
    var status: Status
    /// Number of 512-byte memos this message used on the wire. 0 for a received message
    /// whose count wasn't kept (files saved before it was).
    var memoCount: Int
    /// The transaction that carries this message, once broadcast (outgoing only).
    var txid: Data?
    /// The encrypted memos, kept until the message is delivered so a failed send can go out
    /// again as it is, without advancing the ratchet again (outgoing only). On another day
    /// they are made again (`taggedAt`).
    var pendingMemos: [Data]?
    /// True for a failed message whose send was cut short by a lock or a crash, so nobody knows
    /// whether its transaction went out. Nil once a send has a known outcome.
    var interrupted: Bool?
    /// True for a received message that hasn't been on screen yet: it arrived while its
    /// chat wasn't open. Cleared when the chat is opened. Nil for every other message, and
    /// in files saved before this existed.
    var unread: Bool?
    /// The chain's time, in seconds, that `pendingMemos` were made at. A message's memos carry
    /// a tag made from that UTC day, and the contact's phone reads them only if they are mined
    /// within a day of it, so sending again on another day encrypts the text again
    /// (`SendAgain.needsNewMessage`). Nil for a chat's first message, for received messages and
    /// in files saved before this existed.
    var taggedAt: UInt64?
    /// Zatoshis of postage with this message (`Postage`): what goes out with a chat's first
    /// message, or what arrived with it. Kept so that sending it again sends the same amount.
    /// Nil for every other message, and in files saved before this existed.
    var postage: Int64?
    /// For a chat's first message going out: the chain's time, in seconds, at which its invite
    /// ends. After that the contact's phone can't read it, so it isn't sent again
    /// (`ProfileSession.retry`). Nil otherwise, and in files saved before this existed.
    var inviteExpires: UInt64?

    static func outgoing(_ text: String, to peer: Data, memos: Int) -> ChatMessage {
        ChatMessage(id: UUID(), peer: peer, outgoing: true, text: text, date: Date(),
                    status: .sent, memoCount: memos)
    }

    /// `memos`: how many memos the message came in, or 0 when that isn't known.
    static func incoming(_ text: String, from peer: Data, date: Date = Date(), memos: Int = 0) -> ChatMessage {
        ChatMessage(id: UUID(), peer: peer, outgoing: false, text: text, date: date,
                    status: .received, memoCount: memos)
    }
}
