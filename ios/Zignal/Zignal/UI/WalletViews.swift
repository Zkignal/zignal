import CoreImage.CIFilterBuiltins
import SwiftUI

/// The wallet at the top of the chat list: sync state, balance, funding and settings.
struct WalletSection: View {
    private let session: ProfileSession
    @State private var showFunds = false
    @State private var showSettings = false
    @State private var preparing = false

    init(session: ProfileSession) {
        self.session = session
    }

    var body: some View {
        if let wallet = session.wallet {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        // While the network looks paused or the private pool frozen, "Up to date"
                        // would read as if all were well.
                        Label(pauseStatus(wallet) ?? statusText(wallet.phase),
                              systemImage: pauseStatus(wallet) != nil ? "pause.circle" : statusIcon(wallet.phase))
                            .foregroundStyle(isFailed(wallet.phase) ? Color.red : Color.primary)
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text(ZecFormat.string(wallet.spendable)).monospacedDigit()
                            if wallet.pending > 0 {
                                Text("+ \(ZecFormat.string(wallet.pending)) confirming")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                    // A server that can't be reached, or is behind: the row says so in a few words,
                    // and this says what it means and what to do (`ServerTrouble`).
                    // The same for one that missed Zcash's last upgrade (`RulesTrouble`).
                    if ServerTrouble.isStatus(wallet.phase) || RulesTrouble.isStatus(wallet.phase),
                       let trouble = wallet.serverTrouble {
                        Text(trouble)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    // Bordered so each one reads as a button, not as text. An explicit style also
                    // keeps each button its own tap target inside the list row.
                    HStack(spacing: 8) {
                        Button("Add funds", systemImage: "qrcode") { showFunds = true }
                        Button(prepareTitle(readiness), systemImage: prepareIcon(readiness)) {
                            Task {
                                preparing = true
                                _ = await session.prepareForChatting()
                                preparing = false
                            }
                        }
                        .disabled(preparing || readiness != .prepare || !wallet.canTransact)
                        Spacer(minLength: 0)
                        // Icon only, so the row fits a phone's width; VoiceOver still reads "Network".
                        Button("Network", systemImage: "network") { showSettings = true }
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    if let note = readinessNote(readiness) {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                // While this row is on screen, once a minute: has the network stopped?
                // (`NetworkPause`; the server is only asked when the newest block is old.)
                .task(id: ObjectIdentifier(wallet)) {
                    while !Task.isCancelled {
                        await wallet.checkNetworkPause()
                        try? await Task.sleep(for: .seconds(60))
                    }
                }
                // On this row, not the section: a modifier on a section applies to every row.
                .sheet(isPresented: $showFunds) { AddFundsView(session: session) }
                .sheet(isPresented: $showSettings) { WalletSettingsView(session: session) }
            } header: {
                Text("Wallet")
            } footer: {
                Text("Each message is one shielded Zcash transaction and costs about 0.00002 ZEC in network fees. \"Prepare\" splits your balance into a few notes, once, so several messages can go out in a row.")
            }
        }
    }

    private var readiness: ChatReadiness? { session.chatReadiness }

    private func prepareTitle(_ readiness: ChatReadiness?) -> String {
        if preparing { return "Preparing…" }
        switch readiness {
        case .ready: return "Ready"
        case .confirming: return "Confirming…"
        case .prepare, .notEnough, nil: return "Prepare"
        }
    }

    private func prepareIcon(_ readiness: ChatReadiness?) -> String {
        switch readiness {
        case .ready: "checkmark.circle"
        case .confirming: "hourglass"
        case .prepare, .notEnough, nil: "square.split.2x2"
        }
    }

    /// One line under the buttons saying what the wallet can do now. Nil when nothing needs saying.
    private func readinessNote(_ readiness: ChatReadiness?) -> String? {
        switch readiness {
        case .ready(let messages):
            "Ready: about \(messages) messages can go out back to back."
        case .confirming:
            "Confirming. Messages can go out back to back again in a few minutes."
        case .prepare:
            "Prepare splits your balance so several messages can go out in a row."
        case .notEnough(let minimum):
            "Prepare needs \(ZecFormat.string(minimum)) that has confirmed. Single messages still work."
        case nil:
            nil
        }
    }

    /// The row's words while messages can't go through, though the wallet itself is fine.
    private func pauseStatus(_ wallet: WalletEngine) -> String? {
        if wallet.networkPaused { return NetworkPause.status }
        return wallet.poolPaused && wallet.phase == .ready ? PoolPause.status : nil
    }

    private func statusText(_ phase: WalletEngine.Phase) -> String {
        switch phase {
        case .starting: "Starting"
        case .syncing(let percent): "Syncing \(percent)%"
        case .ready: "Up to date"
        case .stopped: "Stopped"
        case .failed(let reason): reason
        }
    }

    private func statusIcon(_ phase: WalletEngine.Phase) -> String {
        switch phase {
        case .starting, .syncing: "arrow.triangle.2.circlepath"
        case .ready: "checkmark.circle"
        case .stopped: "pause.circle"
        case .failed: "exclamationmark.triangle"
        }
    }

    private func isFailed(_ phase: WalletEngine.Phase) -> Bool {
        if case .failed = phase { true } else { false }
    }
}

/// A fresh shielded address to fund this profile's wallet.
struct AddFundsView: View {
    private let session: ProfileSession
    @Environment(\.dismiss) private var dismiss
    @State private var address: String?
    @State private var errorText: String?
    @State private var copied = false

    init(session: ProfileSession) {
        self.session = session
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if let address {
                        QRCodeView(text: address)
                            .frame(maxWidth: 280)
                            .padding()
                            .background(.white, in: .rect(cornerRadius: 16))
                        Text(address)
                            .font(.footnote.monospaced())
                            .multilineTextAlignment(.center)
                        Button(copied ? "Copied" : "Copy address", systemImage: "doc.on.doc") {
                            Clipboard.copy(address)
                            copied = true
                        }
                        Button("Share address", systemImage: "square.and.arrow.up") {
                            ShareSheet.present(address)
                        }
                    } else if let errorText {
                        Text(errorText).foregroundStyle(.red)
                    } else {
                        ProgressView()
                    }
                    Text("Send ZEC from any wallet that supports shielded (Orchard) addresses. It can be spent after 10 confirmations, about 4 minutes. Start small: a few hundred messages cost about 0.006 ZEC.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding()
            }
            .navigationTitle("Add funds")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task {
                guard address == nil else { return }
                do {
                    guard let wallet = session.wallet else { throw ZignalError.walletNotReady }
                    address = try await wallet.newAddress()
                } catch {
                    errorText = AppModel.describe(error)
                }
            }
        }
    }
}

/// Server and Tor choices for this profile's wallet.
struct WalletSettingsView: View {
    private let session: ProfileSession
    @Environment(\.dismiss) private var dismiss
    @State private var servers: [WalletSettings.Server] = []
    @State private var torEnabled = true
    @State private var newServer = ""
    @State private var seal: DeviceSecrets.SealStatus?

    init(session: ProfileSession) {
        self.session = session
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Use Tor", isOn: $torEnabled)
                } footer: {
                    Text("On for new profiles. The server you use can see your IP address. With Tor on, it can't for sending and fetching messages, but downloading blocks and the live feed of new transactions still connect directly. With Tor off, the wallet starts faster. Your own server hides it completely.")
                }
                Section {
                    ForEach(servers, id: \.self) { server in
                        Text(server.label).font(.body.monospaced())
                    }
                    .onDelete { servers.remove(atOffsets: $0) }
                    .onMove { servers.move(fromOffsets: $0, toOffset: $1) }
                    HStack {
                        TextField("host:port", text: $newServer)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                        Button("Add") {
                            if let server = WalletSettings.Server(newServer), !servers.contains(server) {
                                servers.append(server)
                                newServer = ""
                            }
                        }
                        .disabled(WalletSettings.Server(newServer) == nil)
                    }
                } header: {
                    Text("Servers")
                } footer: {
                    Text("The first server is used; drag to reorder. These are public lightwalletd servers, not run by Zignal. Add your own to stop relying on them.")
                }
                Section {
                    Button("Restore defaults") {
                        servers = WalletSettings.standard.servers
                        torEnabled = WalletSettings.standard.torEnabled
                    }
                }
                #if DEBUG
                Section {
                    ForEach(WalletSettings.testServers, id: \.self) { server in
                        Button(server.label) {
                            servers.removeAll { $0 == server }
                            servers.insert(server, at: 0)
                        }
                        .font(.body.monospaced())
                    }
                } header: {
                    Text("Test servers")
                } footer: {
                    Text("Debug builds only. Tap one to put it first in the list, then Save. Restore defaults removes it.")
                }
                #endif
                if let seal {
                    Section {
                        LabeledContent("Phone seal", value: seal == .postQuantum ? "Post-quantum" : "P-256")
                    } header: {
                        Text("This phone")
                    } footer: {
                        Text(Self.sealFooter(seal))
                    }
                }
            }
            .navigationTitle("Network")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let settings = WalletSettings(servers: servers, torEnabled: torEnabled)
                        Task { await session.updateWalletSettings(settings) }
                        dismiss()
                    }
                    .disabled(servers.isEmpty)
                }
                ToolbarItem(placement: .topBarLeading) { EditButton() }
            }
            .onAppear {
                servers = session.walletSettings.servers
                torEnabled = session.walletSettings.torEnabled
                seal = DeviceSecrets.app.sealStatus()
            }
        }
    }

    private static func sealFooter(_ seal: DeviceSecrets.SealStatus) -> String {
        switch seal {
        case .postQuantum:
            return "The PIN vault and this phone's device key are sealed by two keys in the Secure Enclave, P-256 and ML-KEM-1024. Opening them needs both."
        case .classic:
            return "The PIN vault and this phone's device key are sealed by a P-256 key in the Secure Enclave. The post-quantum seal (P-256 with ML-KEM-1024) is tried again at the next unlock."
        case .classicNeedsNewerIOS:
            return "The PIN vault and this phone's device key are sealed by a P-256 key in the Secure Enclave. The post-quantum seal (P-256 with ML-KEM-1024) needs iOS 26 or later."
        }
    }
}

/// A QR code for text, drawn sharp at any size. Generated once per text, not on every redraw.
struct QRCodeView: View {
    private let text: String
    private let correction: String
    @State private var image: UIImage?
    @State private var failed = false

    /// - Parameter correction: error correction, "L", "M", "Q" or "H". Lower fits more data
    ///   in fewer, larger squares.
    init(text: String, correction: String = "M") {
        self.text = text
        self.correction = correction
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel("QR code")
            } else if failed {
                Text("Couldn't draw the QR code. Use Copy instead.").foregroundStyle(.secondary)
            } else {
                Color.clear.aspectRatio(1, contentMode: .fit)
            }
        }
        .task(id: text) {
            image = Self.image(for: text, correction: correction)
            failed = image == nil
        }
    }

    private static func image(for text: String, correction: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = correction
        guard let output = filter.outputImage,
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
