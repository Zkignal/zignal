import Foundation
import Observation

/// One unlocked profile: the zkw-core inbox plus local chat history.
///
/// State is saved to the encrypted profile file after every change, and always before
/// anything leaves the device, so a crash can never cause ratchet keys to be reused.
/// On lock the session is closed and dropped; a closed session never saves or sends again.
@MainActor
@Observable
final class ProfileSession {
    /// Longest message accepted, in UTF-8 bytes. Fits the 15-memo limit with room to spare.
    static let maxTextBytes = 4000

    private(set) var contacts: [Contact]
    private(set) var messages: [ChatMessage]
    /// When this profile's wallet was created (or the date picked when restoring it).
    private(set) var walletCreated: Date?
    /// True while this profile waits for a wallet date after its file wasn't on the phone (see
    /// `ProfileData.walletDateNeeded` and `setWalletStart`). Its wallet doesn't start until then.
    private(set) var walletDateNeeded: Bool
    /// True while the server's newest block time is more than a day away from what its height
    /// says (`ChainClock.disagree`). The chat list says so; until they match again, no invite is
    /// made and clean-up that can't be undone waits.
    private(set) var clocksDisagree = false
    /// True once, while unlocked, the light server gave a block time more than a day away from
    /// what the block's height says (`HeightClock`). Messages are read at the height's time
    /// then; the chat list suggests another server.
    private(set) var serverTimesMismatch = false
    /// True for a profile that came back without its chats (from its recovery phrase, or after
    /// its file wasn't on the phone) and has no contact yet: the chat list says how to reach
    /// contacts again.
    var cameBackWithoutChats: Bool { walletRestored && contacts.isEmpty }
    private(set) var recoveryPhraseShown: Bool
    private(set) var walletSettings: WalletSettings
    /// Value of each note made by the last "Prepare for chatting", if any.
    private(set) var preparedNoteValue: Int64?
    /// This profile's Zcash wallet while unlocked. Nil until it starts, and in tests.
    private(set) var wallet: WalletEngine?
    /// False until the wallet has checked this session's interrupted sends once (see
    /// `reconcileInterruptedSends`). Until then they show "Checking…" instead of "Not sent".
    private(set) var checkedInterruptedSends = false
    /// True once that first check has taken longer than `slowCheck` (it waits for the wallet to
    /// catch up with the network: no server reached, or a long sync): "Checking…" then says so
    /// instead of looking stuck.
    private(set) var checkTakingLong = false
    static let slowCheck: Duration = .seconds(60)

    /// Whether splitting the balance would help right now (see `ChatReadiness`).
    var chatReadiness: ChatReadiness? {
        guard let wallet else { return nil }
        return ChatReadiness.assess(spendable: wallet.spendable, pending: wallet.pending,
                                    preparedNoteValue: preparedNoteValue,
                                    postage: messages.compactMap { $0.outgoing ? nil : $0.postage })
    }
    var errorText: String?
    /// A failed first message whose postage the wallet can't cover any more: the chat asks
    /// whether to send it without. Set by `retry`, cleared when the question is answered.
    var postageShort: UUID?

    /// Wallet transactions remembered as already read. Older ones drop off; zkw-core's replay
    /// protection still rejects anything that comes back.
    static let maxProcessedTransactions = 5000
    /// Accepted invites remembered, newest kept (`ProfileData.acceptedInvites`). 32 bytes each.
    static let maxAcceptedInvites = 500

    /// Simulated network delay for the demo contact. Tests set this to zero.
    @ObservationIgnored var demoReplyDelay: Duration = .milliseconds(1500)

    @ObservationIgnored private let keys: ProfileKeyset
    @ObservationIgnored private let store: ProfileStore
    @ObservationIgnored private var inbox: ZkwInbox
    @ObservationIgnored private var demo: ZkwInbox?
    @ObservationIgnored private var isClosed = false
    /// The chat on screen right now, if any: what arrives for it is seen at once.
    @ObservationIgnored private var openChat: Data?
    @ObservationIgnored private var walletRestored: Bool
    /// The block height typed when restoring (see `ProfileData.walletStartHeight`).
    private(set) var walletStartHeight: Int?
    @ObservationIgnored private var processedTransactions: [Data]
    /// Carried through every save. Set by `AppModel` before the profile opens, and cleared
    /// through `recordWipePass` (see `ProfileData.wipePending`).
    @ObservationIgnored private var wipePending: Bool?
    @ObservationIgnored private var wipeCleanPasses: Int?
    @ObservationIgnored private var acceptedInvites: [Data]
    /// Names waiting for their invites' first messages (`ProfileData.inviteNames`).
    @ObservationIgnored private var inviteNames: [InviteName]
    /// The chain's time at which each invite made since this unlock was made, by invite ID.
    /// Only these invites can be given a name; one that has been answered leaves the list.
    @ObservationIgnored private var invitesMade: [Data: UInt64] = [:]
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var refreshAgain = false
    /// Messages being sent again right now, so a second tap can't send them twice.
    @ObservationIgnored private var retrying: Set<UUID> = []
    /// Chats that can't be sent in any more, as the inbox records them (`chatStatus`). Open
    /// chats aren't listed. Read again after anything that can change them.
    private(set) var chatStatuses: [Data: ZkwChatStatus] = [:]
    /// Chats from before build 8 have had their last day (`ProfileData.olderChatsEnded`).
    private(set) var olderChatsEnded: Bool
    private(set) var olderIOSAskAfter: Date?
    /// The hour of the chain's time at which the inbox last erased what is past its time
    /// (`refreshFromWallet`), so that runs once an hour, not on every pass.
    @ObservationIgnored private var lastExpireHour: UInt64?
    /// The wallet seed, kept only while the wallet waits for `setWalletStart`.
    @ObservationIgnored private var deferredSeed: Data?

    private init(_ loaded: LoadedProfile) {
        keys = loaded.keys
        store = loaded.store
        inbox = loaded.inbox
        demo = loaded.demo
        contacts = loaded.data.contacts
        messages = loaded.data.messages
        walletCreated = loaded.data.walletCreated
        walletDateNeeded = loaded.data.walletDateNeeded ?? false
        recoveryPhraseShown = loaded.data.recoveryPhraseShown ?? false
        walletSettings = loaded.data.walletSettings ?? .savedBeforeTorDefault
        walletRestored = loaded.data.walletRestored ?? false
        walletStartHeight = loaded.data.walletStartHeight
        processedTransactions = loaded.data.processedTransactions ?? []
        preparedNoteValue = loaded.data.preparedNoteValue
        wipePending = loaded.data.wipePending
        wipeCleanPasses = loaded.data.wipeCleanPasses
        acceptedInvites = loaded.data.acceptedInvites ?? []
        inviteNames = loaded.data.inviteNames ?? []
        olderChatsEnded = loaded.data.olderChatsEnded ?? false
        olderIOSAskAfter = loaded.data.olderIOSAskAfter
        chatStatuses = Self.statuses(of: loaded.inbox, contacts: loaded.data.contacts)
    }

