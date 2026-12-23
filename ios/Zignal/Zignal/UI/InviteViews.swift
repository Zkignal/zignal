import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import Vision
import VisionKit

/// Shows a new invite as a QR code for one contact to scan.
struct ShowInviteView: View {
    private let session: ProfileSession
    @Environment(\.dismiss) private var dismiss
    @State private var code: String?
    @State private var errorText: String?
    @State private var copied = false
    /// Who the invite is for, if the user says: the chat it starts opens under this name.
    @State private var inviteFor = ""
    @FocusState private var naming: Bool

    init(session: ProfileSession) {
        self.session = session
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if let code {
                        // Low error correction keeps this large code as sparse as possible;
                        // a screen held up to a camera doesn't need more.
                        QRCodeView(text: code, correction: "L")
                            .padding(12)
                            .background(.white, in: .rect(cornerRadius: 16))
                        Text("On your contact's phone: New chat, then Scan or paste an invite.")
                            .multilineTextAlignment(.center)
                        Text("Only one of you needs to scan. If you both do, the chat you don't use is erased after 7 days.")
                            .font(.footnote.weight(.semibold))
                            .multilineTextAlignment(.center)
                        Button(copied ? "Copied" : "Copy invite", systemImage: "doc.on.doc") {
                            Clipboard.copy(code)
                            copied = true
                        }
                        Button("Share invite", systemImage: "square.and.arrow.up") {
                            ShareSheet.present(code)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            TextField("Who is this invite for? (optional)", text: $inviteFor)
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                                .focused($naming)
                                .submitLabel(.done)
                                .onSubmit { saveName() }
                            Text("The chat this invite starts will open under this name. It's only stored on this phone, encrypted. It's never sent and isn't part of the invite.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .onChange(of: naming) { _, typing in
                            if !typing { saveName() }
                        }
                        // Saved as it is typed too: the invite can be answered while this
                        // screen is still open, and the chat then opens under the name on it.
                        .onChange(of: inviteFor) { saveName() }
                    } else if let errorText {
                        Text(errorText).foregroundStyle(.red)
                    } else {
                        ProgressView("Creating invite")
                    }
                    Text("Works once, for 7 days: the first person to use it becomes your contact. It holds a new address used only for that contact, and your public keys. Showing it in person is safest; after your first messages, compare safety numbers to mark the contact verified.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding()
            }
            .navigationTitle("Your invite")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        saveName()
                        dismiss()
                    }
                }
            }
            .task {
                guard code == nil else { return }
                do {
                    code = try await session.makeInvite()
                } catch {
                    errorText = AppModel.describe(error)
                }
            }
            // Also when the sheet is swiped away.
            .onDisappear { saveName() }
        }
    }

    /// Keeps the name with the invite; an empty field forgets it (`ProfileSession.nameInvite`).
    private func saveName() {
        if let code { session.nameInvite(code, inviteFor) }
    }
}

/// Starts a chat from a contact's invite: scan or paste it, then write a first message.
struct AcceptInviteView: View {
    private let session: ProfileSession
    private let onStarted: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var code: String?
    /// What to call the new contact, if the user says. Stays on this phone.
    @State private var contactName = ""
    @State private var firstText = ""
    @State private var sending = false
    @State private var errorText: String?
    @State private var cameraReady = false
    /// Turned off as soon as an invite is read, so the camera doesn't stay on while the first
    /// message is typed.
    @State private var camera = ScannerCamera()
    @State private var pasted = ""
    /// The contact's name when the invite comes from someone already in the contacts.
    @State private var replacing: String?
    @State private var confirmReplace = false
    /// True when the invite is from someone who isn't a contact yet (`ProfileSession.canAddPostage`).
    @State private var postageAllowed = false
    /// Postage for the new contact (`Postage`): off until the user turns it on.
    @State private var addPostage = false
    @State private var postage = 10
    /// The size being asked about. What the question names is exactly what is sent.
    @State private var askedPostage = 10
    @State private var confirmPostage = false

    /// - Parameter onStarted: called with the new contact once the chat has started.
    init(session: ProfileSession, onStarted: @escaping (Data) -> Void) {
        self.session = session
        self.onStarted = onStarted
    }

