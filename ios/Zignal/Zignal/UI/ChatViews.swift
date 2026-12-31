import SwiftUI

struct ChatListView: View {
    @Environment(AppModel.self) private var model
    private let session: ProfileSession
    @State private var showPhrase = false
    @State private var showInvite = false
    @State private var addContact = false
    @State private var showReminder = false
    @State private var path: [Data] = []

    init(session: ProfileSession) {
        self.session = session
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if !session.recoveryPhraseShown {
                    Section {
                        Button {
                            showPhrase = true
                        } label: {
                            Label("Back up your recovery phrase", systemImage: "key")
                        }
                    } footer: {
                        Text("Without it, a lost phone means a lost wallet.")
                    }
                }
                if session.walletDateNeeded {
                    WalletDateSection(session: session)
                }
                if session.clocksDisagree || session.serverTimesMismatch {
                    Section {
                        Label("This server's block times don't match the chain",
                              systemImage: "exclamationmark.triangle")
                    } footer: {
                        Text("A block's date is more than a day away from what its place in the chain says. Messages are still sent and read by the chain's height, so nothing is lost, but new invites and clean-up wait until the times match. Choose another server under Network.")
                    }
                }
                if session.wallet?.needsUpdate == true {
                    Section {
                        Label(RulesTrouble.title, systemImage: "arrow.down.circle")
                    } footer: {
                        Text(RulesTrouble.note)
                    }
                } else if session.wallet?.networkPaused == true {
                    Section {
                        Label(NetworkPause.title, systemImage: "pause.circle")
                    } footer: {
                        Text(NetworkPause.note)
                    }
                } else if session.wallet?.poolPaused == true {
                    Section {
                        Label(PoolPause.title, systemImage: "pause.circle")
                    } footer: {
                        Text(PoolPause.note)
                    }
                }
                if session.suggestsNewerIOS() {
                    Section {
                        Label(OlderIOS.title, systemImage: "iphone.gen3")
                        Button("Not now") { session.putOffNewerIOS() }
                    } footer: {
                        Text(OlderIOS.note)
                    }
                }
                if session.cameBackWithoutChats {
                    Section {
                        Label("This profile came back without its chats", systemImage: "arrow.counterclockwise")
                    } footer: {
                        Text("A recovery phrase brings back the wallet and your identity, not chats. To reach a contact again, one of you scans a new invite from the other. If your contact scans yours, their app asks to start the chat over.")
                    }
                }
                WalletSection(session: session)
                if session.contacts.isEmpty {
                    ContentUnavailableView {
                        Label("No conversations", systemImage: "bubble.left.and.bubble.right")
                    } description: {
                        Text("Add a contact from New chat with an invite, or try the encrypted chat with a demo contact that lives on this phone and needs no ZEC.")
                    } actions: {
                        Button("Start demo chat") { Task { await session.startDemoChat() } }
                            .buttonStyle(.borderedProminent)
                    }
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(session.contactsByRecent) { contact in
                        NavigationLink(value: contact.id) {
                            ChatRow(contact: contact, last: session.lastMessage(with: contact.id),
                                    unread: session.unreadCount(with: contact.id),
                                    status: session.chatStatus(contact.id),
                                    olderNote: session.olderChatNote(contact.id))
                        }
                    }
                }
                Section {
                    Button("Reminder", systemImage: "bell") { showReminder = true }
                } footer: {
                    Text("An optional nudge to open Zignal: every day, or after a length of time you pick. It never says whether anything arrived.")
                }
            }
            .navigationTitle("Chats")
            .navigationDestination(for: Data.self) { peer in
                ConversationView(session: session, peer: peer)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Lock", systemImage: "lock") { model.lock() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Recovery phrase", systemImage: "key") { showPhrase = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        // Not disabled while the wallet starts: the invite screen says so, and
                        // Send on the add-contact screen waits for the wallet.
                        Button("Show my invite", systemImage: "qrcode") { showInvite = true }
                        Button("Scan or paste an invite", systemImage: "qrcode.viewfinder") { addContact = true }
                        Divider()
                        Button("Start demo chat", systemImage: "sparkles") {
                            Task { await session.startDemoChat() }
                        }
                        .disabled(session.hasDemoContact)
                    } label: {
                        Label("New chat", systemImage: "square.and.pencil")
                    }
                }
            }
            .sheet(isPresented: $showPhrase) {
                RecoveryPhraseView(session: session)
                    .environment(model)
            }
            .sheet(isPresented: $showInvite) {
                ShowInviteView(session: session)
            }
            .sheet(isPresented: $addContact) {
                AcceptInviteView(session: session) { peer in path = [peer] }
            }
            .sheet(isPresented: $showReminder) {
                ReminderView()
            }
        }
        // One alert for the whole stack, so a pushed screen never shows a second copy.
        .errorAlert(session)
    }
}