    /// Records one pass of finishing a silent wipe (see `ProfileData.wipeCleanPasses`). A
    /// clean pass counts towards finishing; anything left behind starts the count again.
    /// Ignored once the profile has locked: the next unlock runs the pass again.
    func recordWipePass(clean: Bool) {
        guard !isClosed, wipePending == true else { return }
        if clean {
            let passes = (wipeCleanPasses ?? 0) + 1
            if passes >= 2 {
                wipePending = nil
                wipeCleanPasses = nil
            } else {
                wipeCleanPasses = passes
            }
        } else {
            wipeCleanPasses = nil
        }
        persist()
    }

    // MARK: - Lifecycle

    /// Contents of a brand-new, empty profile. Used at setup for both profiles. `restored`
    /// marks a profile that came from a recovery phrase, so its wallet scans from
    /// `walletCreated` instead of starting at the current chain height.
    nonisolated static func emptyData(keys: ProfileKeyset, walletCreated: Date? = Date(),
                                      restored: Bool = false,
                                      startHeight: Int? = nil) throws -> ProfileData {
        // Its first prekeys are stamped 0, never with the phone's date: they are replaced as
        // soon as the chain's time is known and matches its block's height
        // (`refreshFromWallet`, `makeInvite`), before any invite is made from them.
        let inbox = try ZkwInbox(seed: keys.identitySeed, now: 0)
        // A new profile saves its wallet settings, Tor on (`WalletSettings.standard`): a file
        // without them is from before Tor was on by default and keeps Tor off.
        return ProfileData(inbox: try inbox.exportSealed(stateKey: keys.stateKey),
                           walletCreated: walletCreated, walletRestored: restored ? true : nil,
                           walletSettings: WalletSettings.standard, walletStartHeight: startHeight)
    }

    /// Opens a profile. Decrypting it, restoring its inbox and re-sealing every profile file
    /// all run off the main thread, so the screen never freezes while a profile opens.
    static func open(keys: ProfileKeyset, store: ProfileStore) async throws -> ProfileSession {
        let loaded = try await Task.detached(priority: .userInitiated) {
            try LoadedProfile.load(keys: keys, store: store)
        }.value
        return ProfileSession(loaded)
    }

    // MARK: - Reading

    var hasDemoContact: Bool { contacts.contains { $0.isDemo } }

    func contact(_ peer: Data) -> Contact? {
        contacts.first { $0.id == peer }
    }

    func messages(with peer: Data) -> [ChatMessage] {
        messages.filter { $0.peer == peer }
    }

    func lastMessage(with peer: Data) -> ChatMessage? {
        messages.last { $0.peer == peer }
    }

    /// Received messages in this chat that haven't been on screen yet.
    func unreadCount(with peer: Data) -> Int {
        messages.filter { $0.peer == peer && $0.unread == true }.count
    }

    /// The chat with `peer` is on screen: its messages count as seen, now and for as long
    /// as it stays open.
    func chatOpened(_ peer: Data) {
        openChat = peer
        guard !isClosed, unreadCount(with: peer) > 0 else { return }
        for i in messages.indices where messages[i].peer == peer && messages[i].unread == true {
            messages[i].unread = nil
        }
        persist()
    }

    /// The chat with `peer` left the screen: what arrives for it from now on is new again.
    func chatClosed(_ peer: Data) {
        if openChat == peer { openChat = nil }
    }

    /// Called on lock. Stops the wallet, and stops any task still running from saving older
    /// state over newer state.
    func close() {
        isClosed = true
        demo = nil
        deferredSeed = nil
        wallet?.stop()
        wallet = nil
    }

    /// Contacts with the most recent conversation first.
    var contactsByRecent: [Contact] {
        contacts.sorted {
            (lastMessage(with: $0.id)?.date ?? $0.added) > (lastMessage(with: $1.id)?.date ?? $1.added)
        }
    }

    func safetyNumber(for peer: Data) -> String? {
        try? inbox.safetyNumber(peer: peer)
    }

    // MARK: - Chats made before build 8, and chats that ended

    /// Whether this chat can still be sent in (see `ZkwChatStatus`).
    func chatStatus(_ peer: Data) -> ZkwChatStatus {
        chatStatuses[peer] ?? .open
    }

    /// A chat made before build 8 (protocol v0.3). It works until `OlderChats.lastDay`; new chats
    /// are build 8.
    /// The two kinds have different identity keys: 32 bytes here, 67 in build 8.
    func isOldChat(_ peer: Data) -> Bool {
        peer.count == 32
    }

    /// How long "Not now" puts off the suggestion below.
    static let newChatPause: TimeInterval = 7 * 86_400

    /// A chat from before build 8 that was neither linked to a newer one nor ended by the
    /// contact. Not the demo contact, whose messages never leave the phone.
    private func isOpenOlderChat(_ peer: Data) -> Bool {
        #if DEBUG
        // Debug builds only, to preview these chats on a phone without one: with the launch
        // argument `-ZignalDebugOldChats YES`, every chat counts. Not in Release builds.
        let preview = UserDefaults.standard.bool(forKey: "ZignalDebugOldChats")
        #else
        let preview = false
        #endif
        guard let contact = contact(peer), !contact.isDemo else { return false }
        return (isOldChat(peer) || preview) && chatStatus(peer) == .open
    }

    /// A chat from before build 8 whose last day has passed (`OlderChats`): read-only. What
    /// arrives in it is still shown, and it can still be linked to a new chat or deleted.
    func olderChatEnded(_ peer: Data) -> Bool {
        #if DEBUG
        // Debug builds only: with `-ZignalDebugOldChatsEnded YES` as well, that day has passed.
        let preview = UserDefaults.standard.bool(forKey: "ZignalDebugOldChatsEnded")
        #else
        let preview = false
        #endif
        return (olderChatsEnded || preview) && isOpenOlderChat(peer)
    }

    /// Whether a message can be written in this chat.
    func canWrite(in peer: Data) -> Bool {
        chatStatus(peer) == .open && !olderChatEnded(peer)
    }

    /// What the chat list says under an older chat's name. Nil for every other chat.
    func olderChatNote(_ peer: Data) -> String? {
        guard isOpenOlderChat(peer) else { return nil }
        return olderChatEnded(peer) ? OlderChats.rowAfter : OlderChats.rowBefore
    }

    /// Whether to suggest a new invite in this chat: it is open, was made before build 8, and
    /// "Not now" wasn't tapped in the last 7 days. After the last day the chat says so itself.
    func suggestsNewChat(_ peer: Data, now: Date = Date()) -> Bool {
        guard isOpenOlderChat(peer), !olderChatEnded(peer) else { return false }
        guard let after = contact(peer)?.newChatAskAfter else { return true }
        return now >= after
    }

    /// Whether to say that this iPhone needs iOS 26 (`OlderIOS`).
    func suggestsNewerIOS(now: Date = Date(), older: Bool = OlderIOS.isOlder) -> Bool {
        guard older else { return false }
        guard let after = olderIOSAskAfter else { return true }
        return now >= after
    }