    var body: some View {
        NavigationStack {
            Form {
                if code == nil {
                    Section {
                        // Paste comes first: it works without camera access.
                        PasteButton(payloadType: String.self) { strings in
                            if let text = strings.first { accept(text) }
                        }
                        // Also takes a long-press Paste, in case the button above has nothing
                        // to offer for an invite copied from another app.
                        TextField("Or paste the invite here", text: $pasted, axis: .vertical)
                            .lineLimit(1...3)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .onChange(of: pasted) { _, text in
                                // An invite arrives all at once when pasted; don't judge typing.
                                if text.count >= 40 { accept(text) }
                            }
                        if cameraReady {
                            InviteScanner(camera: camera) { accept($0) }
                                .frame(height: 320)
                                .listRowInsets(EdgeInsets())
                        }
                    } footer: {
                        Text(scanFooter)
                    }
                } else {
                    Section {
                        if let replacing {
                            Label("New invite from \(replacing)", systemImage: "exclamationmark.triangle")
                        } else {
                            Label("Invite found", systemImage: "checkmark.circle")
                            TextField("Name (optional)", text: $contactName)
                                .autocorrectionDisabled()
                        }
                        TextField("First message", text: $firstText, axis: .vertical)
                            .autocorrectionDisabled()
                            .lineLimit(1...6)
                    } footer: {
                        VStack(alignment: .leading, spacing: 8) {
                            if let replacing {
                                Text("You already have a chat with \(replacing). Sending starts it over: messages sent on the old chat after that may not arrive. Do this only if \(replacing) made this invite just now, for example after restoring their phone.")
                            }
                            if replacing == nil {
                                Text("The name is only stored on this phone, encrypted. It's never sent.")
                            }
                            Text(session.wallet?.canTransact == true
                                 ? "Your first message starts the encrypted chat. It goes out as one shielded transaction; the network fee is about \(firstFee)."
                                 : "Send becomes available once the wallet has started.")
                        }
                    }
                    if showsPostage { postageSection }
                }
                if let errorText {
                    Section { Text(errorText).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Add contact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if code != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        if sending {
                            ProgressView()
                        } else {
                            Button(replacing == nil ? "Send" : "Start over") {
                                if replacing != nil {
                                    confirmReplace = true
                                } else if addPostage {
                                    askedPostage = postage
                                    confirmPostage = true
                                } else {
                                    send()
                                }
                            }
                            .disabled(!canSend)
                        }
                    }
                }
            }
            .interactiveDismissDisabled(sending)
            .confirmationDialog("Start the chat with \(replacing ?? "this contact") over?",
                                isPresented: $confirmReplace, titleVisibility: .visible) {
                Button("Start over", role: .destructive) { send() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Only if they made this invite just now. If it's the invite you scanned before, cancel: an invite works only once.")
            }
            .confirmationDialog("Send \(askedAmount) as postage?",
                                isPresented: $confirmPostage, titleVisibility: .visible) {
                Button("Send with postage") { send(postage: askedPostage) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("About \(askedPostage) messages for your new contact. It leaves your wallet with this first message and can't be taken back. Only send it to someone you know.")
            }
            .task {
                // Asks for the camera the first time; returns at once after that.
                guard InviteScanner.isSupported else { return }
                _ = await AVCaptureDevice.requestAccess(for: .video)
                cameraReady = InviteScanner.isAvailable
            }
        }
    }

    private var scanFooter: String {
        (cameraReady
         ? "Paste the invite your contact sent you, or point the camera at their invite."
         : "Paste the invite your contact sent you. To scan instead, allow camera access for Zignal in Settings (needs iPhone XS or later).")
            + " Only one of you needs to scan: if your contact has scanned your invite, you don't need theirs."
    }

    private var canSend: Bool {
        let text = firstText.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text.utf8.count <= ProfileSession.maxTextBytes
            && session.wallet?.canTransact == true
            && (!addPostage || offeredPostage.contains(postage))
    }

    /// How many memos the first message will take as it is typed now.
    private var firstMemos: Int {
        Postage.firstMessageMemos(textBytes: firstText.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count)
    }

    /// The first message's network fee, for the text under it.
    private var firstFee: String { ZecFormat.string(Postage.firstMessageFee(memos: firstMemos)) }

    /// The amount the question names, and what is sent on "Send with postage".
    private var askedAmount: String { ZecFormat.string(Postage.total(messages: askedPostage)) }

    /// The postage sizes this wallet can give right now.
    private var offeredPostage: [Int] {
        guard let wallet = session.wallet, wallet.canTransact else { return [] }
        return Postage.offered(spendable: wallet.spendable, memos: firstMemos)
    }

    private var showsPostage: Bool {
        replacing == nil && postageAllowed && (addPostage || !offeredPostage.isEmpty)
    }

    private var postageSection: some View {
        Section {
            Toggle("Add postage", isOn: $addPostage)
                .onChange(of: addPostage) { _, on in
                    guard on, let wallet = session.wallet else { return }
                    postage = Postage.preselected(spendable: wallet.spendable, memos: firstMemos) ?? 10
                }
            if addPostage {
                Picker("Messages", selection: $postage) {
                    ForEach(Postage.sizes, id: \.self) { size in
                        Text("\(size)").tag(size)
                    }
                }
                .pickerStyle(.segmented)
                VStack(alignment: .leading, spacing: 2) {
                    Text("About \(postage) messages")
                    Text(ZecFormat.string(Postage.total(messages: postage)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !offeredPostage.contains(postage) {
                        Text("This wallet can't cover that and still send a few messages of its own.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
        } footer: {
            Text("Optional, once per new contact: a little ZEC from your wallet, so they can answer without buying any first. It goes with this first message. A Zignal invite never asks for it.")
        }
    }

    /// Takes the first scanned or pasted text that is a valid invite.
    private func accept(_ text: String) {
        guard code == nil else { return }
        guard !InviteCode.asksForZec(text) else {
            errorText = ZignalError.codeAsksForZec.errorDescription
            return
        }
        guard let invite = InviteCode.decode(text), InviteCode.inviterID(invite) != nil else {
            errorText = ZignalError.invalidInvite.errorDescription
            return
        }
        guard let address = InviteCode.address(invite), ContactAddress.isValid(address) else {
            errorText = ZignalError.invalidAddress.errorDescription
            return
        }
        do {
            switch try session.checkInvite(invite) {
            case .new:
                replacing = nil
            case .existingContact(let name):
                replacing = name
            case .ownInvite:
                errorText = ZignalError.ownInvite.errorDescription
                return
            case .olderVersion:
                errorText = ZignalError.olderInvite.errorDescription
                return
            case .alreadyUsed:
                errorText = ZignalError.inviteAlreadyUsed.errorDescription
                return
            }
        } catch {
            errorText = AppModel.describe(error)
            return
        }
        // Nothing needs the camera once an invite is read, scanned or pasted.
        camera.turnOff()
        postageAllowed = session.canAddPostage(invite)
        code = text
        errorText = nil
    }

    /// `postage`: the size the user just confirmed, or nil for none.
    private func send(postage: Int? = nil) {
        guard let code, !sending else { return }
        sending = true
        errorText = nil
        Task {
            let peer = await session.acceptInvite(code, firstText: firstText, name: contactName,
                                                  replacing: replacing != nil, postage: postage)
            sending = false
            if let peer {
                // A failed broadcast still starts the chat: the message shows as not sent,
                // with tap to send again, and the error appears on the chat screen.
                dismiss()
                onStarted(peer)
            } else {
                // Shown here, not as an alert behind this sheet.
                errorText = session.errorText ?? ZignalError.invalidInvite.errorDescription
                session.errorText = nil
            }
        }
    }
}

/// Ends the invite scanner's camera for good, without waiting for the Add contact screen to
/// close. The camera's green dot used to stay on until that screen closed, so turning off
/// doesn't wait for SwiftUI to remove the scanner: it stops the scanner and takes it out of its
/// holder, which lets it go and the camera with it.
@MainActor
final class ScannerCamera {
    /// True once turned off. A scanner made after that never starts.
    private(set) var isOff = false
    fileprivate weak var scanner: DataScannerViewController?

    func turnOff() {
        isOff = true
        guard let scanner else { return }
        self.scanner = nil
        scanner.stopScanning()
        scanner.delegate = nil
        // Taken out just after: this often runs inside the scanner's own call that reported the
        // invite.
        Task { @MainActor in
            scanner.willMove(toParent: nil)
            scanner.view.removeFromSuperview()
            scanner.removeFromParent()
        }
    }
}

/// The live camera QR scanner. Calls `onCode` with each new QR code it reads, until `camera` is
/// turned off.
struct InviteScanner: UIViewControllerRepresentable {
    let camera: ScannerCamera
    let onCode: (String) -> Void

    /// False on devices without the scanner (before iPhone XS).
    static var isSupported: Bool { DataScannerViewController.isSupported }

    /// False without camera access, or on devices without the scanner.
    static var isAvailable: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    /// A plain holder with the scanner as its child, so `ScannerCamera` can take the scanner
    /// out, and end its camera, whatever SwiftUI does with the holder.
    func makeUIViewController(context: Context) -> UIViewController {
        let holder = UIViewController()
        guard !camera.isOff else { return holder }
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .accurate,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        holder.addChild(scanner)
        scanner.view.frame = holder.view.bounds
        scanner.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.view.addSubview(scanner.view)
        scanner.didMove(toParent: holder)
        camera.scanner = scanner
        return holder
    }

    func updateUIViewController(_ holder: UIViewController, context: Context) {
        context.coordinator.onCode = onCode
        guard !camera.isOff, let scanner = camera.scanner else { return }
        if !scanner.isScanning { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ holder: UIViewController, coordinator: Coordinator) {
        coordinator.camera.turnOff()
    }

    func makeCoordinator() -> Coordinator { Coordinator(camera: camera, onCode: onCode) }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let camera: ScannerCamera
        var onCode: (String) -> Void

        init(camera: ScannerCamera, onCode: @escaping (String) -> Void) {
            self.camera = camera
            self.onCode = onCode
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !camera.isOff else { return }
            for item in addedItems {
                if case .barcode(let barcode) = item, let text = barcode.payloadStringValue {
                    onCode(text)
                    return
                }
            }
        }
    }
}

/// Copies to this phone only: never to other devices through Universal Clipboard. The copy
/// expires after 60 seconds: iOS removes it then, whatever else happens. The Lock button and the
/// next unlock remove it sooner (see `clearOurCopy`), also after the app was ended. Going to the
/// background keeps the copy, so it can be pasted into another app. Stored as UTF-8 plain text,
/// the type that the system Paste button and other apps read as text.
@MainActor
enum Clipboard {
    /// How long a copy stays on the pasteboard when nothing removes it sooner.
    static let lifetime: TimeInterval = 60
    /// Where the mark is kept. Tests use their own service.
    static var markService = Keychain.appService
    /// The pasteboard's change count right after Zignal's last copy (for the Debug log).
    private static var ourCopy: Int?
    /// When Zignal's last copy expires; until then it may still be on the pasteboard. Also kept
    /// in the Keychain (`pasteboardMark`, with the count), because this is gone once the app is
    /// ended.
    private static var ourCopyExpires: Date?

    static func copy(_ text: String) {
        let expires = Date().addingTimeInterval(lifetime)
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: text]],
            options: [.localOnly: true, .expirationDate: expires]
        )
        let count = UIPasteboard.general.changeCount
        ourCopy = count
        ourCopyExpires = expires
        // Only the count and the expiry time, never what was copied.
        let mark = "\(count) \(Int(expires.timeIntervalSince1970))"
        try? Keychain.write(Data(mark.utf8), to: .pasteboardMark, service: markService)
        #if DEBUG
        debugLog("copied")
        #endif
    }

    /// Clears the pasteboard while Zignal's last copy may still be on it (within its 60 seconds),
    /// so a message, an invite or an address copied in one profile can't be pasted after a lock
    /// (into the other profile, or into another app). The pasteboard's change count can't tell
    /// whether the copy is still there: an iPhone changes it by itself while Zignal is in the
    /// background (an iPhone test on November 21: up by 2 on every trip to the Home Screen, with
    /// nothing copied). So something copied elsewhere within those 60 seconds is cleared too.
    /// Once they are over, iOS has removed the copy and nothing is touched.
    static func clearOurCopy() {
        #if DEBUG
        debugLog("clear asked, saved mark \(savedMark().map { String($0) } ?? "none")")
        #endif
        let inMemory = ourCopyExpires.map { Date() < $0 } ?? false
        let mayStillBeThere = inMemory || savedMark() != nil
        ourCopy = nil
        ourCopyExpires = nil
        try? Keychain.delete(.pasteboardMark, service: markService)
        guard mayStillBeThere else { return }
        UIPasteboard.general.items = []
        #if DEBUG
        debugLog("cleared")
        #endif
    }

    #if DEBUG
    /// Debug builds only: the pasteboard's change count and Zignal's mark, never what was copied.
    static func debugLog(_ event: String) {
        print("Zignal debug: pasteboard \(event): change count \(UIPasteboard.general.changeCount), mark in memory \(ourCopy.map { String($0) } ?? "none")")
    }
    #endif

    /// The change count kept by an earlier run of the app. Nil once the copy has expired: iOS
    /// removed it then, and a later copy elsewhere may have the same count after a restart.
    private static func savedMark() -> Int? {
        guard let data = try? Keychain.read(.pasteboardMark, service: markService) else { return nil }
        let parts = String(decoding: data, as: UTF8.self).split(separator: " ")
        guard parts.count == 2, let count = Int(parts[0]), let expires = Int(parts[1]),
              Date().timeIntervalSince1970 < TimeInterval(expires) else { return nil }
        return count
    }

    /// Tests only: forgets the in-memory mark, as ending the app does.
    static func forgetInMemoryMark() {
        ourCopy = nil
        ourCopyExpires = nil
    }
}

/// The system share sheet for an invite or an address, so it goes straight to the app the user
/// picks (Messages, Signal, AirDrop) without passing through the pasteboard. Its own Copy action
/// is left out: that would put the text on the general pasteboard, with no expiry.
@MainActor
enum ShareSheet {
    static let excluded: [UIActivity.ActivityType] = [
        .copyToPasteboard, .addToReadingList, .assignToContact, .print, .saveToCameraRoll,
    ]

    static func present(_ text: String) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
            var top = scene.keyWindow?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        let sheet = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        sheet.excludedActivityTypes = excluded
        sheet.popoverPresentationController?.sourceView = top.view
        top.present(sheet, animated: true)
    }
}