private struct ChatRow: View {
    let contact: Contact
    let last: ChatMessage?
    /// Received messages that haven't been on screen yet.
    let unread: Int
    let status: ZkwChatStatus
    /// For a chat from before build 8: its last day, or that it has passed (`OlderChats`).
    let olderNote: String?

    /// Said under the name of a chat that can't be sent in any more, or not for much longer.
    private var statusText: String? {
        switch status {
        case .open: olderNote
        case .replaced: "Continues in a newer chat"
        case .endedByContact: "Ended by contact"
        }
    }

    private var unreadLabel: String {
        unread == 1 ? "1 new message" : "\(unread) new messages"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if unread > 0 {
                    Circle()
                        .fill(.tint)
                        .frame(width: 10, height: 10)
                        .accessibilityLabel(unreadLabel)
                }
                Text(contact.name).font(.headline)
                if contact.verified {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.tint)
                        .accessibilityLabel("Verified in person")
                }
                Spacer()
                if let last {
                    Text(last.date.formatted(date: .omitted, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(last?.text ?? "")
                .font(.subheadline)
                .foregroundStyle(unread > 0 ? Color.primary : Color.secondary)
                .lineLimit(1)
            if let statusText {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

struct ConversationView: View {
    let session: ProfileSession
    let peer: Data
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var showInfo = false
    @State private var confirmDelete = false

    var body: some View {
        let thread = session.messages(with: peer)
        let waitingForReply = FirstReply.isWaiting(thread)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(thread) { message in
                        MessageBubble(message: message,
                                      postageLine: Postage.line(message, name: session.contact(peer)?.name ?? "your contact"),
                                      showsStatus: !isDemo,
                                      checking: InterruptedSends.isBeingChecked(
                                          message, checked: session.checkedInterruptedSends),
                                      checkTakingLong: session.checkTakingLong,
                                      waitingForReply: waitingForReply) {
                            Task { await session.retry(message.id) }
                        }
                        .id(message.id)
                    }
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: thread.count) {
                if let last = session.messages(with: peer).last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if session.canWrite(in: peer) { composer } else { closedBar }
        }
        .navigationTitle(session.contact(peer)?.name ?? "Chat")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Contact info", systemImage: "info.circle") { showInfo = true }
        }
        .sheet(isPresented: $showInfo) {
            // A deleted chat leaves the screen with its Contact info.
            ContactInfoView(session: session, peer: peer) { dismiss() }
        }
        // An alert, not a confirmation dialog: iOS 26 and later leave a dialog's Cancel button out.
        .alert("Delete this chat?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                Task { if await session.deleteChat(peer, inform: false) { dismiss() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its messages and keys are erased from this phone. Nothing is sent.")
        }
        .alert("Send without postage?", isPresented: asksWithoutPostage, presenting: session.postageShort) { id in
            Button("Send without postage") {
                Task { await session.retry(id, withoutPostage: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This wallet can't cover the postage any more and still send about 10 messages of its own. The message can go out without it. Or cancel, add funds and try again.")
        }
        // Messages count as seen while this chat is on screen (see `ProfileSession.chatOpened`).
        .onAppear { session.chatOpened(peer) }
        .onDisappear { session.chatClosed(peer) }
    }

    /// True while a failed first message of this chat waits for an answer about its postage.
    private var asksWithoutPostage: Binding<Bool> {
        Binding(get: { session.messages(with: peer).contains { $0.id == session.postageShort } },
                set: { if !$0 { session.postageShort = nil } })
    }

    /// In place of the text box, for a chat that can't be sent in any more.
    private var closedBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch session.chatStatus(peer) {
            case .replaced(let newer):
                Text("This chat continues in a newer one with the same person, made after the encryption update. Messages that still arrive here are shown.")
                if session.contact(newer) != nil {
                    NavigationLink("Open the newer chat", value: newer)
                }
            case .endedByContact:
                Text("\(session.contact(peer)?.name ?? "Your contact") ended this chat. To talk again, one of you scans a new invite from the other.")
            case .open:
                // Only a chat from before build 8 gets here: its last day has passed.
                NewChatSuggestion(session: session, peer: peer, over: true)
            }
            Button("Delete this chat", systemImage: "trash", role: .destructive) { confirmDelete = true }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var composer: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if session.suggestsNewChat(peer) {
                NewChatSuggestion(session: session, peer: peer)
            }
            if let hint = walletHint ?? pauseHint {
                Text(hint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if draft.utf8.count > ProfileSession.maxTextBytes * 3 / 4 {
                Text("\(draft.utf8.count) / \(ProfileSession.maxTextBytes)")
                    .font(.caption2)
                    .foregroundStyle(tooLong ? Color.red : Color.secondary)
            }
            HStack(alignment: .bottom, spacing: 8) {
                // Autocorrect off: what you type here shouldn't feed the keyboard's learned words.
                TextField("Message", text: $draft, axis: .vertical)
                    .autocorrectionDisabled()
                    .lineLimit(1...6)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.quaternary, in: .rect(cornerRadius: 18))
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                }
                .disabled(!canSend)
                .accessibilityLabel("Send")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var tooLong: Bool { draft.utf8.count > ProfileSession.maxTextBytes }

    private var isDemo: Bool { session.contact(peer)?.isDemo == true }

    /// The network fee for a one-memo message (ZIP-317: two actions at 1,000 zatoshis).
    private static let smallestFee: Int64 = 2_000

    private var canSend: Bool {
        guard session.contact(peer) != nil, session.canWrite(in: peer), !tooLong,
              !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return isDemo || walletHint == nil
    }

    /// Why a real message can't go out yet, if it can't. A longer message can still fail for
    /// lack of funds; it then shows as not sent, with tap to send again.
    private var walletHint: String? {
        guard !isDemo, session.contact(peer) != nil else { return nil }
        guard let wallet = session.wallet else {
            return "The wallet is starting. Sending turns on when it's ready."
        }
        if wallet.needsUpdate { return RulesTrouble.chatHint }
        if case .failed = wallet.phase {
            return "The wallet stopped with an error. See Wallet on the chat list."
        }
        guard wallet.canTransact else {
            return "The wallet is starting. Sending turns on when it's ready."
        }
        if wallet.spendable < Self.smallestFee {
            return wallet.pending > 0
                ? "Waiting for ZEC to confirm before the next message can go out."
                : "Add funds to send: each message costs about 0.00002 ZEC."
        }
        return nil
    }

    /// Said under the message field while the network looks paused (`NetworkPause`) or the
    /// private pool frozen (`PoolPause`), when nothing else needs saying. Unlike `walletHint` it
    /// doesn't keep a message from being sent: the message waits, or shows as not sent.
    private var pauseHint: String? {
        guard !isDemo, session.contact(peer) != nil, let wallet = session.wallet else { return nil }
        if wallet.networkPaused { return NetworkPause.chatHint }
        return wallet.poolPaused ? PoolPause.chatHint : nil
    }

    private func send() {
        let text = draft
        draft = ""
        Task { await session.send(text, to: peer) }
    }
}

/// Above the message field of a chat made before build 8 (`ProfileSession.suggestsNewChat`): it
/// has a last day (`OlderChats`), and a new invite brings the stronger encryption. After that
/// day, in place of the message field (`over`).
private struct NewChatSuggestion: View {
    let session: ProfileSession
    let peer: Data
    var over = false
    @State private var showInvite = false

    private var name: String { session.contact(peer)?.name ?? "your contact" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(over
                 ? "This chat uses Zignal's older encryption and is read-only now. Messages that still arrive are shown. To keep talking, show \(name) a new invite, then link the two chats from the new chat's Contact info."
                 : "This chat uses Zignal's older encryption and becomes read-only after \(OlderChats.lastDay). Show \(name) a new invite to move to the stronger one, then link the two chats from the new chat's Contact info.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button("New invite", systemImage: "qrcode") { showInvite = true }
                if !over { Button("Not now") { session.putOffNewChat(peer) } }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 4)
        .sheet(isPresented: $showInvite) { ShowInviteView(session: session) }
    }
}

private struct MessageBubble: View {
    let message: ChatMessage
    /// "Postage from Sam: about 25 messages", for a first message that carries some.
    let postageLine: String?
    /// Real contacts show sending and delivery; demo messages never touch the network.
    let showsStatus: Bool
    /// A send cut short by a lock, waiting for the wallet's first check after unlock.
    let checking: Bool
    /// That check has taken longer than `ProfileSession.slowCheck`.
    let checkTakingLong: Bool
    /// Nothing from the contact has been read in this chat yet (see `FirstReply`).
    let waitingForReply: Bool
    let retry: () -> Void

    var body: some View {
        HStack {
            if message.outgoing { Spacer(minLength: 48) }
            VStack(alignment: message.outgoing ? .trailing : .leading, spacing: 4) {
                // Text(String) renders verbatim: no Markdown, so received text can't inject links.
                // No text selection: its Copy goes to the general pasteboard (other devices, no
                // expiry). This Copy stays on this device and clears after 60 seconds.
                Text(message.text)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .foregroundStyle(message.outgoing ? Color.white : Color.primary)
                    .background(message.outgoing ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
                                in: .rect(cornerRadius: 16))
                    .contentShape(.contextMenuPreview, .rect(cornerRadius: 16))
                    .contextMenu {
                        Button("Copy", systemImage: "doc.on.doc") { Clipboard.copy(message.text) }
                    }
                if let postageLine {
                    VStack(alignment: message.outgoing ? .trailing : .leading, spacing: 0) {
                        Text(postageLine).font(.caption)
                        Text(ZecFormat.string(message.postage ?? 0))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if showsStatus && checking {
                    Text(MessageCaption.whenAndMemos(message))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Label(InterruptedSends.checkingText(takingLong: checkTakingLong), systemImage: "clock")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if showsStatus && message.outgoing && message.status == .failed {
                    Text(MessageCaption.whenAndMemos(message))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Button(action: retry) {
                        Label("Not sent. Tap to send again.", systemImage: "exclamationmark.circle")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderless)
                    .tint(.red)
                } else {
                    Text(caption)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if !message.outgoing { Spacer(minLength: 48) }
        }
    }

    /// When, how many memos, and the status (`MessageCaption`).
    private var caption: String {
        MessageCaption.text(message, network: showsStatus, waitingForReply: waitingForReply)
    }
}

struct ContactInfoView: View {
    let session: ProfileSession
    let peer: Data
    /// Called once the chat has been deleted, after this sheet closes.
    var onDeleted: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var confirmDelete = false
    @State private var linkTo: Contact?
    @State private var deleting = false

    private var contact: Contact? { session.contact(peer) }
    private var isDemo: Bool { contact?.isDemo == true }
    private var status: ZkwChatStatus { session.chatStatus(peer) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .autocorrectionDisabled()
                } header: {
                    Text("Name")
                } footer: {
                    Text("Only stored on this phone, encrypted. Never sent.")
                }
                Section {
                    if let number = session.safetyNumber(for: peer) {
                        SafetyNumberGrid(number: number)
                    }
                    Toggle("Verified in person", isOn: verified)
                } header: {
                    Text("Safety number")
                } footer: {
                    Text(session.isOldChat(peer)
                         ? "Compare these 60 digits with your contact in person or on a call. If they match, nobody is intercepting your chat, and you can mark it verified in person."
                         : "Compare these 60 digits with your contact in person. If they match, nobody is intercepting this chat, and you can mark it verified in person. Each chat has its own number: a new chat with the same person needs checking again.")
                }
                encryptionSection
                Section {
                    Button("Delete chat", systemImage: "trash", role: .destructive) { confirmDelete = true }
                        .disabled(deleting)
                } footer: {
                    Text(isDemo || status == .endedByContact
                         ? "Erases this chat's messages and keys from this phone."
                         : "Erases this chat's messages and keys from this phone. You can also tell your contact's phone that the chat has ended: that is one message, with its network fee.")
                }
            }
            .navigationTitle("Contact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        session.rename(peer, to: name)
                        dismiss()
                    }
                }
            }
            .onAppear { name = session.contact(peer)?.name ?? "" }
            // Alerts for the same reason as in `ConversationView`: a dialog's Cancel button can be left out.
            .alert("Delete this chat?", isPresented: $confirmDelete) {
                Button("Delete", role: .destructive) { delete(inform: false) }
                if !isDemo && status == .open {
                    Button("Delete and inform contact", role: .destructive) { delete(inform: true) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(isDemo || status != .open
                     ? "Its messages and keys are erased from this phone. Nothing is sent."
                     : "Delete: erased from this phone, nothing is sent, and what your contact sends later isn't read.\nDelete and inform contact: one last message tells their phone the chat has ended.")
            }
            .alert("Same person as \(linkTo?.name ?? "this chat")?", isPresented: Binding(
                get: { linkTo != nil }, set: { if !$0 { linkTo = nil } }
            ), presenting: linkTo) { old in
                Button("Link the chats") {
                    session.linkChat(old: old.id, to: peer)
                    linkTo = nil
                    name = session.contact(peer)?.name ?? name
                }
                Button("Cancel", role: .cancel) { linkTo = nil }
            } message: { _ in
                Text("Only if this new chat is with the person from that older chat. The older chat becomes read-only and this one takes its name. Verify this chat's safety number again: it has its own.")
            }
        }
    }

    /// Which encryption this chat uses, and linking a new chat to the same person's old one.
    @ViewBuilder private var encryptionSection: some View {
        if isDemo {
            EmptyView()
        } else if session.isOldChat(peer) {
            Section {
                Label("Made before the encryption update", systemImage: "clock.arrow.circlepath")
            } footer: {
                Text("\(session.olderChatEnded(peer) ? "It is read-only now." : "It becomes read-only after \(OlderChats.lastDay).") For the stronger encryption (P-521 with ML-KEM-1024), start a new chat with a new invite, then link it to this one from the new chat's Contact info.")
            }
        } else if let old = session.oldChat(linkedTo: peer) {
            Section {
                Label("Continues the chat with \(old.name) from before the update", systemImage: "link")
            }
        } else if !session.linkableOldChats.isEmpty {
            Section {
                Menu {
                    ForEach(session.linkableOldChats) { old in
                        Button(old.name) { linkTo = old }
                    }
                } label: {
                    Label("Same person as an older chat…", systemImage: "link")
                }
            } footer: {
                Text("If this new chat is with someone you already talked to before the update, link it to that chat. The older chat then becomes read-only.")
            }
        }
    }

    private func delete(inform: Bool) {
        deleting = true
        Task {
            let gone = await session.deleteChat(peer, inform: inform)
            deleting = false
            if gone {
                dismiss()
                onDeleted()
            }
        }
    }

    private var verified: Binding<Bool> {
        Binding(get: { session.contact(peer)?.verified ?? false },
                set: { session.setVerified(peer, $0) })
    }
}

private extension View {
    func errorAlert(_ session: ProfileSession) -> some View {
        alert("Something went wrong", isPresented: Binding(
            get: { session.errorText != nil },
            set: { if !$0 { session.errorText = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(session.errorText ?? "")
        }
    }
}

/// Shown when this profile's file wasn't on the phone (for example after restoring a phone
/// backup): its chats start empty, and its wallet waits for a date to look for its funds from.
private struct WalletDateSection: View {
    let session: ProfileSession
    @State private var heightText = ""
    @State private var created: Date?
    @State private var showSettings = false

    var body: some View {
        let height = WalletStart.check(heightText)
        Section {
            WalletStartFields(heightText: $heightText, date: $created)
            Button("Find my funds") {
                Task { await session.setWalletStart(date: created, height: height.value) }
            }
            .disabled(!height.isUsable)
            // Before the first sync, so it already uses the server and Tor setting chosen here.
            Button("Network settings", systemImage: "network") { showSettings = true }
                .sheet(isPresented: $showSettings) { WalletSettingsView(session: session) }
        } header: {
            Text("When was this wallet created?")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text("This profile's chats weren't on this phone, for example after restoring a phone backup, so they start empty. Its funds are still on the chain.")
                Text("To choose the server or the Tor setting for the first sync, open Network settings before Find my funds.")
                WalletStartFooter(height: height)
            }
        }
    }
}