    /// "Not now".
    func putOffNewerIOS(now: Date = Date()) {
        guard !isClosed else { return }
        olderIOSAskAfter = now.addingTimeInterval(OlderIOS.pause)
        persist()
    }

    /// "Not now".
    func putOffNewChat(_ peer: Data, now: Date = Date()) {
        guard !isClosed, let i = contacts.firstIndex(where: { $0.id == peer }) else { return }
        contacts[i].newChatAskAfter = now.addingTimeInterval(Self.newChatPause)
        persist()
    }

    /// Old chats that a build 8 chat can be linked to: open, and not the demo contact.
    var linkableOldChats: [Contact] {
        contacts.filter { !$0.isDemo && isOldChat($0.id) && chatStatus($0.id) == .open }
    }

    /// The old chat that the user linked to this build 8 chat, if any.
    func oldChat(linkedTo peer: Data) -> Contact? {
        contacts.first { contact in
            if case .replaced(let by) = chatStatus(contact.id) { return by == peer }
            return false
        }
    }

    /// Why nothing can be sent in this chat, or nil when it can.
    private func sendRefusal(_ peer: Data) -> ZignalError? {
        switch chatStatus(peer) {
        case .open: olderChatEnded(peer) ? .olderChatEnded : nil
        case .replaced: .chatReplaced
        case .endedByContact: .chatEnded
        }
    }

    private static func statuses(of inbox: ZkwInbox, contacts: [Contact]) -> [Data: ZkwChatStatus] {
        var found: [Data: ZkwChatStatus] = [:]
        for contact in contacts {
            if let status = try? inbox.chatStatus(peer: contact.id), status != .open { found[contact.id] = status }
        }
        return found
    }

    /// Reads the chats' statuses from the inbox again. Set only when they changed: setting an
    /// observed property, even to the same value, redraws its views.
    private func refreshStatuses() {
        let now = Self.statuses(of: inbox, contacts: contacts)
        if now != chatStatuses { chatStatuses = now }
    }

    /// The user says an old chat (`old`, from before build 8) and a build 8 chat (`new`) are
    /// with the same person. Nothing in the keys can show that, so it is their call. The old
    /// chat is read-only from then on: what arrives in it is still shown, nothing is sent in it.
    /// The build 8 chat takes the old chat's name. Its "verified" mark doesn't carry over: it has
    /// a safety number of its own. It can't be undone; deleting the old chat removes the link.
    func linkChat(old: Data, to new: Data) {
        guard !isClosed, isOldChat(old), !isOldChat(new),
              let name = contact(old)?.name, let i = contacts.firstIndex(where: { $0.id == new }) else { return }
        do {
            let before = try inboxBefore()
            try inbox.linkChats(oldPeer: old, newPeer: new)
            let previous = contacts[i]
            contacts[i].name = name
            do {
                try save()
            } catch {
                contacts[i] = previous
                rollBack(to: before)
                throw error
            }
            refreshStatuses()
        } catch {
            report(error)
        }
    }

    /// Deletes a chat: its keys, its messages and the contact, from this phone.
    ///
    /// - "Delete" (`inform` false) sends nothing: the contact isn't told, and what they send
    ///   later is dropped unread.
    /// - "Delete and inform contact" (`inform` true) first sends one message (one network fee)
    ///   that tells the contact's phone the chat has ended; it then shows the chat as ended and
    ///   lets them only delete it. The chat is gone from this phone whether or not that message
    ///   gets out; if it doesn't, the user is told (`closeNotSent`).
    ///
    /// Returns true once the chat is gone. Nothing changes when it returns false.
    func deleteChat(_ peer: Data, inform: Bool) async -> Bool {
        guard !isClosed, let contact = contact(peer) else { return false }
        if contact.isDemo || !inform {
            // The demo contact's own inbox goes with it, before the save, so it isn't kept.
            let keptDemo = demo
            if contact.isDemo { demo = nil }
            do {
                let before = try inboxBefore()
                _ = try inbox.removeContact(peer: peer)
                try forget(peer, rollingBackTo: before)
                return true
            } catch {
                demo = keptDemo
                report(error)
                return false
            }
        }
        guard chatStatus(peer) != .endedByContact else {
            errorText = ZignalError.chatEnded.errorDescription
            return false
        }
        guard let wallet, wallet.canTransact else {
            errorText = ZignalError.walletNotReady.errorDescription
            return false
        }
        // The notice's day comes from the chain, as a message's does (`send`).
        guard let now = await wallet.chainTime() else {
            errorText = ZignalError.walletCatchingUp.errorDescription
            return false
        }
        guard !isClosed, self.contact(peer) != nil else { return false }
        guard let theirs = try? inbox.contactAddress(peer: peer),
              case let address = String(decoding: theirs, as: UTF8.self), ContactAddress.isValid(address) else {
            errorText = ZignalError.invalidAddress.errorDescription
            return false
        }
        let memos: [Data]
        do {
            let before = try inboxBefore()
            memos = try inbox.closeChat(peer: peer, now: now).memos
            try forget(peer, rollingBackTo: before) // saved before anything leaves the phone
        } catch {
            report(error)
            return false
        }
        do {
            _ = try await wallet.send(memos: memos, to: address)
        } catch {
            errorText = ZignalError.closeNotSent.errorDescription
        }
        return true
    }

    /// Takes a chat the inbox has just erased off this phone (the contact and its messages) and
    /// saves. If saving fails, everything goes back as it was, the inbox too, and the error is
    /// thrown.
    private func forget(_ peer: Data, rollingBackTo before: Data) throws {
        let (keptContacts, keptMessages) = (contacts, messages)
        contacts.removeAll { $0.id == peer }
        messages.removeAll { $0.peer == peer }
        do {
            try save()
        } catch {
            contacts = keptContacts
            messages = keptMessages
            rollBack(to: before)
            throw error
        }
        if openChat == peer { openChat = nil }
        refreshStatuses()
    }

    /// True when `other` are this profile's keys. Used to check a PIN before showing the
    /// recovery phrase, without saying which profile a different PIN belongs to.
    func belongs(to other: ProfileKeyset) -> Bool {
        other.stateKey == keys.stateKey
    }

    // MARK: - Editing

    func markRecoveryPhraseShown() {
        guard !recoveryPhraseShown else { return }
        recoveryPhraseShown = true
        persist()
    }

    func rename(_ peer: Data, to name: String) {
        guard let trimmed = ContactName.clean(name),
              let i = contacts.firstIndex(where: { $0.id == peer }) else { return }
        contacts[i].name = trimmed
        persist()
    }

    func setVerified(_ peer: Data, _ verified: Bool) {
        guard let i = contacts.firstIndex(where: { $0.id == peer }) else { return }
        contacts[i].verified = verified
        persist()
    }

    // MARK: - Sending

    func send(_ text: String, to peer: Data) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isClosed, !trimmed.isEmpty, let contact = contact(peer) else { return }
        if let refusal = sendRefusal(peer) {
            errorText = refusal.errorDescription
            return
        }
        guard trimmed.utf8.count <= Self.maxTextBytes else {
            errorText = ZignalError.messageTooLong.errorDescription
            return
        }
        if contact.isDemo {
            do {
                let before = try inboxBefore()
                let out = try inbox.sendText(peer: peer, text: trimmed, now: unixNow())
                do {
                    try commitOutgoing(.outgoing(trimmed, to: peer, memos: out.memos.count))
                } catch {
                    rollBack(to: before)
                    throw error
                }
                await deliverToDemo(out.memos)
            } catch {
                report(error)
            }
            return
        }
        // Check the wallet first, rather than advance the ratchet for memos it can't send.
        guard let wallet, wallet.canTransact else {
            errorText = ZignalError.walletNotReady.errorDescription
            return
        }
        // The day in the message's tag comes from the chain, not the phone's date: the contact
        // reads it at its block time (see `ChainClock`).
        guard let now = await wallet.chainTime() else {
            errorText = ZignalError.walletCatchingUp.errorDescription
            return
        }
        guard !isClosed else { return }
        // The last day may have passed since the last sync, or in a chat open right now.
        if isOpenOlderChat(peer), OlderChats.haveEnded(at: now) {
            errorText = ZignalError.olderChatEnded.errorDescription
            return
        }
        // The address this contact gave with their first message is checked in full before
        // any keys move, as an invite's is (`ContactAddress`): a damaged one, or one without
        // an Orchard receiver, would fail at every send.
        guard let theirs = try? inbox.contactAddress(peer: peer),
              ContactAddress.isValid(String(decoding: theirs, as: UTF8.self)) else {
            errorText = ZignalError.invalidAddress.errorDescription
            return
        }
        do {
            let before = try inboxBefore()
            let out = try inbox.sendText(peer: peer, text: trimmed, now: now)
            var message = ChatMessage.outgoing(trimmed, to: peer, memos: out.memos.count)
            message.status = .sending
            message.pendingMemos = out.memos
            message.taggedAt = now
            do {
                try commitOutgoing(message) // saved before anything leaves the phone
            } catch {
                rollBack(to: before)
                throw error
            }
            await transmit(message.id, memos: out.memos, to: out.toAddress)
        } catch {
            report(error)
        }
    }

    /// Sends a failed message again. If the wallet still holds its transaction from an earlier
    /// try, that same transaction goes out again, so it is paid for once. Otherwise a new
    /// transaction carries the saved memos, and a copy that does reach the chain twice is
    /// dropped by the contact's replay protection, so it never shows twice. On another day than
    /// the one the memos were made on, the text is encrypted again as a new message first: the
    /// contact's phone wouldn't read the old memos any more (`SendAgain.needsNewMessage`).
    ///
    /// Postage saved with the message goes out again only if the wallet still covers it
    /// (`Postage.again`). `withoutPostage`: the user chose to leave it out.
    func retry(_ id: UUID, withoutPostage: Bool = false) async {
        guard !isClosed, !retrying.contains(id), let message = messages.first(where: { $0.id == id }),
              message.status == .failed, let memos = message.pendingMemos,
              let address = try? inbox.contactAddress(peer: message.peer) else { return }
        if let refusal = sendRefusal(message.peer) {
            errorText = refusal.errorDescription
            return
        }
        // As in `send`: said up front, before anything is waited for. `transmit` checks it again.
        guard ContactAddress.isValid(String(decoding: address, as: UTF8.self)) else {
            errorText = ZignalError.invalidAddress.errorDescription
            return
        }
        guard let wallet, wallet.canTransact else {
            errorText = ZignalError.walletNotReady.errorDescription
            return
        }
        // The check below waits for the wallet, and the message still shows "Not sent" until
        // it's done: a second tap in that time must not send it a second time.
        retrying.insert(id)
        defer { retrying.remove(id) }
        // A send cut short by a lock may have reached the wallet or the chain after all.
        // Don't pay twice.
        if await reconcileInterruptedSends() {
            persist()
            guard messages.first(where: { $0.id == id })?.status == .failed else { return }
        }
        guard !isClosed else { return }
        // The wallet may still hold this message's transaction from an earlier try (refused,
        // lost on the network, or cut short by a lock). The SDK resends that one on its own, so a
        // new transaction could be paid for twice: send the same one again instead.
        let known = Set(messages.compactMap { $0.status == .failed ? nil : $0.txid })
        let sent = try? await wallet.sentMemos(except: known)
        guard !isClosed, messages.first(where: { $0.id == id })?.status == .failed else { return }
        // Never pay twice: while a copy may still be mined in a block the wallet hasn't read
        // (after a long pause, say), or the wallet couldn't be read, nothing goes out.
        let step = memos.first.map { SendAgain.step(firstMemo: $0, sent: sent, caughtUp: wallet.isCaughtUp) }
            ?? .sendNew
        if step == .wait {
            errorText = SendAgain.waitText
            return
        }
        if case .resend(let txid) = step {
            updateMessage(id) { $0.status = .sending }
            do {
                try await wallet.resend(txid: txid)
                updateMessage(id) {
                    $0.status = .sent
                    $0.txid = txid
                    $0.interrupted = nil
                }
            } catch {
                updateMessage(id) {
                    $0.status = .failed
                    $0.interrupted = nil
                }
                report(error)
            }
            if !isClosed { persist() }
            return
        }
        // No copy of this message can be mined any more. On another day than the one its memos
        // were made on, they are made again first (`SendAgain.needsNewMessage`). The day comes
        // from the chain, as in `send`.
        guard let now = await wallet.chainTime() else {
            errorText = ZignalError.walletCatchingUp.errorDescription
            return
        }
        guard !isClosed, let current = messages.first(where: { $0.id == id }), current.status == .failed,
              let saved = current.pendingMemos, let first = saved.first else { return }
        if isOpenOlderChat(current.peer), OlderChats.haveEnded(at: now) {
            errorText = ZignalError.olderChatEnded.errorDescription
            return
        }
        // A chat's first message can't be read once its invite has ended (the same hour's margin
        // as in `acceptInvite`): sending it again would pay its fee, and its postage, for nothing.
        if let expires = current.inviteExpires, now &+ 3_600 > expires {
            errorText = ZignalError.inviteExpired.errorDescription
            return
        }
        if let total = current.postage {
            switch Postage.again(total: total, spendable: wallet.spendable, memos: saved.count) {
            case .notEnough:
                errorText = ZignalError.notEnoughFunds.errorDescription
                return
            case .onlyWithout where !withoutPostage:
                postageShort = id
                return
            case .same, .onlyWithout:
                break
            }
            if withoutPostage {
                updateMessage(id) { $0.postage = nil }
                do {
                    try save() // saved before anything leaves the phone, as in `send`
                } catch {
                    updateMessage(id) { $0.postage = total }
                    report(error)
                    return
                }
            }
        }
        var outgoing = saved
        if SendAgain.needsNewMessage(firstMemo: first, taggedAt: current.taggedAt, now: now) {
            do {
                let before = try inboxBefore()
                let out = try inbox.sendText(peer: current.peer, text: current.text, now: now)
                updateMessage(id) {
                    $0.status = .sending
                    $0.pendingMemos = out.memos
                    $0.memoCount = out.memos.count
                    $0.taggedAt = now
                    $0.txid = nil
                    $0.interrupted = nil
                }
                do {
                    try save() // saved before anything leaves the phone, as in `send`
                } catch {
                    updateMessage(id) { $0 = current }
                    rollBack(to: before)
                    throw error
                }
                outgoing = out.memos
            } catch {
                report(error)
                return
            }
        } else {
            updateMessage(id) { $0.status = .sending }
        }
        await transmit(id, memos: outgoing, to: address)
    }

    /// Broadcasts a saved message and records the outcome.
    private func transmit(_ id: UUID, memos: [Data], to address: Data) async {
        do {
            guard let wallet else { throw ZignalError.walletNotReady }
            let text = String(decoding: address, as: UTF8.self)
            // The address came from a contact (their invite, or their first message) and goes
            // into a payment request, so it must be a plain shielded address and nothing else
            // (no extra request parameters), with the right checksum and an Orchard receiver.
            guard ContactAddress.isValid(text) else { throw ZignalError.invalidAddress }
            // The postage saved with this very message, if any: the first try and every later
            // one send the same amount (`Postage`).
            let total = messages.first(where: { $0.id == id })?.postage
            let postage = try total.map { try Postage.amounts(total: $0, memos: memos.count) }
            let txid = try await wallet.send(memos: memos, to: text, postage: postage)
            updateMessage(id) {
                $0.status = .sent
                $0.txid = txid
                $0.interrupted = nil
            }
        } catch {
            // The server or the wallet said no, so this send didn't go out.
            updateMessage(id) {
                $0.status = .failed
                $0.interrupted = nil
            }
            report(error)
        }
        if !isClosed { persist() }
    }

    // MARK: - Wallet

    /// Starts this profile's wallet. Called after unlock with the profile's wallet seed.
    func startWallet(seed: Data) async {
        guard !isClosed, wallet == nil else { return }
        // Started without a date, a profile whose file wasn't on the phone would begin at the
        // chain tip and miss its funds: it waits for `setWalletStart`.
        guard !walletDateNeeded else {
            deferredSeed = seed
            return
        }
        let engine = WalletEngine(seed: seed,
                                  alias: keys.walletAlias,
                                  settings: walletSettings,
                                  restoreFrom: walletRestored
                                      ? RestorePoint(date: walletCreated, height: walletStartHeight) : nil)
        engine.onChange = { [weak self] in await self?.refreshFromWallet() }
        wallet = engine
        Task { [weak self] in
            try? await Task.sleep(for: ProfileSession.slowCheck)
            guard let self, !self.isClosed, !self.checkedInterruptedSends else { return }
            self.checkTakingLong = true
        }
        await engine.start()
    }

    /// The date and block height entered for a profile whose file wasn't on the phone (see
    /// `walletDateNeeded`); either can be nil. Its wallet then starts and scans from there, as a
    /// restored wallet does (see `WalletStart`).
    func setWalletStart(date: Date?, height: Int?) async {
        guard !isClosed, walletDateNeeded else { return }
        walletCreated = date
        walletStartHeight = height
        walletRestored = true
        walletDateNeeded = false
        persist()
        guard let seed = deferredSeed else { return }
        deferredSeed = nil
        await startWallet(seed: seed)
    }

    func updateWalletSettings(_ settings: WalletSettings) async {
        guard !isClosed, settings != walletSettings, !settings.servers.isEmpty else { return }
        walletSettings = settings
        persist()
        await wallet?.apply(settings)
    }

    /// Splits the balance into several notes so messages can go out back to back.
    func prepareForChatting() async -> Bool {
        guard !isClosed, let wallet, wallet.canTransact else {
            errorText = ZignalError.walletNotReady.errorDescription
            return false
        }
        do {
            let result = try await wallet.prepareForChatting()
            preparedNoteValue = result.noteValue
            persist()
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// Reads new messages and delivery updates from the wallet. Overlapping calls collapse into
    /// one more pass, so it is safe to call whenever the wallet reports a change.
    func refreshFromWallet() async {
        guard !isClosed, let wallet else { return }
        if refreshing {
            refreshAgain = true
            return
        }
        refreshing = true
        defer { refreshing = false }
        repeat {
            refreshAgain = false
            do {
                let snapshot = try await wallet.snapshot(skipping: Set(processedTransactions))
                guard !isClosed else { return }
                if snapshot.timesMismatch, !serverTimesMismatch { serverTimesMismatch = true }
                var changed = false
                let incoming = snapshot.incoming
                // The chain's time, checked against its block's height; nil while it isn't known.
                let reading = await wallet.chainReading()
                guard !isClosed else { return }
                // Steps that can't be undone wait until the chain's time is known and matches its
                // block's height (see `ChainClock.agreed`). Until then `now` is 0, which keeps
                // unread transactions waiting. The phone's date plays no part.
                let disagree = ChainClock.disagree(reading)
                if clocksDisagree != disagree { clocksDisagree = disagree }
                let agreedNow = ChainClock.agreed(reading)
                let now = agreedNow ?? 0
                // Weekly prekey rotation runs on the chain's time, so a wrong date on the phone
                // can't stamp prekeys in the past or the future. It also drops prekeys past their
                // lifetime, and with them every invite made from them, so it waits for the two
                // clocks to agree: a server reporting block times weeks ahead can't end invites.
                if let agreedNow, try inbox.rotatePrekeysIfDue(now: agreedNow) { changed = true }
                // A name typed for an invite that is too old to be answered goes too.
                if let agreedNow, InviteNames.dropExpired(&inviteNames, now: agreedNow) { changed = true }
                // Build 8 invites past their 7 days, a second chat with a contact left unused for
                // 7 days, and keys kept for messages that never came are erased, once an hour.
                // Like rotation, only on a chain time that matches its block's height.
                if let agreedNow, lastExpireHour != agreedNow / 3_600 {
                    try inbox.expire(now: agreedNow)
                    lastExpireHour = agreedNow / 3_600
                    changed = true
                }
                // The last day of the chats from before build 8 has passed. Kept, so the chats
                // say so at the next unlock too, before the wallet has synced.
                if let agreedNow, !olderChatsEnded, OlderChats.haveEnded(at: agreedNow) {
                    olderChatsEnded = true
                    changed = true
                }
                // A chat's first message before anything else, so a second message sent right
                // after it is readable in the same pass, whatever order the wallet lists them in.
                let order = IncomingReading.order(incoming.map { $0.outputs.map { $0.memo } })
                for index in order {
                    let item = incoming[index]
                    guard !processedTransactions.contains(item.txid) else { continue }
                    let memos = item.outputs.map { $0.memo }
                    // Read at the time it was sent, not now: the core matches each message to
                    // its chat by a tag that changes daily, so a message read days later
                    // would otherwise be dropped.
                    var read = false
                    for memo in memos {
                        if let event = try inbox.receive(memo: memo, now: item.time) {
                            handle(event, at: Date(timeIntervalSince1970: TimeInterval(item.time)),
                                   invite: ZkwMemo.inviteID(opening: memo, among: memos),
                                   memos: ZkwMemo.parts(memo) ?? 0,
                                   postage: Postage.received(opening: memo, among: item.outputs))
                            read = true
                        }
                    }
                    // A transaction with zkw memos that can't be read yet may be a message whose
                    // chat hasn't been opened yet. It is read again on later passes instead of
                    // being set aside (see `IncomingReading`).
                    guard IncomingReading.isDone(read: read, complete: snapshot.complete, memos: memos,
                                                 sentAt: item.time, now: now) else { continue }
                    processedTransactions.append(item.txid)
                    changed = true
                }
                if processedTransactions.count > Self.maxProcessedTransactions {
                    processedTransactions.removeFirst(processedTransactions.count - Self.maxProcessedTransactions)
                }
                if updateDelivery(mined: snapshot.mined, expired: snapshot.expired) { changed = true }
                if await reconcileInterruptedSends() { changed = true }
                guard !isClosed else { return }
                if changed { try save() }
                refreshStatuses()
            } catch {
                report(error)
                return
            }
        } while refreshAgain && !isClosed
    }

    /// A send cut short by a lock or a crash shows as failed (see `LoadedProfile.load`), but its
    /// transaction may have been made and broadcast anyway. Looks for each failed message's
    /// first memo among our own transactions: mined ones mark it delivered, ones still waiting to
    /// be mined mark it sent. Returns true if any changed.
    private func reconcileInterruptedSends() async -> Bool {
        guard let wallet else { return false }
        guard messages.contains(where: { $0.outgoing && $0.status == .failed && $0.pendingMemos != nil }) else {
            markInterruptedSendsChecked()
            return false
        }
        let known = Set(messages.compactMap { $0.status == .failed ? nil : $0.txid })
        guard let sent = try? await wallet.sentMemos(except: known), !isClosed else { return false }
        let changed = InterruptedSends.reconcile(&messages, sent: sent)
        markInterruptedSendsChecked()
        return changed
    }

    /// Set once: setting an observed property, even to the same value, redraws its views.
    private func markInterruptedSendsChecked() {
        if !checkedInterruptedSends { checkedInterruptedSends = true }
    }

    /// Marks sent messages delivered once mined, or failed if they expired unmined.
    private func updateDelivery(mined: Set<Data>, expired: Set<Data>) -> Bool {
        var changed = false
        for i in messages.indices where messages[i].outgoing && messages[i].status == .sent {
            guard let txid = messages[i].txid else { continue }
            if mined.contains(txid) {
                messages[i].status = .delivered
                messages[i].pendingMemos = nil
                changed = true
            } else if expired.contains(txid) {
                messages[i].status = .failed
                changed = true
            }
        }
        return changed
    }

    // MARK: - Invites

    /// An invite for someone to start a chat with us, as text for a QR code or a message. It
    /// carries a fresh address that only this contact will use.
    func makeInvite() async throws -> String {
        guard !isClosed, let wallet, wallet.canTransact else { throw ZignalError.walletNotReady }
        // The invite carries this profile's current prekeys, which must be stamped with the
        // chain's time: the contact's first message is checked against its block time.
        guard let reading = await wallet.chainReading() else { throw ZignalError.walletCatchingUp }
        guard !isClosed else { throw CancellationError() }
        // Making an invite rotates the prekeys when they are due, which drops old ones, and an
        // invite made without that could carry prekeys too old to be answered. So no invite is
        // made while the chain's time doesn't match its block's height (see `ChainClock.agreed`).
        guard let agreed = ChainClock.agreed(reading) else {
            if !clocksDisagree { clocksDisagree = true }
            throw ZignalError.clocksDisagree
        }
        _ = try inbox.rotatePrekeysIfDue(now: agreed)
        let address = try await wallet.newAddress()
        guard !isClosed else { throw CancellationError() }
        // Good for 7 days of the chain's time (zkw-core v0.4).
        let invite = try inbox.createInvite(myAddress: Data(address.utf8), now: agreed)
        try save() // the inbox must remember this invite to answer it later
        // So the invite can be given a name while it is on screen (`nameInvite`).
        if let id = InviteCode.inviteID(invite) { invitesMade[id] = agreed }
        return InviteCode.encode(invite)
    }

    /// Remembers who an invite made since this unlock is for, so the chat it starts opens under
    /// that name instead of "New contact" (see `handle`). An empty name forgets it. The name
    /// stays in this profile's encrypted file: it never goes into the invite, a memo or a log.
    func nameInvite(_ code: String, _ name: String) {
        guard !isClosed, let invite = InviteCode.decode(code), let id = InviteCode.inviteID(invite),
              let made = invitesMade[id] else { return }
        let before = inviteNames
        InviteNames.set(&inviteNames, id: id, name: name, made: made)
        if inviteNames != before { persist() }
    }

    /// What accepting an invite would do. Checked when the invite is scanned or pasted, and again
    /// before the first message is made.
    enum InviteCheck: Equatable {
        case new
        case ownInvite
        /// Made by a version before build 8: it can't start a chat any more.
        case olderVersion
        /// This profile accepted the same invite before. The inviter's phone always refuses an
        /// invite used twice, and accepting it again would replace the chat it started with one
        /// the contact never gets: neither side could read the other any more.
        case alreadyUsed
        /// A new invite from someone already in the contacts: it starts the chat over.
        case existingContact(name: String)
    }

    func checkInvite(_ invite: Data) throws -> InviteCheck {
        guard let inviter = InviteCode.inviterID(invite) else { throw ZignalError.invalidInvite }
        let mine = try inbox.myId(), mineBefore = try inbox.myOldId()
        if inviter == mine || inviter == mineBefore { return .ownInvite }
        if InviteCode.isOlderVersion(invite) { return .olderVersion }
        if acceptedInvites.contains(InviteCode.fingerprint(invite)) { return .alreadyUsed }
        // A contact who ended the chat is starting a new one: nothing is left to start over.
        if let existing = contact(inviter), !existing.isDemo, chatStatus(inviter) != .endedByContact {
            return .existingContact(name: existing.name)
        }
        return .new
    }

    /// Whether postage can go with the first message this invite starts: only to someone who
    /// isn't a contact yet, so once per contact. A contact who ended the chat is still one.
    func canAddPostage(_ invite: Data) -> Bool {
        guard let inviter = InviteCode.inviterID(invite), contact(inviter) == nil else { return false }
        return (try? checkInvite(invite)) == .new
    }

    /// Starts a chat from a contact's invite and sends the first message. Returns the contact.
    /// An invite from an existing contact starts that chat over only with `replacing` (the
    /// screen asks first); an invite this profile accepted before is always refused.
    /// `name`: what to call a new contact, instead of "New contact". It stays on this phone.
    /// `postage`: how many messages of postage the user chose and confirmed (`Postage.sizes`);
    /// nil for none. Refused for anyone who is already a contact.
    func acceptInvite(_ code: String, firstText: String, name: String = "",
                      replacing: Bool = false, postage: Int? = nil) async -> Data? {
        let text = firstText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isClosed, !text.isEmpty else { return nil }
        guard let wallet, wallet.canTransact else {
            errorText = ZignalError.walletNotReady.errorDescription
            return nil
        }
        do {
            guard !InviteCode.asksForZec(code) else { throw ZignalError.codeAsksForZec }
            guard let invite = InviteCode.decode(code), let inviter = InviteCode.inviterID(invite) else {
                throw ZignalError.invalidInvite
            }
            // Checked before any keys are made: the first message goes to this address.
            guard let theirs = InviteCode.address(invite), ContactAddress.isValid(theirs) else {
                throw ZignalError.invalidAddress
            }
            try requireUsable(invite, replacing: replacing)
            guard text.utf8.count <= Self.maxTextBytes else { throw ZignalError.messageTooLong }
            let address = try await wallet.newAddress()
            // An invite works for 7 days of the chain's time, and is no longer used in its last
            // hour (zkw-core v0.4): the first message must reach the inviter in time.
            guard let now = await wallet.chainTime() else { throw ZignalError.walletCatchingUp }
            guard !isClosed else { return nil }
            try requireUsable(invite, replacing: replacing) // again: the waits above let other work run
            guard let expiry = (try? inviteInfo(invite: invite))?.expiry, now &+ 3_600 <= expiry else {
                throw ZignalError.inviteExpired
            }
            // Also after the waits: nothing below waits until the message is saved.
            if let postage {
                guard !replacing, canAddPostage(invite), Postage.sizes.contains(postage) else {
                    throw ZignalError.postageRefused
                }
            }
            let before = try inboxBefore()
            let out = try inbox.startFromInvite(invite: invite, myAddress: Data(address.utf8), firstText: text,
                                                now: now)
            // Checked with the message's real number of memos and the balance as it is now, not as
            // it was when the amount was picked. Nothing is saved or sent yet.
            if let postage, !Postage.isCovered(messages: postage, keeping: 10, spendable: wallet.spendable,
                                               memos: out.memos.count) {
                rollBack(to: before)
                throw ZignalError.postageNotCovered
            }
            let isNew = contact(inviter) == nil
            let previousContacts = contacts
            if isNew {
                contacts.append(Contact(id: inviter, name: ContactName.clean(name) ?? "New contact",
                                        added: Date()))
            } else if let i = contacts.firstIndex(where: { $0.id == inviter }) {
                // A new chat has a new safety number: compare it again before marking it.
                contacts[i].verified = false
            }
            // Saved with the first message, before anything leaves the phone.
            let fingerprint = InviteCode.fingerprint(invite)
            let rememberedBefore = acceptedInvites
            acceptedInvites.append(fingerprint)
            if acceptedInvites.count > Self.maxAcceptedInvites {
                acceptedInvites.removeFirst(acceptedInvites.count - Self.maxAcceptedInvites)
            }
            var message = ChatMessage.outgoing(text, to: inviter, memos: out.memos.count)
            message.status = .sending
            message.pendingMemos = out.memos
            message.postage = postage.map { Postage.total(messages: $0) }
            message.inviteExpires = expiry
            do {
                try commitOutgoing(message)
            } catch {
                contacts = previousContacts
                acceptedInvites = rememberedBefore
                rollBack(to: before)
                throw error
            }
            refreshStatuses() // a chat the contact had ended is open again
            await transmit(message.id, memos: out.memos, to: out.toAddress)
            return inviter
        } catch {
            report(error)
            return nil
        }
    }

    private func requireUsable(_ invite: Data, replacing: Bool) throws {
        switch try checkInvite(invite) {
        case .new: return
        case .ownInvite: throw ZignalError.ownInvite
        case .olderVersion: throw ZignalError.olderInvite
        case .alreadyUsed: throw ZignalError.inviteAlreadyUsed
        case .existingContact: guard replacing else { throw ZignalError.existingContact }
        }
    }

    // MARK: - Demo contact

    /// Starts a chat with a contact that lives on this phone. Every message still goes through
    /// the full protocol: post-quantum handshake, Double Ratchet, 512-byte memos and back.
    /// Nothing touches the network.
    func startDemoChat() async {
        guard !isClosed, !hasDemoContact else { return }
        do {
            let now = unixNow()
            let bot = try ZkwInbox(seed: keys.subkeyBytes(KeyLabel.demoIdentity), now: now)
            let invite = try bot.createInvite(myAddress: Data("demo:contact".utf8), now: now)
            let first = "Hi! Testing Zignal."
            let botId = try bot.myId()
            // As in `send`: if the save fails, the inbox goes back too (`rollBack(to:)`).
            let before = try inboxBefore()
            let out = try inbox.startFromInvite(invite: invite, myAddress: Data("demo:me".utf8),
                                                firstText: first, now: now)
            contacts.append(Contact(id: botId, name: "Demo contact", isDemo: true, added: Date()))
            demo = bot
            do {
                try commitOutgoing(.outgoing(first, to: botId, memos: out.memos.count))
            } catch {
                contacts.removeAll { $0.id == botId }
                demo = nil
                rollBack(to: before)
                throw error
            }
            await deliverToDemo(out.memos)
        } catch {
            report(error)
        }
    }

    /// The demo contact decrypts our memos and replies with what it read.
    private func deliverToDemo(_ memos: [Data]) async {
        if demoReplyDelay > .zero { try? await Task.sleep(for: demoReplyDelay) }
        guard !isClosed, let bot = demo else { return }
        do {
            let now = unixNow()
            var decrypted: (peer: Data, text: String)?
            for memo in memos {
                switch try bot.receive(memo: memo, now: now) {
                case .newSession(let peer, let text)?, .message(let peer, let text)?:
                    decrypted = (peer, text)
                default:
                    break
                }
            }
            guard let decrypted else { return }
            let count = memos.count == 1 ? "1 memo" : "\(memos.count) memos"
            let reply = "Decrypted your message (\(count)): \u{201C}\(decrypted.text)\u{201D}"
            let out = try bot.sendText(peer: decrypted.peer, text: reply, now: now)
            for memo in out.memos {
                if let event = try inbox.receive(memo: memo, now: now) {
                    handle(event, memos: ZkwMemo.parts(memo) ?? 0)
                }
            }
            try save()
        } catch {
            report(error)
        }
    }

    // MARK: - Receiving

    /// `date`: when the message was sent, as far as we know (its block time). `invite`: the ID
    /// of the invite the message answers, when it is a chat's first (`ZkwMemo.inviteID`).
    /// `memos`: how many memos the message came in (`ZkwMemo.parts`), 0 when not known.
    /// `postage`: zatoshis that came with a chat's first message (`Postage.received`).
    private func handle(_ event: ZkwEvent, at date: Date = Date(), invite: Data? = nil, memos: Int = 0,
                        postage: Int64? = nil) {
        switch event {
        case .newSession(let peer, let text), .message(let peer, let text):
            // A chat opened from one of this profile's invites takes the name typed for that
            // invite (`nameInvite`), once. A contact who is already here keeps their name.
            var given: String?
            if case .newSession = event, let invite {
                given = InviteNames.take(&inviteNames, id: invite)
                invitesMade[invite] = nil
            }
            if contact(peer) == nil {
                contacts.append(Contact(id: peer, name: given ?? "New contact", added: Date()))
            } else if case .newSession = event, let i = contacts.firstIndex(where: { $0.id == peer }) {
                // A new chat with a contact (from a new invite of ours) has a new safety number.
                contacts[i].verified = false
            }
            var message = ChatMessage.incoming(text, from: peer, date: date, memos: memos)
            if case .newSession = event { message.postage = postage }
            // New until its chat has been on screen (see `chatOpened`).
            if openChat != peer { message.unread = true }
            messages.append(message)
            if case .newSession = event { refreshStatuses() } // a chat that had ended is open again
        case .closed:
            // The contact deleted the chat and said so: it shows as ended (`chatStatus`).
            refreshStatuses()
        case .receipt, .reaction, .request, .bundle:
            break // Not used: receipts would cost fees, and contacts start from invites.
        }
    }

    // MARK: - Saving

    /// Records an outgoing message and saves. If saving fails the message is removed again
    /// and the error is thrown, so the caller never sends memos for unsaved state.
    private func updateMessage(_ id: UUID, _ change: (inout ChatMessage) -> Void) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        change(&messages[i])
    }

    private func commitOutgoing(_ message: ChatMessage) throws {
        messages.append(message)
        do {
            try save()
        } catch {
            messages.removeAll { $0.id == message.id }
            throw error
        }
    }

    private func save() throws {
        guard !isClosed else { throw CancellationError() }
        var data = ProfileData(inbox: Data(), contacts: contacts, messages: messages,
                               walletCreated: walletCreated,
                               recoveryPhraseShown: recoveryPhraseShown,
                               walletRestored: walletRestored ? true : nil,
                               walletSettings: walletSettings,
                               processedTransactions: processedTransactions,
                               preparedNoteValue: preparedNoteValue,
                               wipePending: wipePending, wipeCleanPasses: wipeCleanPasses,
                               acceptedInvites: acceptedInvites.isEmpty ? nil : acceptedInvites,
                               walletDateNeeded: walletDateNeeded ? true : nil,
                               walletStartHeight: walletStartHeight,
                               inviteNames: inviteNames.isEmpty ? nil : inviteNames,
                               olderChatsEnded: olderChatsEnded ? true : nil,
                               olderIOSAskAfter: olderIOSAskAfter)
        try data.seal(inbox: inbox, demo: demo, keys: keys)
        try store.save(data, keys)
    }

    private func persist() {
        do { try save() } catch { report(error) }
    }

    /// The inbox sealed as it is now, taken just before a change that only counts once it's
    /// saved: a message, or a chat started from an invite. See `rollBack(to:)`.
    private func inboxBefore() throws -> Data {
        try inbox.exportSealed(stateKey: keys.stateKey)
    }

    /// Puts the inbox back the way it was when `before` was taken, after its change couldn't be
    /// saved (a full disk, say). Otherwise a chat's keys would have moved on, or a chat started
    /// over, for a message that never left the phone, and the next save that worked would keep it.
    private func rollBack(to before: Data) {
        if let restored = try? Self.restoredInbox(before, keys: keys) { inbox = restored }
    }

    nonisolated static func restoredInbox(_ sealed: Data, keys: ProfileKeyset) throws -> ZkwInbox {
        try ZkwInbox.restore(identitySeed: keys.identitySeed, stateKey: keys.stateKey,
                             sealedState: sealed)
    }

    private func report(_ error: Error) {
        errorText = AppModel.describe(error)
    }
}

/// A profile read from disk and ready to show, prepared off the main thread by
/// `ProfileSession.open`.
///
/// The generated bindings don't mark `ZkwInbox` as Sendable, but zkw-ffi guards every call
/// into an inbox with a mutex, so handing one from a background task to the main actor is safe.
private struct LoadedProfile: @unchecked Sendable {
    let keys: ProfileKeyset
    let store: ProfileStore
    let inbox: ZkwInbox
    let demo: ZkwInbox?
    let data: ProfileData

    static func load(keys: ProfileKeyset, store: ProfileStore) throws -> LoadedProfile {
        var data: ProfileData
        let inbox: ZkwInbox
        let demo: ZkwInbox?
        if let saved = try store.load(keys) {
            data = saved
            inbox = try ZkwInbox.restore(identitySeed: keys.identitySeed,
                                         stateKey: keys.stateKey, sealedState: saved.inbox)
            demo = restoreDemo(keys: keys, data: &data)
            // A send cut short by a lock or crash may or may not have reached the network.
            // Show it as failed; sending it again is safe (see `retry`). Once the wallet shows
            // its transaction, `reconcileInterruptedSends` marks it sent or delivered instead.
            for i in data.messages.indices where data.messages[i].status == .sending {
                data.messages[i].status = .failed
                data.messages[i].interrupted = true
            }
        } else {
            // No file for this profile on this device (for example after restoring a device
            // backup, which never contains chat state). Start with an empty inbox, and ask when
            // the wallet was created before it starts: its own file held that date. Its wallet
            // settings were in that file too, so it starts with the new-profile ones (Tor on).
            data = ProfileData(inbox: Data(), walletRestored: true,
                               walletSettings: WalletSettings.standard, walletDateNeeded: true)
            // Prekeys stamped 0, as for a new profile (`emptyData`).
            inbox = try ZkwInbox(seed: keys.identitySeed, now: 0)
            demo = nil
        }
        // Prekeys rotate once the wallet knows the chain's time and it matches its block's
        // height (`refreshFromWallet`, `makeInvite`), never here on the phone's date.
        // Saving on every open re-seals all profile files, whichever profile was opened.
        try data.seal(inbox: inbox, demo: demo, keys: keys)
        try store.save(data, keys)
        return LoadedProfile(keys: keys, store: store, inbox: inbox, demo: demo, data: data)
    }

    /// Restores the demo contact. If its state is missing, damaged, or it never received our
    /// first message (say the app was killed right after saving), the demo contact is removed
    /// so it can be started again. It never blocks opening the profile.
    private static func restoreDemo(keys: ProfileKeyset, data: inout ProfileData) -> ZkwInbox? {
        if let state = data.demoContact,
           let bot = try? ZkwInbox.restore(identitySeed: keys.subkeyBytes(KeyLabel.demoIdentity),
                                           stateKey: keys.subkeyBytes(KeyLabel.demoState),
                                           sealedState: state),
           (try? bot.contacts())?.isEmpty == false {
            return bot
        }
        let demoIds = Set(data.contacts.filter(\.isDemo).map(\.id))
        data.contacts.removeAll { demoIds.contains($0.id) }
        data.messages.removeAll { demoIds.contains($0.peer) }
        return nil
    }
}

private extension ProfileData {
    /// Seals the live inbox (and demo contact, if any) into this record before it's written.
    mutating func seal(inbox: ZkwInbox, demo: ZkwInbox?, keys: ProfileKeyset) throws {
        self.inbox = try inbox.exportSealed(stateKey: keys.stateKey)
        demoContact = try demo?.exportSealed(stateKey: keys.subkeyBytes(KeyLabel.demoState))
    }
}
