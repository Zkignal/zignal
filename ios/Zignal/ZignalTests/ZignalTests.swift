import CryptoKit
import Foundation
import Testing
import UIKit
import UserNotifications
@testable import Zignal

/// A profile store in a fresh temporary folder with its own device key, so tests never touch
/// the app's real data or the Keychain.
private func makeTempStore() throws -> ProfileStore {
    let dir = FileManager.default.temporaryDirectory
        .appending(path: "zignal-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let store = ProfileStore(directory: dir, deviceKeySource: .fixed(SymmetricKey(size: .bits256)))
    try store.prepare()
    return store
}

private func fileNames(_ store: ProfileStore) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: store.directory.path).sorted()
}

/// Device secrets under a throwaway Keychain service, removed afterwards, so tests never touch
/// the app's own Keychain items. Where there is a Secure Enclave, they use it. The P-256-only
/// seal (iOS 17 to 25) unless `postQuantum` is set.
private func withTestSecrets(useSecureEnclave: Bool = SecureEnclave.isAvailable,
                             postQuantum: Bool = false, failPostQuantum: Bool = false,
                             _ body: (DeviceSecrets) throws -> Void) throws {
    let secrets = DeviceSecrets(service: "zignal-tests-\(UUID().uuidString)",
                                useSecureEnclave: useSecureEnclave, postQuantum: postQuantum,
                                failPostQuantum: failPostQuantum)
    defer { try? secrets.removeAll() }
    try body(secrets)
}

@Suite(.serialized)
struct ClipboardTests {
    @Test @MainActor func copiedInviteReadsBackAsText() {
        withTestMark { _ in
            Clipboard.copy("zignal:test-invite")
            #expect(UIPasteboard.general.hasStrings)
            #expect(UIPasteboard.general.string == "zignal:test-invite")
        }
    }

    @Test @MainActor func lockingClearsWhileZignalsCopyMayStillBeThere() {
        withTestMark { _ in
            Clipboard.copy("zignal:test-invite")
            Clipboard.clearOurCopy()
            #expect(!UIPasteboard.general.hasStrings)
            // With no Zignal copy in its 60 seconds, something copied elsewhere stays.
            UIPasteboard.general.string = "copied elsewhere"
            Clipboard.clearOurCopy()
            #expect(UIPasteboard.general.string == "copied elsewhere")
            // Within them, the pasteboard is cleared even though its change count moved on: an
            // iPhone changes the count by itself while Zignal is in the background.
            Clipboard.copy("zignal:test-invite")
            UIPasteboard.general.string = "copied elsewhere"
            Clipboard.clearOurCopy()
            #expect(!UIPasteboard.general.hasStrings)
        }
    }

    /// Runs `body` with the pasteboard mark in a Keychain service of its own.
    @MainActor private func withTestMark(_ body: (String) throws -> Void) rethrows {
        let service = "zignal-tests-\(UUID().uuidString)"
        Clipboard.markService = service
        defer {
            try? Keychain.delete(.pasteboardMark, service: service)
            Clipboard.markService = Keychain.appService
            UIPasteboard.general.items = []
        }
        try body(service)
    }

    @Test @MainActor func theNextUnlockRemovesZignalsCopyEvenAfterTheAppWasEnded() throws {
        try withTestMark { (service: String) throws in
            Clipboard.copy("zignal:test-invite")
            #expect(try Keychain.read(.pasteboardMark, service: service) != nil)
            Clipboard.forgetInMemoryMark() // the app was ended in the background
            Clipboard.clearOurCopy()
            #expect(!UIPasteboard.general.hasStrings)
            #expect(try Keychain.read(.pasteboardMark, service: service) == nil)
            // Within the copy's 60 seconds the pasteboard is cleared, whatever its count says.
            Clipboard.copy("zignal:test-invite")
            UIPasteboard.general.string = "copied elsewhere"
            Clipboard.forgetInMemoryMark()
            Clipboard.clearOurCopy()
            #expect(!UIPasteboard.general.hasStrings)
        }
    }

    @Test @MainActor func theMarkHoldsOnlyACountAndATimeAndIgnoresAnExpiredCopy() throws {
        try withTestMark { service in
            Clipboard.copy("zignal:secret-text")
            let mark = String(decoding: try #require(try Keychain.read(.pasteboardMark, service: service)),
                              as: UTF8.self)
            #expect(!mark.contains("secret"))
            #expect(mark.split(separator: " ").count == 2)
            #expect(Clipboard.lifetime == 60)
            // A mark whose copy already expired is ignored: iOS removed that copy, and after a
            // restart the same count may belong to something else.
            let count = UIPasteboard.general.changeCount
            let expired = "\(count) \(Int(Date().timeIntervalSince1970) - 1)"
            try Keychain.write(Data(expired.utf8), to: .pasteboardMark, service: service)
            Clipboard.forgetInMemoryMark()
            Clipboard.clearOurCopy()
            #expect(UIPasteboard.general.string == "zignal:secret-text")
        }
    }

    @Test @MainActor func theShareSheetHasNoCopyAction() {
        #expect(ShareSheet.excluded.contains(.copyToPasteboard))
    }

    @Test func prepareErrorNamesTheMinimum() {
        let text = ZignalError.notEnoughToPrepare(minimum: 250_000).errorDescription ?? ""
        #expect(text.contains("0.0025 ZEC"))
    }
}

struct PinPolicyTests {
    @Test func rejectsShortAndNonDigitPins() {
        #expect(PinPolicy.problem("") == .tooShort)
        #expect(PinPolicy.problem("58391") == .tooShort)
        #expect(PinPolicy.problem("58a914") == .notDigits)
    }

    @Test(arguments: ["000000", "123456", "987654", "890123", "121212", "123123"])
    func rejectsGuessablePatterns(pin: String) {
        #expect(PinPolicy.problem(pin) == .tooSimple)
    }

    @Test func acceptsOrdinaryPins() {
        #expect(PinPolicy.problem("583914") == nil)
        #expect(PinPolicy.problem("2604719") == nil)
    }
}

struct AttemptLimiterTests {
    private static let second: UInt64 = 1_000_000_000

    @Test func freeAttemptsThenDoublingWait() {
        let now = 500 * Self.second
        func wait(_ failures: Int, after seconds: UInt64 = 0) -> TimeInterval {
            AttemptLimiter.waitTime(.init(failures: failures, uptime: now),
                                    now: now + seconds * Self.second)
        }
        #expect(wait(4) == 0)
        #expect(abs(wait(5) - 30) < 0.01)
        #expect(abs(wait(6) - 60) < 0.01)
        #expect(abs(wait(40) - 3600) < 0.01)
        #expect(abs(wait(5, after: 10) - 20) < 0.01)
        #expect(wait(5, after: 31) == 0)
    }

    /// The clock starts again after a restart, below the saved stamp: the wait starts over.
    @Test func aRestartStartsTheWaitOver() {
        let saved = AttemptLimiter.State(failures: 6, uptime: 9_000 * Self.second)
        let now = 20 * Self.second
        #expect(abs(AttemptLimiter.waitTime(saved, now: now) - 60) < 0.01)
        let restarted = AttemptLimiter.normalized(saved, now: now)
        #expect(restarted.failures == 6)
        #expect(restarted.uptime == now)
        #expect(abs(AttemptLimiter.waitTime(restarted, now: now + 50 * Self.second) - 10) < 0.01)
    }

    /// Older versions saved a date, which moving the clock forward could skip.
    @Test func stateSavedWithADateWaitsFromNow() throws {
        let old = Data(#"{"failures":7,"last":815000000}"#.utf8)
        let state = try JSONDecoder().decode(AttemptLimiter.State.self, from: old)
        #expect(state.failures == 7)
        #expect(state.uptime == nil)
        let now = 1_000 * Self.second
        #expect(abs(AttemptLimiter.waitTime(state, now: now) - 120) < 0.01)
        #expect(AttemptLimiter.normalized(state, now: now).uptime == now)
        #expect(AttemptLimiter.normalized(AttemptLimiter.State(), now: now).uptime == nil)
        // A counter saved by a build with a 4-hour refill also carries `refillFrom`: ignored.
        let refillBuild = Data(#"{"failures":6,"uptime":5000000000,"refillFrom":4000000000}"#.utf8)
        let kept = try JSONDecoder().decode(AttemptLimiter.State.self, from: refillBuild)
        #expect(kept == AttemptLimiter.State(failures: 6, uptime: 5 * Self.second))
    }

    /// Round 4's R4-1: four wrong PINs, then the duress PIN, again and again, never reached the
    /// wait, because every unlock reset the count. Now an unlock takes back only its own count.
    @Test func unlockingWithAnyPinEarnsNoTriesBack() {
        var state = AttemptLimiter.State()
        var now = 1_000 * Self.second
        func wrong() {
            state = AttemptLimiter.counted(state, now: now)
            now += Self.second
        }
        func unlock() {
            let before = state
            _ = AttemptLimiter.counted(before, now: now) // counted before the check...
            state = before // ...and taken back once the PIN opened a profile
            now += Self.second
        }
        for _ in 1...4 { wrong() }
        unlock()
        #expect(state.failures == 4)
        #expect(AttemptLimiter.waitTime(state, now: now) == 0)
        wrong()
        #expect(state.failures == 5)
        #expect(AttemptLimiter.waitTime(state, now: now) > 28)
        unlock()
        #expect(state.failures == 5)
    }

    /// After 2 hours on the boot clock with no wrong PIN, every free try is back. A wrong PIN
    /// before then starts the 2 hours over; a PIN that opens a profile changes nothing.
    @Test func twoQuietHoursBringEveryFreeTryBack() {
        let start = 1_000 * Self.second
        let hour = 3_600 * Self.second
        var state = AttemptLimiter.State()
        for i in 0..<7 { state = AttemptLimiter.counted(state, now: start + UInt64(i) * Self.second) }
        let last = start + 6 * Self.second
        #expect(state.failures == 7)
        #expect(state.uptime == last)
        #expect(AttemptLimiter.rested(state, now: last + 2 * hour - Self.second).failures == 7)
        #expect(AttemptLimiter.rested(state, now: last + 2 * hour) == AttemptLimiter.State())
        // A wrong PIN after the 2 hours is the first of 5 free ones again.
        let fresh = AttemptLimiter.counted(state, now: last + 3 * hour)
        #expect(fresh.failures == 1)
        #expect(AttemptLimiter.waitTime(fresh, now: last + 3 * hour) == 0)
        // A wrong PIN before the 2 hours are up adds to the count and starts them over.
        let again = AttemptLimiter.counted(state, now: last + hour)
        #expect(again.failures == 8)
        #expect(AttemptLimiter.rested(again, now: last + 2 * hour).failures == 8)
        #expect(AttemptLimiter.rested(again, now: last + 3 * hour).failures == 0)
    }

    /// A restart never gives a try back: the 2 hours start over, like the wait.
    @Test func aRestartGivesNoTriesBack() {
        let saved = AttemptLimiter.State(failures: 6, uptime: 9_000 * Self.second)
        let now = 20 * Self.second // the clock started again after a restart
        let hour = 3_600 * Self.second
        let restarted = AttemptLimiter.normalized(saved, now: now)
        #expect(AttemptLimiter.rested(restarted, now: now + 2 * hour - Self.second).failures == 6)
        #expect(AttemptLimiter.rested(restarted, now: now + 2 * hour).failures == 0)
        #expect(AttemptLimiter.counted(saved, now: now).failures == 7)
    }

    /// A counter that can't be read back counts as no free tries left, never as a fresh start.
    @Test func anUnreadableCounterLeavesNoFreeTries() {
        let now = 1_000 * Self.second
        let state = AttemptLimiter.unreadable(now: now)
        #expect(state.failures == AttemptLimiter.freeAttempts)
        #expect(abs(AttemptLimiter.waitTime(state, now: now) - 30) < 0.01)
        let next = AttemptLimiter.counted(state, now: now + 31 * Self.second)
        #expect(abs(AttemptLimiter.waitTime(next, now: now + 31 * Self.second) - 60) < 0.01)
    }

    @Test func waitMessageCountsDownInMinutesAndSeconds() {
        #expect(AppModel.waitMessage(27) == "Too many wrong PINs. Try again in 0:27.")
        #expect(AppModel.waitMessage(90.2) == "Too many wrong PINs. Try again in 1:31.")
        #expect(AppModel.restNote == "After 2 hours with no wrong PIN, the count starts over.")
        #expect(AppModel.waitMessage(3600) == "Too many wrong PINs. Try again in 60:00.")
    }
}

struct ProfileStoreTests {
    /// The first-launch clean-up removes what an earlier install left in the Keychain only when
    /// there is no profile file (`AppModel.start`): with one, the vault and the profiles stay.
    @Test func knowsWhetherAProfileFileExists() throws {
        let store = try makeTempStore()
        #expect(!store.hasProfileFiles())
        let keys = try ProfileKeyset(secret: secureRandom(32))
        try store.reset(with: [(ProfileSession.emptyData(keys: keys), keys)])
        #expect(store.hasProfileFiles())
        try store.removeAll()
        #expect(!store.hasProfileFiles())
        // A folder that isn't there yet, as on a first launch.
        let missing = ProfileStore(directory: store.directory.appending(path: "none", directoryHint: .isDirectory),
                                   deviceKeySource: .fixed(SymmetricKey(size: .bits256)))
        #expect(!missing.hasProfileFiles())
    }

    /// Each write makes a new file, so a fixed order would let file IDs show which profile
    /// was saved. The saved profile's file is not always written first.
    @Test func filesAreWrittenInARandomOrder() {
        let saved = URL(fileURLWithPath: "/tmp/saved")
        let other = URL(fileURLWithPath: "/tmp/other")
        var savedFirst = 0
        for _ in 0..<200 {
            let order = ProfileStore.writeOrder([saved: Data([1])], [other: Data([2])])
            #expect(Set(order.map { $0.0 }) == [saved, other])
            if order.first?.0 == saved { savedFirst += 1 }
        }
        // Each order has a 1 in 2^199 chance of never showing up by luck.
        #expect(savedFirst > 0 && savedFirst < 200)
    }

    @Test func garbageBlockIsRejected() throws {
        let key = SymmetricKey(size: .bits256)
        #expect(throws: ZignalError.self) { try ProfileStore.openBlock(Data(count: 8), key: key) }
        let random = try secureRandom(ProfileStore.minBucket)
        #expect(throws: (any Error).self) { try ProfileStore.openBlock(random, key: key) }
    }

    @Test func profilesAreSeparateAndLookAlike() throws {
        let store = try makeTempStore()
        let a = try ProfileKeyset(secret: secureRandom(32))
        let b = try ProfileKeyset(secret: secureRandom(32))
        try store.reset(with: [(ProfileData(inbox: Data([1, 2, 3])), a),
                               (ProfileData(inbox: Data([4, 5])), b)])

        #expect(try store.load(a)?.inbox == Data([1, 2, 3]))
        #expect(try store.load(b)?.inbox == Data([4, 5]))
        #expect(store.fileURL(for: a) != store.fileURL(for: b))
        #expect(try fileNames(store).count == 2)

        // Saving A re-seals B as well: B's bytes change, its content doesn't.
        let bBefore = try Data(contentsOf: store.fileURL(for: b))
        try store.save(ProfileData(inbox: Data(count: 3 * ProfileStore.minBucket)), a)
        let bAfter = try Data(contentsOf: store.fileURL(for: b))
        #expect(bBefore != bAfter)
        #expect(try store.load(b)?.inbox == Data([4, 5]))

        // Both files grew to the same size bucket and share timestamps.
        let fm = FileManager.default
        let attributes = try fileNames(store).map {
            try fm.attributesOfItem(atPath: store.directory.appending(path: $0).path)
        }
        let sizes = Set(attributes.map { $0[.size] as? Int })
        #expect(sizes.count == 1)
        let size = try #require(attributes.first?[.size] as? Int)
        #expect(size > 3 * ProfileStore.minBucket)
        #expect(Set(attributes.map { $0[.modificationDate] as? Date }).count == 1)
    }

    @Test func aLoneProfileGetsAFillerFile() throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        try store.save(ProfileData(inbox: Data([7])), keys)
        #expect(try fileNames(store).count == ProfileStore.minimumFiles)
        try store.save(ProfileData(inbox: Data([8])), keys)
        #expect(try fileNames(store).count == ProfileStore.minimumFiles)
        #expect(try store.load(keys)?.inbox == Data([8]))
    }

    @Test func tamperedFileIsRejected() throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        try store.save(ProfileData(inbox: Data([9])), keys)
        let url = store.fileURL(for: keys)
        var bytes = try Data(contentsOf: url)
        bytes[100] ^= 0x01
        try bytes.write(to: url)
        #expect(throws: ZignalError.self) { try store.load(keys) }
    }

    @Test func wrongDeviceKeyCantOpenFiles() throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        try store.save(ProfileData(inbox: Data([1])), keys)
        let otherDevice = ProfileStore(directory: store.directory,
                                       deviceKeySource: .fixed(SymmetricKey(size: .bits256)))
        #expect(throws: ZignalError.self) { try otherDevice.load(keys) }
    }

    @Test func oldProfileFilesStillDecode() throws {
        let old = Data(#"{"version":1,"inbox":"AQ==","contacts":[],"messages":[]}"#.utf8)
        let data = try JSONDecoder().decode(ProfileData.self, from: old)
        #expect(data.inbox == Data([1]))
        #expect(data.walletCreated == nil)
        #expect(data.recoveryPhraseShown == nil)
    }

    @Test func missingFileLoadsAsNil() throws {
        let store = try makeTempStore()
        #expect(try store.load(ProfileKeyset(secret: secureRandom(32))) == nil)
    }
}

struct DeviceSecretsTests {
    private static let vaultLabel = Data("zkw/app/sealed-vault/v1".utf8)

    @Test func sealedDataOpensOnlyWithItsKeyAndLabel() throws {
        let key = DeviceSecrets.SealKey.software(P256.KeyAgreement.PrivateKey())
        let secret = try secureRandom(3176)
        let sealed = try DeviceSecrets.seal(secret, to: key, label: Self.vaultLabel)
        #expect(sealed.count == 1 + 65 + 12 + secret.count + 16)
        #expect(try DeviceSecrets.open(sealed, with: key, label: Self.vaultLabel) == secret)
        // A fresh ephemeral key each time, so sealing again gives different bytes.
        #expect(try DeviceSecrets.seal(secret, to: key, label: Self.vaultLabel) != sealed)

        var tampered = sealed
        tampered[tampered.count - 1] ^= 0x01
        #expect(throws: DeviceSecrets.Unreadable.self) {
            try DeviceSecrets.open(tampered, with: key, label: Self.vaultLabel)
        }
        #expect(throws: DeviceSecrets.Unreadable.self) {
            try DeviceSecrets.open(sealed, with: key, label: Data("zkw/app/sealed-file-key/v1".utf8))
        }
        let otherKey = DeviceSecrets.SealKey.software(P256.KeyAgreement.PrivateKey())
        #expect(throws: DeviceSecrets.Unreadable.self) {
            try DeviceSecrets.open(sealed, with: otherKey, label: Self.vaultLabel)
        }
        #expect(throws: DeviceSecrets.Unreadable.self) {
            try DeviceSecrets.open(Data(sealed.prefix(90)), with: key, label: Self.vaultLabel)
        }
    }

    @Test func secretsAreStoredSealed() throws {
        try withTestSecrets { secrets in
            let vault = try Data("ZWV2".utf8) + secureRandom(3172)
            try secrets.write(vault, to: .vault)
            #expect(try secrets.read(.vault) == vault)
            let stored = try #require(try Keychain.read(.sealedVault, service: secrets.service))
            #expect(stored.range(of: vault.prefix(64)) == nil)
            #expect(try Keychain.read(.vault, service: secrets.service) == nil)
            #expect(try Keychain.read(.sealKey, service: secrets.service) != nil)
        }
    }

    @Test func plainItemsFromOlderVersionsMoveUnderTheSeal() throws {
        try withTestSecrets { secrets in
            let vault = try secureRandom(3176)
            let fileKey = try secureRandom(32)
            try Keychain.write(vault, to: .vault, service: secrets.service)
            try Keychain.write(fileKey, to: .fileKey, service: secrets.service)
            #expect(try secrets.read(.vault) == vault)
            #expect(try secrets.read(.fileKey) == fileKey)
            #expect(try Keychain.read(.vault, service: secrets.service) == nil)
            #expect(try Keychain.read(.fileKey, service: secrets.service) == nil)
            #expect(try Keychain.read(.sealedVault, service: secrets.service) != nil)
            #expect(try Keychain.read(.sealedFileKey, service: secrets.service) != nil)
            #expect(try secrets.read(.vault) == vault)
            #expect(try secrets.read(.fileKey) == fileKey)
        }
    }

    @Test func aMoveCutShortIsFinishedNextTime() throws {
        try withTestSecrets { secrets in
            // Cut short after the sealed copy was written: both copies are there.
            let vault = try secureRandom(3176)
            try secrets.write(vault, to: .vault)
            try Keychain.write(vault, to: .vault, service: secrets.service)
            #expect(try secrets.read(.vault) == vault)
            #expect(try Keychain.read(.vault, service: secrets.service) == nil)

            // Cut short before the sealed copy could be checked: it doesn't open.
            let fileKey = try secureRandom(32)
            try Keychain.write(fileKey, to: .fileKey, service: secrets.service)
            try Keychain.write(try secureRandom(128), to: .sealedFileKey, service: secrets.service)
            #expect(try secrets.read(.fileKey) == fileKey)
            #expect(try Keychain.read(.fileKey, service: secrets.service) == nil)
            #expect(try secrets.read(.fileKey) == fileKey)
        }
    }

    /// After a panic wipe the sealed vault is the newer one; a plain copy from before must never
    /// come back.
    @Test func theSealedCopyWinsOverAStalePlainOne() throws {
        try withTestSecrets { secrets in
            let before = try secureRandom(3176)
            let wiped = try secureRandom(3176)
            try secrets.write(wiped, to: .vault)
            try Keychain.write(before, to: .vault, service: secrets.service)
            #expect(try secrets.read(.vault) == wiped)
            #expect(try Keychain.read(.vault, service: secrets.service) == nil)
        }
    }

    @Test func aSealedItemThatDoesntOpenIsDamaged() throws {
        try withTestSecrets { secrets in
            try secrets.write(try secureRandom(32), to: .fileKey)
            try Keychain.write(try secureRandom(3269), to: .sealedVault, service: secrets.service)
            #expect(throws: ZignalError.self) { try secrets.read(.vault) }
        }
    }

    /// A new key would strand the vault, so writing refuses and reading reports damage.
    @Test func noNewKeyWhileSomethingIsSealed() throws {
        try withTestSecrets { secrets in
            try secrets.write(try secureRandom(3176), to: .vault)
            try Keychain.delete(.sealKey, service: secrets.service)
            #expect(throws: ZignalError.self) { try secrets.write(try secureRandom(32), to: .fileKey) }
            #expect(throws: ZignalError.self) { try secrets.read(.vault) }
            #expect(try Keychain.read(.sealKey, service: secrets.service) == nil)
        }
    }

    @Test func theKeyComesFromTheSecureEnclaveWhenThereIsOne() throws {
        try withTestSecrets(useSecureEnclave: false) { secrets in
            try secrets.write(Data([1, 2, 3]), to: .fileKey)
            #expect(try secrets.read(.fileKey) == Data([1, 2, 3]))
            #expect(try Keychain.read(.sealKey, service: secrets.service)?.first == 2)
        }
        guard SecureEnclave.isAvailable else { return }
        try withTestSecrets(useSecureEnclave: true) { secrets in
            try secrets.write(Data([1, 2, 3]), to: .fileKey)
            #expect(try secrets.read(.fileKey) == Data([1, 2, 3]))
            #expect(try Keychain.read(.sealKey, service: secrets.service)?.first == 1)
        }
    }

    /// Every unlock writes the vault again. Each write seals it afresh, so the stored bytes
    /// change every time and don't single out the unlock that ran a panic wipe.
    @Test func writingTheSameVaultAgainChangesItsStoredBytes() throws {
        try withTestSecrets { secrets in
            let vault = try secureRandom(3176)
            try secrets.write(vault, to: .vault)
            let first = try #require(try Keychain.read(.sealedVault, service: secrets.service))
            try secrets.write(vault, to: .vault)
            let second = try #require(try Keychain.read(.sealedVault, service: secrets.service))
            #expect(first != second)
            #expect(try secrets.read(.vault) == vault)
        }
    }

    @Test func removeAllLeavesNothingBehind() throws {
        try withTestSecrets { secrets in
            try secrets.write(try secureRandom(3176), to: .vault)
            try secrets.write(try secureRandom(32), to: .fileKey)
            try Keychain.write(Data([1]), to: .vault, service: secrets.service)
            try secrets.removeAll()
            for item in [Keychain.Item.vault, .fileKey, .sealKey, .sealedVault, .sealedFileKey] {
                #expect(try Keychain.read(item, service: secrets.service) == nil)
            }
            #expect(try secrets.read(.vault) == nil)
        }
    }

    @Test func profileFilesUseASealedDeviceKey() throws {
        try withTestSecrets { secrets in
            let dir = FileManager.default.temporaryDirectory
                .appending(path: "zignal-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = ProfileStore(directory: dir, deviceKeySource: .keychain(secrets))
            try store.prepare()
            let keys = try ProfileKeyset(secret: secureRandom(32))
            try store.save(ProfileData(inbox: Data([5])), keys)
            #expect(try store.load(keys)?.inbox == Data([5]))
            #expect(try Keychain.read(.fileKey, service: secrets.service) == nil)
            #expect(try Keychain.read(.sealedFileKey, service: secrets.service) != nil)
        }
    }
}

/// The post-quantum seal (iOS 26 and later). Each test returns early on an earlier iOS.
struct PostQuantumSealTests {
    private static let vaultLabel = Data("zkw/app/sealed-vault/v1".utf8)

    @Test func sealedDataOpensOnlyWithBothKeysAndItsLabel() throws {
        guard #available(iOS 26.0, *) else { return }
        let classic = P256.KeyAgreement.PrivateKey()
        let kem = try MLKEM1024.PrivateKey()
        let key = DeviceSecrets.PQSealKey.software(classic, kem)
        let secret = try secureRandom(3176)
        let sealed = try DeviceSecrets.sealPQ(secret, to: key, label: Self.vaultLabel)
        #expect(sealed.count == 1 + 65 + 1568 + 12 + secret.count + 16)
        #expect(sealed.first == 2)
        #expect(try DeviceSecrets.openPQ(sealed, with: key, label: Self.vaultLabel) == secret)
        #expect(try DeviceSecrets.sealPQ(secret, to: key, label: Self.vaultLabel) != sealed)

        // A change anywhere: the P-256 key, the ML-KEM-1024 ciphertext (first and last byte),
        // the encrypted secret, the tag.
        for index in [1, 65, 66, 66 + 1567, 66 + 1568 + 12, sealed.count - 1] {
            var tampered = sealed
            tampered[index] ^= 0x01
            #expect(throws: (any Error).self) {
                try DeviceSecrets.openPQ(tampered, with: key, label: Self.vaultLabel)
            }
        }
        #expect(throws: DeviceSecrets.Unreadable.self) {
            try DeviceSecrets.openPQ(sealed, with: key, label: Data("zkw/app/sealed-file-key/v1".utf8))
        }
        // Either key alone is not enough.
        let otherClassic = DeviceSecrets.PQSealKey.software(P256.KeyAgreement.PrivateKey(), kem)
        let otherKem = DeviceSecrets.PQSealKey.software(classic, try MLKEM1024.PrivateKey())
        for wrong in [otherClassic, otherKem] {
            #expect(throws: DeviceSecrets.Unreadable.self) {
                try DeviceSecrets.openPQ(sealed, with: wrong, label: Self.vaultLabel)
            }
        }
        #expect(throws: DeviceSecrets.Unreadable.self) {
            try DeviceSecrets.openPQ(Data(sealed.prefix(1 + 65 + 1568 + 20)), with: key, label: Self.vaultLabel)
        }
        // A format 1 item is not opened as format 2.
        let older = try DeviceSecrets.seal(secret, to: .software(classic), label: Self.vaultLabel)
        #expect(throws: DeviceSecrets.Unreadable.self) {
            try DeviceSecrets.openPQ(older, with: key, label: Self.vaultLabel)
        }
    }

    @Test func newSecretsAreSealedPostQuantum() throws {
        guard #available(iOS 26.0, *) else { return }
        try withTestSecrets(postQuantum: true) { secrets in
            let vault = try secureRandom(3176)
            let fileKey = try secureRandom(32)
            try secrets.write(vault, to: .vault)
            try secrets.write(fileKey, to: .fileKey)
            #expect(try secrets.read(.vault) == vault)
            #expect(try secrets.read(.fileKey) == fileKey)
            let stored = try #require(try Keychain.read(.pqSealedVault, service: secrets.service))
            #expect(stored.first == 2)
            #expect(stored.range(of: vault.prefix(64)) == nil)
            for item in [Keychain.Item.vault, .fileKey, .sealedVault, .sealedFileKey, .sealKey] {
                #expect(try Keychain.read(item, service: secrets.service) == nil)
            }
            #expect(try Keychain.read(.pqSealKey, service: secrets.service) != nil)
            #expect(secrets.sealStatus() == .postQuantum)
        }
    }

    /// An install from before (P-256 seal, and plain items from before the seal) moves at the
    /// next read, and the P-256-only key goes once nothing uses it.
    @Test func olderSealsMoveToThePostQuantumSeal() throws {
        guard #available(iOS 26.0, *) else { return }
        let service = "zignal-tests-\(UUID().uuidString)"
        let before = DeviceSecrets(service: service, postQuantum: false)
        let after = DeviceSecrets(service: service, postQuantum: true)
        defer { try? after.removeAll() }
        let vault = try secureRandom(3176)
        let fileKey = try secureRandom(32)
        try before.write(vault, to: .vault)
        try Keychain.write(fileKey, to: .fileKey, service: service) // from before the seal
        #expect(after.sealStatus() == .classic)

        #expect(try after.read(.vault) == vault)
        #expect(try Keychain.read(.sealedVault, service: service) == nil)
        #expect(try Keychain.read(.pqSealedVault, service: service) != nil)
        #expect(try Keychain.read(.sealKey, service: service) == nil) // nothing sealed under it now
        #expect(try after.read(.fileKey) == fileKey)
        #expect(try Keychain.read(.fileKey, service: service) == nil)
        #expect(try Keychain.read(.pqSealedFileKey, service: service) != nil)
        #expect(after.sealStatus() == .postQuantum)
        #expect(try after.read(.vault) == vault)
        #expect(try after.read(.fileKey) == fileKey)
    }

    /// A post-quantum copy that nothing can open (here: no key for it exists) next to a P-256
    /// copy that opens. The P-256 copy is the real one; the leftover must not keep the phone on
    /// the P-256 seal for good.
    @Test func aLeftoverPostQuantumCopyDoesntBlockTheMove() throws {
        guard #available(iOS 26.0, *) else { return }
        let service = "zignal-tests-\(UUID().uuidString)"
        let before = DeviceSecrets(service: service, postQuantum: false)
        let after = DeviceSecrets(service: service, postQuantum: true)
        defer { try? after.removeAll() }
        let vault = try secureRandom(3176)
        try before.write(vault, to: .vault)
        try Keychain.write(try secureRandom(1700), to: .pqSealedVault, service: service)
        #expect(try Keychain.read(.pqSealKey, service: service) == nil)

        #expect(try after.read(.vault) == vault)
        // The leftover went, a key was made and the vault moved under it.
        #expect(try Keychain.read(.sealedVault, service: service) == nil)
        #expect(try Keychain.read(.pqSealKey, service: service) != nil)
        #expect(after.sealStatus() == .postQuantum)
        #expect(try after.read(.vault) == vault)
    }

    @Test func theP256KeyStaysWhileSomethingStillUsesIt() throws {
        guard #available(iOS 26.0, *) else { return }
        let service = "zignal-tests-\(UUID().uuidString)"
        let before = DeviceSecrets(service: service, postQuantum: false)
        let after = DeviceSecrets(service: service, postQuantum: true)
        defer { try? after.removeAll() }
        let fileKey = try secureRandom(32)
        try before.write(try secureRandom(3176), to: .vault)
        try before.write(fileKey, to: .fileKey)
        try after.write(try secureRandom(3176), to: .vault)
        #expect(try Keychain.read(.sealKey, service: service) != nil)
        #expect(after.sealStatus() == .classic)
        #expect(try after.read(.fileKey) == fileKey)
        #expect(try Keychain.read(.sealKey, service: service) == nil)
    }

    /// Where the post-quantum seal can't be made, the P-256 seal keeps working, and no
    /// post-quantum copy is left that could be read instead.
    @Test func aPhoneWhereThePostQuantumSealFailsKeepsP256() throws {
        guard #available(iOS 26.0, *) else { return }
        let service = "zignal-tests-\(UUID().uuidString)"
        let working = DeviceSecrets(service: service, postQuantum: true)
        let failing = DeviceSecrets(service: service, postQuantum: true, failPostQuantum: true)
        defer { try? working.removeAll() }
        let first = try secureRandom(3176)
        let second = try secureRandom(3176)
        try working.write(first, to: .vault)
        try failing.write(second, to: .vault) // falls back
        #expect(try Keychain.read(.pqSealedVault, service: service) == nil)
        #expect(try Keychain.read(.sealedVault, service: service) != nil)
        #expect(try failing.read(.vault) == second)
        #expect(failing.sealStatus() == .classic)
        // Tried again later, and it works then.
        #expect(try working.read(.vault) == second)
        #expect(try Keychain.read(.sealedVault, service: service) == nil)
        #expect(working.sealStatus() == .postQuantum)
    }

    @Test func aMoveCutShortIsFinishedNextTime() throws {
        guard #available(iOS 26.0, *) else { return }
        let service = "zignal-tests-\(UUID().uuidString)"
        let before = DeviceSecrets(service: service, postQuantum: false)
        let after = DeviceSecrets(service: service, postQuantum: true)
        defer { try? after.removeAll() }
        let vault = try secureRandom(3176)
        let fileKey = try secureRandom(32)
        try before.write(vault, to: .vault)
        try before.write(fileKey, to: .fileKey) // keeps the P-256 key in use below
        let older = try #require(try Keychain.read(.sealedVault, service: service))

        // Cut short after the new copy was written: both copies are there.
        #expect(try after.read(.vault) == vault)
        try Keychain.write(older, to: .sealedVault, service: service)
        #expect(try after.read(.vault) == vault)
        #expect(try Keychain.read(.sealedVault, service: service) == nil)

        // Cut short before the new copy could be checked: it doesn't open.
        try Keychain.write(try secureRandom(1700), to: .pqSealedFileKey, service: service)
        #expect(try after.read(.fileKey) == fileKey)
        #expect(try after.read(.fileKey) == fileKey)
        #expect(try Keychain.read(.sealedFileKey, service: service) == nil)
        #expect(after.sealStatus() == .postQuantum)
    }

    /// After a panic wipe the newest vault must win; an older copy from before must never come back.
    @Test func theNewestCopyWinsOverStaleOnes() throws {
        guard #available(iOS 26.0, *) else { return }
        let service = "zignal-tests-\(UUID().uuidString)"
        let before = DeviceSecrets(service: service, postQuantum: false)
        let after = DeviceSecrets(service: service, postQuantum: true)
        defer { try? after.removeAll() }
        let stale = try secureRandom(3176)
        let wiped = try secureRandom(3176)
        try before.write(stale, to: .vault)
        let staleSealed = try #require(try Keychain.read(.sealedVault, service: service))
        try before.write(try secureRandom(32), to: .fileKey)
        try after.write(wiped, to: .vault)
        try Keychain.write(staleSealed, to: .sealedVault, service: service)
        try Keychain.write(stale, to: .vault, service: service)
        #expect(try after.read(.vault) == wiped)
        #expect(try Keychain.read(.sealedVault, service: service) == nil)
        #expect(try Keychain.read(.vault, service: service) == nil)
    }

    @Test func aPostQuantumItemThatDoesntOpenIsDamaged() throws {
        guard #available(iOS 26.0, *) else { return }
        try withTestSecrets(postQuantum: true) { secrets in
            try secrets.write(try secureRandom(32), to: .fileKey)
            try Keychain.write(try secureRandom(1700), to: .pqSealedVault, service: secrets.service)
            #expect(throws: ZignalError.self) { try secrets.read(.vault) }
        }
    }

    @Test func noNewPostQuantumKeyWhileSomethingIsSealedUnderIt() throws {
        guard #available(iOS 26.0, *) else { return }
        try withTestSecrets(postQuantum: true) { secrets in
            let vault = try secureRandom(3176)
            try secrets.write(vault, to: .vault)
            try Keychain.delete(.pqSealKey, service: secrets.service)
            #expect(throws: ZignalError.self) { try secrets.read(.vault) }
            #expect(try Keychain.read(.pqSealKey, service: secrets.service) == nil)
        }
    }

    @Test func theKeysComeFromTheSecureEnclaveWhenThereIsOne() throws {
        guard #available(iOS 26.0, *) else { return }
        try withTestSecrets(useSecureEnclave: false, postQuantum: true) { secrets in
            try secrets.write(Data([1, 2, 3]), to: .fileKey)
            #expect(try secrets.read(.fileKey) == Data([1, 2, 3]))
            #expect(try Keychain.read(.pqSealKey, service: secrets.service)?.first == 4)
        }
        guard SecureEnclave.isAvailable else { return }
        try withTestSecrets(useSecureEnclave: true, postQuantum: true) { secrets in
            try secrets.write(Data([1, 2, 3]), to: .fileKey)
            #expect(try secrets.read(.fileKey) == Data([1, 2, 3]))
            #expect(try Keychain.read(.pqSealKey, service: secrets.service)?.first == 3)
        }
    }

    @Test func removeAllLeavesNothingBehind() throws {
        guard #available(iOS 26.0, *) else { return }
        try withTestSecrets(postQuantum: true) { secrets in
            try secrets.write(try secureRandom(3176), to: .vault)
            try secrets.write(try secureRandom(32), to: .fileKey)
            try secrets.removeAll()
            for item in Keychain.Item.allCases where item != .attempts && item != .pasteboardMark {
                #expect(try Keychain.read(item, service: secrets.service) == nil)
            }
            #expect(try secrets.read(.vault) == nil)
        }
    }

    @Test func earlierIOSStaysOnP256() throws {
        try withTestSecrets(postQuantum: false) { secrets in
            try secrets.write(try secureRandom(3176), to: .vault)
            #expect(try Keychain.read(.pqSealedVault, service: secrets.service) == nil)
            #expect(try Keychain.read(.sealedVault, service: secrets.service) != nil)
            #expect(secrets.sealStatus() == .classicNeedsNewerIOS)
        }
    }
}

struct RecoveryPhraseTests {
    @Test func phraseRestoresTheSameProfile() throws {
        let secret = try secureRandom(32)
        let phrase = try recoveryPhrase(profileSecret: secret)
        #expect(phrase.split(separator: " ").count == 24)
        let restored = try profileSecretFromPhrase(phrase: "  " + phrase.uppercased() + "\n")
        #expect(restored == secret)
        let original = try ProfileKeyset(secret: secret)
        let again = try ProfileKeyset(secret: restored)
        #expect(original.identitySeed == again.identitySeed)
        #expect(original.stateKey == again.stateKey)
        #expect(try walletSeed(profileSecret: secret).count == 64)
        #expect(try walletSeed(profileSecret: restored) == walletSeed(profileSecret: secret))
    }

    @Test func invalidPhrasesAreRejected() {
        #expect(throws: (any Error).self) { try profileSecretFromPhrase(phrase: "abandon abandon") }
        #expect(throws: (any Error).self) {
            try profileSecretFromPhrase(phrase: String(repeating: "zignal ", count: 24))
        }
    }

    /// Runs Argon2id (64 MiB) four times.
    @Test func vaultKeepsARestoredSecret() throws {
        let secret = try secureRandom(32)
        let created = try VaultOps.create(realPin: "583914", duressPin: "260471",
                                          panicPin: "731946", restoredSecret: secret)
        #expect(created.realSecret == secret)
        #expect(created.decoySecret != secret)
        #expect(try VaultOps.unlock(vault: created.vault, pin: "583914").secret == secret)
        #expect(throws: ZignalError.self) {
            try VaultOps.create(realPin: "583914", duressPin: "260471",
                                panicPin: "731946", restoredSecret: Data(count: 16))
        }
    }

    /// A phrase can be restored as the decoy profile instead: the duress PIN opens it, and the
    /// real profile is new.
    @Test func aRestoredSecretCanBecomeTheDecoyProfile() throws {
        let secret = try secureRandom(32)
        let created = try VaultOps.create(realPin: "583914", duressPin: "260471",
                                          panicPin: "731946", restoredDecoySecret: secret)
        #expect(created.decoySecret == secret)
        #expect(created.realSecret != secret)
        #expect(try VaultOps.unlock(vault: created.vault, pin: "260471").secret == secret)
        #expect(try VaultOps.unlock(vault: created.vault, pin: "583914").secret == created.realSecret)
    }

    /// Both profiles can be restored at once, each from its own phrase. One phrase for both is
    /// refused: it would make the real profile and the decoy the same profile.
    @Test func bothProfilesCanBeRestoredFromTheirOwnPhrases() throws {
        let real = try secureRandom(32)
        let decoy = try secureRandom(32)
        let created = try VaultOps.create(realPin: "583914", duressPin: "260471",
                                          panicPin: "731946", restoredSecret: real,
                                          restoredDecoySecret: decoy)
        #expect(created.realSecret == real)
        #expect(created.decoySecret == decoy)
        #expect(try VaultOps.unlock(vault: created.vault, pin: "583914").secret == real)
        #expect(try VaultOps.unlock(vault: created.vault, pin: "260471").secret == decoy)
        #expect(throws: ZignalError.self) {
            try VaultOps.create(realPin: "583914", duressPin: "260471",
                                panicPin: "731946", restoredSecret: real,
                                restoredDecoySecret: real)
        }
    }
}

/// Runs Argon2id (64 MiB) several times, so these take a few seconds.
struct VaultTests {
    @Test func unlockDuressPanicAndWrongPin() throws {
        let created = try VaultOps.create(realPin: "583914", duressPin: "260471", panicPin: "731946")
        #expect(try VaultOps.unlock(vault: created.vault, pin: "583914").secret == created.realSecret)
        #expect(try VaultOps.unlock(vault: created.vault, pin: "260471").secret == created.decoySecret)
        #expect(try VaultOps.unlock(vault: created.vault, pin: "731946").secret == created.decoySecret)
        #expect(try VaultOps.unlock(vault: created.vault, pin: "000000").secret == nil)
        #expect(created.realSecret != created.decoySecret)
        #expect(throws: (any Error).self) {
            try VaultOps.create(realPin: "583914", duressPin: "260471", panicPin: "583914")
        }
    }

    @Test func duressPinNeverErasesAnything() throws {
        let created = try VaultOps.create(realPin: "583914", duressPin: "260471", panicPin: "731946")
        let duress = try VaultOps.unlock(vault: created.vault, pin: "260471")
        #expect(duress.secret == created.decoySecret)
        #expect(duress.vault == created.vault)
    }

    @Test func panicPinSilentlyErasesRealProfile() throws {
        let created = try VaultOps.create(realPin: "583914", duressPin: "260471", panicPin: "731946")
        let panic = try VaultOps.unlock(vault: created.vault, pin: "731946")
        #expect(panic.secret == created.decoySecret)
        #expect(panic.vault != created.vault)
        #expect(panic.vault.count == created.vault.count)
        #expect(try VaultOps.unlock(vault: panic.vault, pin: "583914").secret == nil)
        #expect(try VaultOps.unlock(vault: panic.vault, pin: "260471").secret == created.decoySecret)
        #expect(try VaultOps.unlock(vault: panic.vault, pin: "731946").secret == created.decoySecret)
    }

    /// The panic PIN opens the decoy too, but never shows its recovery phrase, so someone in the
    /// decoy can't find the panic PIN there without setting it off.
    @Test func thePanicPinNeverShowsARecoveryPhrase() throws {
        let created = try VaultOps.create(realPin: "583914", duressPin: "260471", panicPin: "731946")
        let real = try VaultOps.unlock(vault: created.vault, pin: "583914")
        let duress = try VaultOps.unlock(vault: created.vault, pin: "260471")
        let panic = try VaultOps.unlock(vault: created.vault, pin: "731946")
        #expect(PhraseCheck.secret(real, stored: created.vault) == created.realSecret)
        #expect(PhraseCheck.secret(duress, stored: created.vault) == created.decoySecret)
        #expect(panic.secret == created.decoySecret)
        #expect(PhraseCheck.secret(panic, stored: created.vault) == nil)
        // After a panic wipe, the same holds.
        let again = try VaultOps.unlock(vault: panic.vault, pin: "731946")
        #expect(PhraseCheck.secret(again, stored: panic.vault) == nil)
        let wrong = try VaultOps.unlock(vault: created.vault, pin: "000000")
        #expect(PhraseCheck.secret(wrong, stored: created.vault) == nil)
    }
}

@MainActor
struct ProfileSessionTests {
    @Test func demoChatRoundTripSurvivesRestart() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        try store.reset(with: [(ProfileSession.emptyData(keys: keys), keys)])

        let session = try await ProfileSession.open(keys: keys, store: store)
        session.demoReplyDelay = .zero
        await session.startDemoChat()
        let demo = try #require(session.contacts.first)
        #expect(demo.isDemo)
        #expect(session.messages(with: demo.id).count == 2)

        await session.send("second message", to: demo.id)
        #expect(session.messages(with: demo.id).count == 4)
        #expect(session.messages(with: demo.id).last?.text.contains("second message") == true)
        #expect(session.errorText == nil)

        // Reopen from disk: history is intact and both ratchets carry on.
        let reopened = try await ProfileSession.open(keys: keys, store: store)
        reopened.demoReplyDelay = .zero
        #expect(reopened.messages.count == 4)
        await reopened.send("after restart", to: demo.id)
        #expect(reopened.messages(with: demo.id).count == 6)
        #expect(reopened.errorText == nil)
    }

    @Test func realAndDecoyProfilesDontShareAnything() async throws {
        let store = try makeTempStore()
        let real = try ProfileKeyset(secret: secureRandom(32))
        let decoy = try ProfileKeyset(secret: secureRandom(32))
        try store.reset(with: [(ProfileSession.emptyData(keys: real), real),
                               (ProfileSession.emptyData(keys: decoy), decoy)])

        let session = try await ProfileSession.open(keys: real, store: store)
        session.demoReplyDelay = .zero
        await session.startDemoChat()
        #expect(session.contacts.count == 1)

        let other = try await ProfileSession.open(keys: decoy, store: store)
        #expect(other.contacts.isEmpty)
        #expect(other.messages.isEmpty)
    }

    @Test func walletDateAndBackupFlagPersist() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        try store.reset(with: [(ProfileSession.emptyData(keys: keys, walletCreated: created), keys)])

        let session = try await ProfileSession.open(keys: keys, store: store)
        #expect(session.walletCreated == created)
        #expect(!session.recoveryPhraseShown)
        #expect(session.belongs(to: keys))
        #expect(!session.belongs(to: try ProfileKeyset(secret: secureRandom(32))))

        session.markRecoveryPhraseShown()
        let reopened = try await ProfileSession.open(keys: keys, store: store)
        #expect(reopened.recoveryPhraseShown)
        #expect(reopened.walletCreated == created)
    }

    @Test func closedSessionNeverSavesAgain() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let session = try await ProfileSession.open(keys: keys, store: store)
        session.demoReplyDelay = .zero
        await session.startDemoChat()
        let demo = try #require(session.contacts.first)
        let before = try store.load(keys)

        session.close()
        await session.send("after lock", to: demo.id)
        #expect(try store.load(keys) == before)
    }

    @Test func lockDuringDeliveryDropsTheReply() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let session = try await ProfileSession.open(keys: keys, store: store)
        session.demoReplyDelay = .zero
        await session.startDemoChat()
        let demo = try #require(session.contacts.first)

        session.demoReplyDelay = .milliseconds(300)
        let sending = Task { await session.send("x", to: demo.id) }
        try await Task.sleep(for: .milliseconds(100))
        session.close()
        await sending.value
        // Our message was saved before delivery; the reply after the lock was not.
        #expect(try store.load(keys)?.messages.count == 3)
    }

    @Test func oversizedMessageIsRefused() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let session = try await ProfileSession.open(keys: keys, store: store)
        session.demoReplyDelay = .zero
        await session.startDemoChat()
        let demo = try #require(session.contacts.first)
        await session.send(String(repeating: "x", count: ProfileSession.maxTextBytes + 1), to: demo.id)
        #expect(session.errorText != nil)
        #expect(session.messages(with: demo.id).count == 2)
    }

    @Test func longMessageUsesSeveralMemos() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let session = try await ProfileSession.open(keys: keys, store: store)
        session.demoReplyDelay = .zero
        await session.startDemoChat()
        let demo = try #require(session.contacts.first)
        await session.send(String(repeating: "y", count: ProfileSession.maxTextBytes), to: demo.id)
        #expect(session.errorText == nil)
        let sent = try #require(session.messages(with: demo.id).last(where: { $0.outgoing }))
        #expect(sent.memoCount > 1)
        #expect(sent.memoCount <= 15)
    }

    @Test func demoContactWithoutStateIsRemovedOnOpen() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let session = try await ProfileSession.open(keys: keys, store: store)
        session.demoReplyDelay = .zero
        await session.startDemoChat()
        session.close()

        // Simulate a crash that lost the demo contact's state.
        var saved = try #require(try store.load(keys))
        saved.demoContact = nil
        try store.save(saved, keys)

        let reopened = try await ProfileSession.open(keys: keys, store: store)
        #expect(reopened.contacts.isEmpty)
        #expect(reopened.messages.isEmpty)
        #expect(try store.load(keys)?.contacts.isEmpty == true)
    }
}

/// Times each step of unlocking with the app's real Argon2id settings. The numbers are
/// printed to the test log (Report navigator, Cmd+9, latest test run, search "TIMING"), so a
/// slow step can be found without adding any logging to the app. Other tests (also running
/// Argon2id) run at the same time, so the numbers are an upper bound. The limits are generous:
/// they catch a step that has become far slower, not small differences between machines.
@MainActor
struct UnlockTimingTests {
    @Test func unlockStepsStayFast() async throws {
        let clock = ContinuousClock()

        var start = clock.now
        let created = try VaultOps.create(realPin: "58391402", duressPin: "26047118",
                                          panicPin: "73194652")
        let createTime = start.duration(to: clock.now)

        start = clock.now
        let opened = try VaultOps.unlock(vault: created.vault, pin: "58391402")
        let unlockTime = start.duration(to: clock.now)
        let secret = try #require(opened.secret)

        // A profile with some history, next to the other profile's file.
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secret)
        let decoy = try ProfileKeyset(secret: created.decoySecret)
        try store.reset(with: [(ProfileSession.emptyData(keys: keys), keys),
                               (ProfileSession.emptyData(keys: decoy), decoy)])
        let first = try await ProfileSession.open(keys: keys, store: store)
        first.demoReplyDelay = .zero
        await first.startDemoChat()
        let demo = try #require(first.contacts.first)
        for i in 1...10 { await first.send("message \(i)", to: demo.id) }
        first.close()

        start = clock.now
        let session = try await ProfileSession.open(keys: keys, store: store)
        let openTime = start.duration(to: clock.now)
        #expect(session.messages.count == 22)

        print("TIMING set up all three PINs (Argon2id x3): \(ms(createTime)) ms")
        print("TIMING check one PIN (Argon2id x1): \(ms(unlockTime)) ms")
        print("TIMING open profile (decrypt, restore, re-seal all files): \(ms(openTime)) ms")
        #expect(unlockTime < .seconds(3), "Checking one PIN took \(ms(unlockTime)) ms")
        #expect(openTime < .seconds(1), "Opening the profile took \(ms(openTime)) ms")
    }

    private func ms(_ duration: Duration) -> Int {
        let (seconds, attoseconds) = duration.components
        return Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000)
    }
}

// MARK: - Wallet support (Block 4)

/// A made-up mainnet unified address of realistic length (an Orchard-only address is 106
/// characters). Only its characters matter here; it is never sent anywhere.
private let sampleAddress = "u1" + String(repeating: "qpzry9x8gf2tvdw0s3jn54khce6mua7l", count: 4).prefix(104)

struct PaymentRequestTests {
    @Test func memosBecomeZeroValuePaymentsInOneRequest() throws {
        let first = Data([0xFF]) + Data(repeating: 0xA5, count: 511)
        let second = Data([0xFF]) + Data(repeating: 0x00, count: 511)
        let uri = PaymentRequest.memos([first, second], to: sampleAddress)
        #expect(uri == "zcash:?address=\(sampleAddress)&amount=0&memo=\(Base64URL.encode(first))"
            + "&address.1=\(sampleAddress)&amount.1=0&memo.1=\(Base64URL.encode(second))")
        #expect(Base64URL.decode(Base64URL.encode(first)) == first)
    }

    @Test func splitPaymentsUseIndexedParameters() {
        #expect(PaymentRequest.payments([20_000, 20_000], to: sampleAddress)
            == "zcash:?address=\(sampleAddress)&amount=0.0002&address.1=\(sampleAddress)&amount.1=0.0002")
    }

    @Test func acceptsOnlyPlainShieldedAddresses() {
        #expect(PaymentRequest.isShieldedAddress(sampleAddress))
        // Anything that could add or change request parameters, or isn't a unified address.
        #expect(!PaymentRequest.isShieldedAddress(sampleAddress + "&amount=5"))
        #expect(!PaymentRequest.isShieldedAddress(sampleAddress + "?memo=x"))
        #expect(!PaymentRequest.isShieldedAddress(sampleAddress + "%26amount%3D5"))
        #expect(!PaymentRequest.isShieldedAddress(sampleAddress + " "))
        #expect(!PaymentRequest.isShieldedAddress(sampleAddress.uppercased()))
        #expect(!PaymentRequest.isShieldedAddress("t1" + sampleAddress.dropFirst(2)))
        #expect(!PaymentRequest.isShieldedAddress("zs1" + sampleAddress.dropFirst(2)))
        #expect(!PaymentRequest.isShieldedAddress("utest1" + sampleAddress.dropFirst(2)))
        #expect(!PaymentRequest.isShieldedAddress("u1qpzry9"))
        #expect(!PaymentRequest.isShieldedAddress(""))
        // "b", "i", "o" and "1" are not bech32 data characters.
        #expect(!PaymentRequest.isShieldedAddress(sampleAddress.dropLast() + "b"))
    }

    @Test func amountsAreWrittenAsPlainDecimals() {
        #expect(PaymentRequest.zec(0) == "0")
        #expect(PaymentRequest.zec(1) == "0.00000001")
        #expect(PaymentRequest.zec(10_000) == "0.0001")
        #expect(PaymentRequest.zec(100_000_000) == "1")
        #expect(PaymentRequest.zec(123_456_789) == "1.23456789")
        #expect(ZecFormat.string(10_000) == "0.0001 ZEC")
        #expect(ZecFormat.string(-5_000) == "-0.00005 ZEC")
    }
}

/// Postage: ZEC for a new contact with a chat's first message (`Postage`).
@MainActor
struct PostageTests {
    /// A real first message from the core, and the inbox it is for.
    private func firstMessage(_ text: String) throws -> (memos: [Data], to: ZkwInbox) {
        let sam = try ZkwInbox(seed: secureRandom(32), now: unixNow())
        let me = try ZkwInbox(seed: secureRandom(32), now: unixNow())
        let invite = try sam.createInvite(myAddress: Data(sampleAddress.utf8), now: unixNow())
        let out = try me.startFromInvite(invite: invite, myAddress: Data(sampleAddress.utf8),
                                         firstText: text, now: unixNow())
        return (out.memos, sam)
    }

    @Test func amountsAreFiveEqualNotes() throws {
        #expect(Postage.messageFee == 2_000)
        #expect(Postage.sizes.map { Postage.total(messages: $0) } == [20_000, 50_000, 100_000])
        #expect(try Postage.amounts(total: 20_000, memos: 5) == [4_000, 4_000, 4_000, 4_000, 4_000])
        #expect(try Postage.amounts(total: 50_000, memos: 7) == [10_000, 10_000, 10_000, 10_000, 10_000, 0, 0])
        #expect(try Postage.amounts(total: 100_000, memos: 5).reduce(0, +) == 100_000)
        #expect(try Postage.amounts(total: nil, memos: 3) == [0, 0, 0])
        #expect(try Postage.amounts(total: Postage.hardCap, memos: 5).reduce(0, +) == 1_000_000)
        // Over the cap, nothing, negative, uneven, or too few memos: refused, never trimmed.
        for (total, memos) in [(1_000_005, 5), (0, 5), (-20_000, 5), (20_001, 5), (20_000, 4)] as [(Int64, Int)] {
            #expect(throws: ZignalError.self) { try Postage.amounts(total: total, memos: memos) }
        }
    }

    @Test func theWalletRefusesMoreThanTheCapAndAnythingButAFirstMessage() throws {
        let first = try firstMessage("hi").memos
        #expect(first.count == 5)
        #expect(Postage.isAllowed([4_000, 4_000, 4_000, 4_000, 4_000], for: first))
        #expect(Postage.isAllowed([200_000, 200_000, 200_000, 200_000, 200_000], for: first))
        #expect(!Postage.isAllowed([200_000, 200_000, 200_000, 200_000, 200_001], for: first))
        #expect(!Postage.isAllowed([1_000_001, 0, 0, 0, 0], for: first))
        #expect(!Postage.isAllowed([.max, .max, 0, 0, 0], for: first))
        #expect(!Postage.isAllowed([-1, 1, 0, 0, 0], for: first))
        #expect(!Postage.isAllowed([4_000], for: first))
        #expect(!Postage.isAllowed([4_000, 0, 0, 0, 0, 0], for: first))
        // An ordinary message can't carry any.
        var ordinary = Data(repeating: 0, count: 512)
        ordinary.replaceSubrange(0..<5, with: [0xFF, 0x5A, 0x57, 0x03, 0x10])
        #expect(!Postage.isAllowed([1], for: [ordinary]))
        #expect(Postage.isAllowed([0], for: [ordinary]))
        #expect(!Postage.isAllowed([1, 0], for: [first[0], ordinary]))
    }

    @Test func itSitsOnTheFirstMessagesOwnMemos() {
        let memo = Data([0xFF]) + Data(repeating: 0xA5, count: 511)
        let text = Base64URL.encode(memo)
        #expect(PaymentRequest.memos([memo, memo], amounts: [4_000, 0], to: sampleAddress)
            == "zcash:?address=\(sampleAddress)&amount=0.00004&memo=\(text)"
            + "&address.1=\(sampleAddress)&amount.1=0&memo.1=\(text)")
        // Without amounts, the request is the same as an ordinary message's.
        #expect(PaymentRequest.memos([memo, memo], amounts: [0, 0], to: sampleAddress)
            == PaymentRequest.memos([memo, memo], to: sampleAddress))
        #expect(Postage.firstMessageFee(memos: 5) == 6_000)
    }

    @Test func theMemoCountMatchesTheCore() throws {
        for bytes in [1, 318, 319, 805, 806, 1_292, 1_293, ProfileSession.maxTextBytes] {
            let memos = try firstMessage(String(repeating: "x", count: bytes)).memos
            #expect(Postage.firstMessageMemos(textBytes: bytes) == memos.count, "\(bytes) bytes")
        }
    }

    @Test func theSizeOfferedDependsOnWhatTheSenderKeeps() {
        // 6,000 for the first message, 50,000 for 25 messages, 50,000 kept.
        #expect(Postage.preselected(spendable: 106_000, memos: 5) == 25)
        #expect(Postage.preselected(spendable: 105_999, memos: 5) == 10)
        // 6,000 + 20,000 + 20,000 kept.
        #expect(Postage.preselected(spendable: 46_000, memos: 5) == 10)
        #expect(Postage.offered(spendable: 46_000, memos: 5) == [10])
        #expect(Postage.preselected(spendable: 45_999, memos: 5) == nil)
        #expect(Postage.offered(spendable: 45_999, memos: 5).isEmpty)
        #expect(Postage.offered(spendable: 0, memos: 5).isEmpty)
        // 50 is offered but never picked by itself.
        #expect(Postage.offered(spendable: 126_000, memos: 5) == [10, 25, 50])
        #expect(Postage.preselected(spendable: 100_000_000, memos: 5) == 25)
        // A longer first message costs more.
        #expect(Postage.offered(spendable: 46_000, memos: 6).isEmpty)
    }

    @Test func whatArrivedIsReadFromTheOutputsAndNotFromTheMessage() throws {
        let first = try firstMessage("hi").memos
        let other = try firstMessage("someone else's").memos
        let last = try #require(first.last)
        func outputs(_ values: [Int64]) -> [(memo: Data, value: Int64)] {
            zip(first, values).map { (memo: $0.0, value: $0.1) }
        }
        #expect(Postage.received(opening: last, among: outputs([10_000, 10_000, 10_000, 10_000, 10_000])) == 50_000)
        #expect(Postage.received(opening: last, among: outputs([0, 0, 0, 0, 0])) == nil)
        // Notes that cost as much to spend as they hold don't count.
        #expect(Postage.received(opening: last, among: outputs([1_000, 1_000, 1_000, 1_000, 1_000])) == nil)
        #expect(Postage.received(opening: last, among: outputs([1_999, 0, 0, 0, 0])) == nil)
        // Nor do notes too small to pay for a message each, however many there are.
        #expect(Postage.received(opening: last, among: outputs([1_001, 1_001, 1_001, 1_001, 1_001])) == nil)
        #expect(Postage.received(opening: last, among: outputs([1_999, 1_999, 1_999, 1_999, 1_999])) == nil)
        #expect(Postage.received(opening: last, among: outputs([2_000, 1_999, 2_000, 0, 0])) == 4_000)
        // Only this message's own outputs.
        #expect(Postage.received(opening: last, among: outputs([4_000, 0, 0, 0, 0])
            + [(memo: other[0], value: 900_000)]) == 4_000)
        #expect(Postage.received(opening: last, among: outputs([.max, .max, 0, 0, 0])) == .max)
        // Not a chat's first message: never.
        var ordinary = Data(repeating: 0, count: 512)
        ordinary.replaceSubrange(0..<5, with: [0xFF, 0x5A, 0x57, 0x03, 0x10])
        #expect(Postage.received(opening: ordinary, among: [(memo: ordinary, value: 50_000)]) == nil)
    }

    @Test func postageCountsAsNotesReadyToSpend() {
        for size in Postage.sizes {
            let total = Postage.total(messages: size)
            #expect(Postage.notesReady(spendable: total, pending: 0, postage: [total]) == 5)
        }
        // Three of the five spent, their change (2,000 each) still confirming.
        #expect(Postage.notesReady(spendable: 8_000, pending: 6_000, postage: [20_000]) == 2)
        // The change is back: at least 4 notes (there are 5).
        #expect(Postage.notesReady(spendable: 14_000, pending: 0, postage: [20_000]) == 4)
        // Two contacts sent some.
        #expect(Postage.notesReady(spendable: 40_000, pending: 0, postage: [20_000, 20_000]) == 10)
        // Other ZEC in the wallet: nothing is claimed about it.
        #expect(Postage.notesReady(spendable: 20_001, pending: 0, postage: [20_000]) == 0)
        #expect(Postage.notesReady(spendable: 20_000, pending: 1, postage: [20_000]) == 0)
        #expect(Postage.notesReady(spendable: 0, pending: 20_000, postage: [20_000]) == 0)
        #expect(Postage.notesReady(spendable: 20_000, pending: 0, postage: []) == 0)
        #expect(Postage.notesReady(spendable: 1, pending: 0, postage: [.max, .max]) == 1)
    }

    @Test func sendingAgainChecksWhatTheWalletHoldsNow() {
        // 10 messages of postage (20,000), 10 kept (20,000) and the fee of 5 memos (6,000).
        #expect(Postage.again(total: 20_000, spendable: 46_000, memos: 5) == .same)
        #expect(Postage.again(total: 20_000, spendable: 45_999, memos: 5) == .onlyWithout)
        #expect(Postage.again(total: 20_000, spendable: 6_000, memos: 5) == .onlyWithout)
        #expect(Postage.again(total: 20_000, spendable: 5_999, memos: 5) == .notEnough)
        #expect(Postage.again(total: 100_000, spendable: 126_000, memos: 5) == .same)
        #expect(Postage.again(total: 100_000, spendable: 125_999, memos: 5) == .onlyWithout)
    }

    @Test func outputsKeepTheirValues() throws {
        let bytes = [UInt8]("ZW".utf8)
        let found = try #require(IncomingMemos.withValues(from: [
            WalletOutput(fromUs: false, isChange: false, isShielded: true, memo: .binary(bytes), value: 4_000),
            WalletOutput(fromUs: false, isChange: false, isShielded: true, memo: .binary(bytes), value: -5),
            WalletOutput(fromUs: false, isChange: false, isShielded: true, memo: .other, value: 9_000),
            WalletOutput(fromUs: true, isChange: false, isShielded: true, memo: .binary(bytes), value: 9_000),
        ]))
        #expect(found.map { $0.value } == [4_000, 0])
    }

    @Test func codesThatAskForZecAreRefusedAndNamed() throws {
        let sam = try ZkwInbox(seed: secureRandom(32), now: unixNow())
        let code = InviteCode.encode(try sam.createInvite(myAddress: Data(sampleAddress.utf8), now: unixNow()))
        #expect(!InviteCode.asksForZec(code))
        #expect(!InviteCode.asksForZec("ZIGNAL:" + code.dropFirst(InviteCode.prefix.count)))
        #expect(!InviteCode.asksForZec("hello"))
        for asking in ["zcash:\(sampleAddress)", "ZCASH:\(sampleAddress)?amount=1", " zca sh:\(sampleAddress)",
                       code + "?amount=0.5", code + "&amount.1=0.5", code + "?postage", "zcash%3A\(sampleAddress)",
                       "https://example.com/?to=\(sampleAddress)&amount=2"] {
            #expect(InviteCode.asksForZec(asking), "\(asking.prefix(30))")
            #expect(InviteCode.decode(asking) == nil)
        }
        #expect(ZignalError.codeAsksForZec.errorDescription?.hasPrefix("This code asks for ZEC.") == true)
    }

    @Test func onlySomeoneNewCanGetPostage() async throws {
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let sam = try ZkwInbox(seed: secureRandom(32), now: unixNow())
        let stranger = try ZkwInbox(seed: secureRandom(32), now: unixNow())
        var data = try ProfileSession.emptyData(keys: keys)
        data.contacts = [Contact(id: try sam.myId(), name: "Sam", added: Date())]
        let store = try makeTempStore()
        try store.reset(with: [(data, keys)])
        let session = try await ProfileSession.open(keys: keys, store: store)
        let address = Data(sampleAddress.utf8)
        #expect(session.canAddPostage(try stranger.createInvite(myAddress: address, now: unixNow())))
        #expect(!session.canAddPostage(try sam.createInvite(myAddress: address, now: unixNow())))
        let mine = try ZkwInbox(seed: keys.identitySeed, now: unixNow()).createInvite(myAddress: address, now: unixNow())
        #expect(!session.canAddPostage(mine))
        #expect(!session.canAddPostage(Data("ZWI2".utf8)))
    }

    @Test func theLineNamesTheContactAndSaysMessagesFirst() throws {
        let peer = Data(repeating: 7, count: 67)
        var received = ChatMessage.incoming("hi", from: peer, memos: 5)
        #expect(Postage.line(received, name: "Sam") == nil)
        received.postage = 50_000
        #expect(Postage.line(received, name: "Sam") == "Postage from Sam: about 25 messages")
        received.postage = 2_000
        #expect(Postage.line(received, name: "Sam") == "Postage from Sam: about 1 message")
        received.postage = 1_999
        #expect(Postage.line(received, name: "Sam") == nil)
        var sent = ChatMessage.outgoing("hi", to: peer, memos: 5)
        sent.postage = 20_000
        sent.inviteExpires = 1_800_000_000
        #expect(Postage.line(sent, name: "Sam") == "Postage for Sam: about 10 messages")
        // Kept in the profile file, and absent from files saved before it existed.
        let kept = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(sent))
        #expect(kept.postage == 20_000 && kept.inviteExpires == 1_800_000_000)
        let plain = try JSONEncoder().encode(ChatMessage.outgoing("hi", to: peer, memos: 1))
        #expect(try JSONDecoder().decode(ChatMessage.self, from: plain).postage == nil)
    }
}

struct Base64URLTests {
    @Test func roundTripsEveryLength() throws {
        for length in 0...70 {
            let bytes = try secureRandom(length)
            let text = Base64URL.encode(bytes)
            #expect(!text.contains("=") && !text.contains("+") && !text.contains("/"))
            #expect(Base64URL.decode(text) == bytes)
        }
    }

    @Test func rejectsPaddingAndOtherCharacters() {
        #expect(Base64URL.decode("QQ==") == nil)
        #expect(Base64URL.decode("QQ.Q") == nil)
        #expect(Base64URL.decode("QQ\u{00E9}") == nil)
        #expect(Base64URL.decode("Q") == nil)
    }
}

struct InviteCodeTests {
    /// The invite layout must match zkw-core's: this reads a real invite from the core.
    @Test func readsTheInviterFromARealInvite() throws {
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let inbox = try ZkwInbox(seed: keys.identitySeed, now: unixNow())
        let invite = try inbox.createInvite(myAddress: Data(sampleAddress.utf8), now: unixNow())
        let code = InviteCode.encode(invite)
        #expect(code.hasPrefix("zignal:"))
        #expect(InviteCode.decode(code) == invite)
        #expect(InviteCode.inviterID(invite) == (try inbox.myId()))
        #expect(InviteCode.address(invite) == sampleAddress)
        #expect(!InviteCode.isOlderVersion(invite))
        #expect(InviteCode.inviterID(invite)?.count == 67)
        // Fits one QR code at the low error correction the invite screen uses (2,953 bytes).
        // A build 8 invite is about 2,500 characters: too many for medium correction (2,331).
        #expect(code.utf8.count < 2_953, "Invite code is \(code.utf8.count) characters")
    }

    /// An invite made before build 8 is still read, so the screen can say why it can't be used.
    @Test func recognisesAnInviteMadeBeforeBuild8() throws {
        let key = try secureRandom(32)
        let older = Data("ZWI1".utf8) + Data([0, 3]) + Data("u1q".utf8) + key + (try secureRandom(40))
        let decoded = try #require(InviteCode.decode(InviteCode.encode(older)))
        #expect(InviteCode.isOlderVersion(decoded))
        #expect(InviteCode.inviterID(decoded) == key)
        #expect(InviteCode.inviteID(decoded) == Data(older.suffix(16)))
    }

    @Test func toleratesWhitespaceAndCase() throws {
        let invite = Data("ZWI1".utf8) + Data([0, 3]) + Data("u1q".utf8) + (try secureRandom(48))
        let code = InviteCode.encode(invite)
        let body = String(code.dropFirst(InviteCode.prefix.count))
        #expect(InviteCode.decode(" \(code)\n") == invite)
        #expect(InviteCode.decode("ZIGNAL:" + body) == invite)
        #expect(InviteCode.decode(body) == invite)
        let wrapped = body.enumerated().map { $0.offset % 40 == 39 ? "\($0.element)\n" : "\($0.element)" }.joined()
        #expect(InviteCode.decode(wrapped) == invite)
    }

    @Test func rejectsWhatIsntAnInvite() throws {
        #expect(InviteCode.decode("") == nil)
        #expect(InviteCode.decode("zignal:") == nil)
        #expect(InviteCode.decode("zcash:\(sampleAddress)") == nil)
        #expect(InviteCode.decode(InviteCode.encode(Data("ZWI3".utf8) + (try secureRandom(60)))) == nil)
        #expect(InviteCode.decode(InviteCode.encode(Data("ZWI0".utf8) + (try secureRandom(60)))) == nil)
        // An address length that runs past the end leaves no room for the inviter's key.
        let short = Data("ZWI1".utf8) + Data([0x01, 0x00]) + Data(repeating: 0x71, count: 40)
        #expect(InviteCode.inviterID(short) == nil)
        #expect(InviteCode.address(short) == nil)
    }
}

/// Re-using an invite, or starting a chat with an existing contact over, is caught before
/// anything is made or sent.
@MainActor
struct InviteGuardTests {
    private func someoneElse() throws -> ZkwInbox {
        try ZkwInbox(seed: secureRandom(32), now: unixNow())
    }

    private func open(_ data: ProfileData, _ keys: ProfileKeyset) async throws -> (ProfileSession, ProfileStore) {
        let store = try makeTempStore()
        try store.reset(with: [(data, keys)])
        return (try await ProfileSession.open(keys: keys, store: store), store)
    }

    @Test func newAndOwnInvites() async throws {
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let (session, _) = try await open(try ProfileSession.emptyData(keys: keys), keys)
        let theirs = try someoneElse().createInvite(myAddress: Data(sampleAddress.utf8), now: unixNow())
        #expect(try session.checkInvite(theirs) == .new)
        let mine = try ZkwInbox(seed: keys.identitySeed, now: unixNow()).createInvite(myAddress: Data(sampleAddress.utf8), now: unixNow())
        #expect(try session.checkInvite(mine) == .ownInvite)
    }

    @Test func aNewInviteFromAContactAsksFirst() async throws {
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let sam = try someoneElse()
        let samID = try sam.myId()
        var data = try ProfileSession.emptyData(keys: keys)
        data.contacts = [Contact(id: samID, name: "Sam", added: Date())]
        let (session, _) = try await open(data, keys)
        let invite = try sam.createInvite(myAddress: Data(sampleAddress.utf8), now: unixNow())
        #expect(try session.checkInvite(invite) == .existingContact(name: "Sam"))
    }

    @Test func aUsedInviteIsRefusedEvenFromAContact() async throws {
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let sam = try someoneElse()
        let samID = try sam.myId()
        let used = try sam.createInvite(myAddress: Data(sampleAddress.utf8), now: unixNow())
        var data = try ProfileSession.emptyData(keys: keys)
        data.contacts = [Contact(id: samID, name: "Sam", added: Date())]
        data.acceptedInvites = [InviteCode.fingerprint(used)]
        let (session, _) = try await open(data, keys)
        #expect(try session.checkInvite(used) == .alreadyUsed)
        // A new invite from the same contact is another invite: the screen asks first.
        let fresh = try sam.createInvite(myAddress: Data(sampleAddress.utf8), now: unixNow())
        #expect(InviteCode.fingerprint(fresh) != InviteCode.fingerprint(used))
        #expect(try session.checkInvite(fresh) == .existingContact(name: "Sam"))
    }

    @Test func acceptedInvitesAreKeptAcrossSaves() async throws {
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let used = try someoneElse().createInvite(myAddress: Data(sampleAddress.utf8), now: unixNow())
        var data = try ProfileSession.emptyData(keys: keys)
        data.acceptedInvites = [InviteCode.fingerprint(used)]
        let (session, store) = try await open(data, keys)
        let own = WalletSettings(servers: [.init(host: "lwd.example.net", port: 9067)], torEnabled: false)
        await session.updateWalletSettings(own) // any save
        #expect(try store.load(keys)?.acceptedInvites == [InviteCode.fingerprint(used)])
        let reopened = try await ProfileSession.open(keys: keys, store: store)
        #expect(try reopened.checkInvite(used) == .alreadyUsed)
    }

    @Test func olderProfileFilesHaveNoAcceptedInvites() throws {
        let old = Data(#"{"version":1,"inbox":"AQ==","contacts":[],"messages":[]}"#.utf8)
        #expect(try JSONDecoder().decode(ProfileData.self, from: old).acceptedInvites == nil)
        #expect(try ProfileSession.emptyData(keys: ProfileKeyset(secret: secureRandom(32))).acceptedInvites == nil)
    }
}

/// A contact can be named as the chat starts: on the Add contact screen, and for the person an
/// invite is made for. The names stay on the phone.
@MainActor
struct InviteNameTests {
    /// One memo of a chat's first message (type INIT), laid out as zkw-core's envelope.
    private func initMemo(messageID: UInt8, chunk: UInt8, of total: UInt8, body: [UInt8]) -> Data {
        var bytes: [UInt8] = [0xFF, 0x5A, 0x57, 0x02, 0x03] + [UInt8](repeating: 7, count: 8)
        bytes += [chunk, total] + [UInt8](repeating: messageID, count: 8)
        bytes += [UInt8(body.count >> 8), UInt8(body.count & 0xFF)] + body
        return Data(bytes + [UInt8](repeating: 0, count: 512 - bytes.count))
    }

    /// The layouts must match zkw-core's: a real invite, and the real first message made from it.
    @Test func aFirstMessageNamesTheInviteItAnswers() throws {
        let anna = try ZkwInbox(seed: secureRandom(32), now: unixNow())
        let ben = try ZkwInbox(seed: secureRandom(32), now: unixNow())
        let invite = try anna.createInvite(myAddress: Data(sampleAddress.utf8), now: unixNow())
        let id = try #require(InviteCode.inviteID(invite))
        #expect(id.count == 16)
        #expect(id == Data(invite.suffix(16)))
        let out = try ben.startFromInvite(invite: invite, myAddress: Data(sampleAddress.utf8), firstText: "hi", now: unixNow())
        #expect(out.memos.count > 1) // a first message always takes several memos
        for memo in out.memos {
            #expect(ZkwMemo.inviteID(opening: memo, among: out.memos) == id)
        }
        // Read in another order, the memo that completes the message comes after its first part.
        let backwards = Array(out.memos.reversed())
        let completing = try #require(backwards.last)
        #expect(ZkwMemo.inviteID(opening: completing, among: backwards) == id)
        // Another invite from the same person has another ID.
        let second = try anna.createInvite(myAddress: Data(sampleAddress.utf8), now: unixNow())
        #expect(InviteCode.inviteID(second) != id)
        // Long enough for the inviter's key, too short for an ID after it.
        let short = Data("ZWI1".utf8) + Data([0, 3]) + Data("u1q".utf8) + Data(count: 40)
        #expect(InviteCode.inviterID(short) != nil)
        #expect(InviteCode.inviteID(short) == nil)
    }

    @Test func theIDComesFromTheFirstChunkOfTheSameMessage() {
        let id = [UInt8](1...16)
        let first = initMemo(messageID: 1, chunk: 0, of: 2, body: id + [9, 9])
        let last = initMemo(messageID: 1, chunk: 1, of: 2, body: [8, 8, 8])
        #expect(ZkwMemo.inviteID(opening: last, among: [first, last]) == Data(id))
        // The first chunk of another message in the same transaction doesn't count.
        let other = initMemo(messageID: 2, chunk: 0, of: 1, body: [UInt8](repeating: 5, count: 16))
        #expect(ZkwMemo.inviteID(opening: last, among: [other, last]) == nil)
        #expect(ZkwMemo.inviteID(opening: last, among: [other, first, last]) == Data(id))
        // A first chunk too short to hold an ID, and a memo that doesn't open a chat.
        let short = initMemo(messageID: 3, chunk: 0, of: 1, body: [1, 2, 3])
        #expect(ZkwMemo.inviteID(opening: short, among: [short]) == nil)
        let message = Data([0xFF, 0x5A, 0x57, 0x02, 0x10]) + Data(count: 507)
        #expect(ZkwMemo.inviteID(opening: message, among: [message, first]) == nil)
    }

    @Test func namesAreTrimmedKeptShortAndTakenOnce() {
        #expect(ContactName.clean("  Sam \n") == "Sam")
        #expect(ContactName.clean(" \n ") == nil)
        #expect(ContactName.clean(String(repeating: "a", count: 60))?.count == 40)

        var names: [InviteName] = []
        let one = Data(repeating: 1, count: 16)
        let two = Data(repeating: 2, count: 16)
        InviteNames.set(&names, id: one, name: " Sam ", made: 100)
        InviteNames.set(&names, id: two, name: "Ria", made: 200)
        InviteNames.set(&names, id: one, name: "Samir", made: 100) // typed again: replaced
        #expect(names.map { $0.name } == ["Ria", "Samir"])
        InviteNames.set(&names, id: two, name: "  ", made: 200) // emptied: forgotten
        #expect(names.map { $0.name } == ["Samir"])
        #expect(InviteNames.take(&names, id: two) == nil)
        #expect(InviteNames.take(&names, id: one) == "Samir")
        #expect(InviteNames.take(&names, id: one) == nil) // a name is used once
        #expect(names.isEmpty)
    }

    @Test func onlyTheNewestNamesWaitAndOldOnesGo() {
        var names: [InviteName] = []
        for i in 0..<(InviteNames.limit + 3) {
            InviteNames.set(&names, id: Data(repeating: UInt8(i), count: 16), name: "n\(i)", made: UInt64(i))
        }
        #expect(names.count == InviteNames.limit)
        #expect(names.first?.name == "n3")

        let made: UInt64 = 1_795_000_000
        var waiting = [InviteName(id: Data(repeating: 1, count: 16), name: "Old", made: made),
                       InviteName(id: Data(repeating: 2, count: 16), name: "New", made: made + 86_400)]
        #expect(!InviteNames.dropExpired(&waiting, now: made + InviteNames.lifetime))
        #expect(InviteNames.dropExpired(&waiting, now: made + InviteNames.lifetime + 1))
        #expect(waiting.map { $0.name } == ["New"])
        // A chain time behind the invite's drops nothing.
        #expect(!InviteNames.dropExpired(&waiting, now: 0))
        #expect(waiting.count == 1)
    }

    @Test func inviteNamesAreKeptAcrossSavesAndOlderFilesHaveNone() async throws {
        let old = Data(#"{"version":1,"inbox":"AQ==","contacts":[],"messages":[]}"#.utf8)
        #expect(try JSONDecoder().decode(ProfileData.self, from: old).inviteNames == nil)

        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        var data = try ProfileSession.emptyData(keys: keys)
        #expect(data.inviteNames == nil)
        let waiting = [InviteName(id: Data(repeating: 4, count: 16), name: "Sam", made: 7)]
        data.inviteNames = waiting
        try store.reset(with: [(data, keys)])
        let session = try await ProfileSession.open(keys: keys, store: store)
        let own = WalletSettings(servers: [.init(host: "lwd.example.net", port: 9067)], torEnabled: false)
        await session.updateWalletSettings(own) // any save
        #expect(try store.load(keys)?.inviteNames == waiting)
        // A name can only be given to an invite made since this unlock: anything else is ignored.
        session.nameInvite("zignal:AAAA", "Nobody")
        #expect(try store.load(keys)?.inviteNames == waiting)
    }

    /// The core reads only memos of the message's own protocol version whose body length fits in
    /// a memo. A first part it can't read must not count as a second first part, or the name
    /// would be dropped for a message the core accepted.
    @Test func firstPartsTheCoreCantReadDontCount() {
        let realID = [UInt8](1...16)
        let first = initMemo(messageID: 1, chunk: 0, of: 2, body: realID + [9, 9])
        let last = initMemo(messageID: 1, chunk: 1, of: 2, body: [8, 8, 8])
        let fake = [UInt8](initMemo(messageID: 1, chunk: 0, of: 2, body: [UInt8](repeating: 0xAB, count: 16) + [9, 9]))
        var otherVersion = fake
        otherVersion[3] = 0x03
        var tooLong = fake
        tooLong[23] = 0x01
        tooLong[24] = 0xE8 // 488: one more than a memo holds
        #expect(ZkwMemo.inviteID(opening: last, among: [Data(otherVersion), first, last]) == Data(realID))
        #expect(ZkwMemo.inviteID(opening: last, among: [Data(tooLong), first, last]) == Data(realID))
        // Unchanged, it is a second first part and no name is given.
        #expect(ZkwMemo.inviteID(opening: last, among: [Data(fake), first, last]) == nil)
    }

    /// Someone holding two of this phone's invites could put a first part naming one invite in
    /// front of the real first part of a message answering the other, in one transaction.
    /// Which one the core used can't be told from the memos, so no name is given.
    @Test func twoFirstPartsForOneMessageGiveNoName() {
        let realID = [UInt8](1...16)
        let fake = initMemo(messageID: 1, chunk: 0, of: 2, body: [UInt8](repeating: 0xAB, count: 16) + [9, 9])
        let first = initMemo(messageID: 1, chunk: 0, of: 2, body: realID + [9, 9])
        let last = initMemo(messageID: 1, chunk: 1, of: 2, body: [8, 8, 8])
        #expect(ZkwMemo.inviteID(opening: last, among: [fake, first, last]) == nil)
        #expect(ZkwMemo.inviteID(opening: last, among: [first, last, fake]) == nil)
        // A first part after the memo that completed the message isn't the one the core read.
        #expect(ZkwMemo.inviteID(opening: last, among: [last, first]) == nil)
        // A first part with another tag or number of parts belongs to another message.
        var otherTag = [UInt8](fake)
        otherTag[5] = 1
        var otherTotal = [UInt8](fake)
        otherTotal[14] = 3
        #expect(ZkwMemo.inviteID(opening: last, among: [Data(otherTag), Data(otherTotal), first, last])
            == Data(realID))
    }
}

/// "Tap to send again" never pays for a message twice, also after a long pause.
struct SendAgainTests {
    @Test func aSendExpiresOnlyOnceTheWalletHasScannedPastIt() {
        // Expiry height 1,000: it can still be mined in that block.
        #expect(!TransactionExpiry.hasExpired(minedHeight: nil, expiryHeight: 1_000, fullyScanned: 999))
        #expect(!TransactionExpiry.hasExpired(minedHeight: nil, expiryHeight: 1_000, fullyScanned: 1_000))
        #expect(TransactionExpiry.hasExpired(minedHeight: nil, expiryHeight: 1_000, fullyScanned: 1_001))
        // Mined, or without an expiry: never.
        #expect(!TransactionExpiry.hasExpired(minedHeight: 990, expiryHeight: 1_000, fullyScanned: 5_000))
        #expect(!TransactionExpiry.hasExpired(minedHeight: nil, expiryHeight: 0, fullyScanned: 5_000))
        #expect(!TransactionExpiry.hasExpired(minedHeight: nil, expiryHeight: nil, fullyScanned: 5_000))
    }

    @Test func sendAgainWaitsUntilTheWalletKnows() {
        let first = Data(repeating: 1, count: 512)
        let copy = SentTransaction(txid: Data(repeating: 9, count: 32), memos: [first], mined: false)
        let other = SentTransaction(txid: Data(repeating: 8, count: 32),
                                    memos: [Data(repeating: 2, count: 512)], mined: false)
        // A copy that may still be mined, before the wallet has caught up: nothing goes out.
        #expect(SendAgain.step(firstMemo: first, sent: [other, copy], caughtUp: false) == .wait)
        // Caught up and still waiting: the same transaction again, no new fee.
        #expect(SendAgain.step(firstMemo: first, sent: [other, copy], caughtUp: true) == .resend(copy.txid))
        // A mined copy, or a wallet that couldn't be read: nothing goes out either.
        let mined = SentTransaction(txid: copy.txid, memos: [first], mined: true)
        #expect(SendAgain.step(firstMemo: first, sent: [mined], caughtUp: true) == .wait)
        #expect(SendAgain.step(firstMemo: first, sent: nil, caughtUp: true) == .wait)
        // No copy that can still be mined (none made, or it expired): a new transaction.
        #expect(SendAgain.step(firstMemo: first, sent: [other], caughtUp: false) == .sendNew)
        #expect(SendAgain.step(firstMemo: first, sent: [], caughtUp: true) == .sendNew)
    }

    @Test func onAnotherDayTheTextIsEncryptedAgain() {
        var memo = Data(repeating: 0, count: 512)
        memo.replaceSubrange(0..<5, with: [0xFF, 0x5A, 0x57, 0x02, 0x10]) // an ordinary message
        let noon: UInt64 = 20_000 * 86_400 + 12 * 3_600
        // The same UTC day, up to its last second: the saved memos go out again.
        #expect(!SendAgain.needsNewMessage(firstMemo: memo, taggedAt: noon, now: noon + 60))
        #expect(!SendAgain.needsNewMessage(firstMemo: memo, taggedAt: noon, now: noon + 12 * 3_600 - 1))
        // The next day, from its first second, and any later day: a new message.
        #expect(SendAgain.needsNewMessage(firstMemo: memo, taggedAt: noon, now: noon + 12 * 3_600))
        #expect(SendAgain.needsNewMessage(firstMemo: memo, taggedAt: noon, now: noon + 20 * 86_400))
        // Memos saved before the day was kept: not known, so a new message.
        #expect(SendAgain.needsNewMessage(firstMemo: memo, taggedAt: nil, now: noon))
        // A chat's first message carries no day and always goes out as it is.
        memo[4] = 0x03
        #expect(!SendAgain.needsNewMessage(firstMemo: memo, taggedAt: nil, now: noon))
        #expect(!SendAgain.needsNewMessage(firstMemo: memo, taggedAt: noon, now: noon + 20 * 86_400))
    }

    /// Why `needsNewMessage` exists, shown with two real inboxes: memos mined two days after
    /// they were made aren't read, and the same text encrypted again that day is.
    @Test func aMessageSentAgainDaysLaterIsReadOnlyAsANewMessage() throws {
        let now = unixNow()
        let alice = try ZkwInbox(seed: ProfileKeyset(secret: secureRandom(32)).identitySeed, now: now)
        let bob = try ZkwInbox(seed: ProfileKeyset(secret: secureRandom(32)).identitySeed, now: now)
        let invite = try bob.createInvite(myAddress: Data("u1bob".utf8), now: now)
        let start = try alice.startFromInvite(invite: invite, myAddress: Data("u1alice".utf8), firstText: "hi", now: now)
        for memo in start.memos { _ = try bob.receive(memo: memo, now: now) }
        let bobID = try bob.myId()

        // Written, never mined.
        let failed = try alice.sendText(peer: bobID, text: "see you at six", now: now)
        // A later message does arrive.
        let later = try alice.sendText(peer: bobID, text: "later", now: now)
        var texts: [String] = []
        for memo in later.memos {
            if case .message(_, let text)? = try bob.receive(memo: memo, now: now) { texts.append(text) }
        }
        #expect(texts == ["later"])

        // Two days on the saved memos are mined: not read.
        let twoDaysOn = now + 2 * 86_400
        for memo in failed.memos {
            #expect(try bob.receive(memo: memo, now: twoDaysOn) == nil)
        }
        // The same text encrypted again that day is read, and the chat carries on both ways.
        let again = try alice.sendText(peer: bobID, text: "see you at six", now: twoDaysOn)
        for memo in again.memos {
            if case .message(_, let text)? = try bob.receive(memo: memo, now: twoDaysOn) { texts.append(text) }
        }
        #expect(texts == ["later", "see you at six"])
        let reply = try bob.sendText(peer: try alice.myId(), text: "ok", now: twoDaysOn)
        var read: String?
        for memo in reply.memos {
            if case .message(_, let text)? = try alice.receive(memo: memo, now: twoDaysOn) { read = text }
        }
        #expect(read == "ok")
    }
}

/// Why the app reads each message at its block time: the core finds a message's chat by a
/// tag that changes every day, and accepts only yesterday's, today's and tomorrow's.
struct MessageTimingTests {
    @Test func aMessageIsReadAtTheTimeItWasSent() throws {
        let now = unixNow()
        let alice = try ZkwInbox(seed: ProfileKeyset(secret: secureRandom(32)).identitySeed, now: now)
        let bob = try ZkwInbox(seed: ProfileKeyset(secret: secureRandom(32)).identitySeed, now: now)
        let invite = try bob.createInvite(myAddress: Data("u1bob".utf8), now: now)
        let start = try alice.startFromInvite(invite: invite, myAddress: Data("u1alice".utf8), firstText: "hi", now: now)
        var started = false
        for memo in start.memos {
            if case .newSession(_, let text)? = try bob.receive(memo: memo, now: now) { started = text == "hi" }
        }
        #expect(started)

        let reply = try bob.sendText(peer: try alice.myId(), text: "reply", now: now)
        let threeDaysLater = now + 3 * 86_400
        for memo in reply.memos {
            #expect(try alice.receive(memo: memo, now: threeDaysLater) == nil)
        }
        var read: String?
        for memo in reply.memos {
            if case .message(_, let text)? = try alice.receive(memo: memo, now: now + 75) { read = text }
        }
        #expect(read == "reply")
    }
}

struct IncomingMemosTests {
    private func output(fromUs: Bool = false, change: Bool = false, shielded: Bool = true,
                        _ memo: WalletOutput.Memo) -> WalletOutput {
        WalletOutput(fromUs: fromUs, isChange: change, isShielded: shielded, memo: memo)
    }

    @Test func keepsOnlyBinaryMemosSentToUs() throws {
        let body = [UInt8]("ZW".utf8) + [2, 1]
        let memos = try #require(IncomingMemos.extract(from: [
            output(.binary(body)),
            output(fromUs: true, .binary([1, 2, 3])),
            output(change: true, .binary([4, 5, 6])),
            output(shielded: false, .binary([7, 8, 9])),
            output(.other),
        ]))
        #expect(memos.count == 1)
        let memo = try #require(memos.first)
        #expect(memo.count == 512)
        #expect(memo.first == 0xFF)
        #expect([UInt8](memo[1...4]) == body)
        #expect(memo.dropFirst(5).allSatisfy { $0 == 0 })
    }

    @Test func waitsForMemosThatArentFetchedYet() {
        #expect(IncomingMemos.extract(from: [output(.binary([1])), output(.notFetched)]) == nil)
        // Our own outputs don't matter, fetched or not.
        #expect(IncomingMemos.extract(from: [output(fromUs: true, .notFetched)]) == [])
    }

    @Test func rejectsOversizedMemos() {
        #expect(IncomingMemos.fullMemo(binary: [UInt8](repeating: 1, count: 511))?.count == 512)
        #expect(IncomingMemos.fullMemo(binary: [UInt8](repeating: 1, count: 512)) == nil)
    }
}

struct SentMemosTests {
    private func output(fromUs: Bool = true, change: Bool = false, shielded: Bool = true,
                        _ memo: WalletOutput.Memo) -> WalletOutput {
        WalletOutput(fromUs: fromUs, isChange: change, isShielded: shielded, memo: memo)
    }

    @Test func keepsOnlyBinaryMemosWeSentToOthers() throws {
        let memos = try #require(SentMemos.extract(from: [
            output(.binary([1, 2, 3])),
            output(fromUs: false, .binary([4, 5, 6])),
            output(change: true, .binary([7, 8, 9])),
            output(shielded: false, .binary([10])),
            output(.other),
        ]))
        let expected = try #require(IncomingMemos.fullMemo(binary: [1, 2, 3]))
        #expect(memos == [expected])
    }

    @Test func waitsForMemosThatArentFetchedYet() {
        #expect(SentMemos.extract(from: [output(.binary([1])), output(.notFetched)]) == nil)
        // Outputs from others don't matter, fetched or not.
        #expect(SentMemos.extract(from: [output(fromUs: false, .notFetched)]) == [])
    }
}

struct InterruptedSendsTests {
    private let peer = Data(repeating: 7, count: 32)
    private let txid = Data(repeating: 9, count: 32)

    private func memo(_ byte: UInt8) -> Data {
        Data([0xFF, byte]) + Data(count: 510)
    }

    private func failed(_ memos: [Data], interrupted: Bool = true) -> ChatMessage {
        var message = ChatMessage.outgoing("hi", to: peer, memos: memos.count)
        message.status = .failed
        message.pendingMemos = memos
        message.interrupted = interrupted ? true : nil
        return message
    }

    private func tx(_ memos: [Data], mined: Bool = true, id: Data? = nil) -> SentTransaction {
        SentTransaction(txid: id ?? txid, memos: memos, mined: mined)
    }

    @Test func failedSendFoundOnChainIsDelivered() {
        // Mined proves it went out, however the send ended.
        for interrupted in [true, false] {
            var messages = [failed([memo(1), memo(2)], interrupted: interrupted)]
            #expect(InterruptedSends.reconcile(&messages, sent: [tx([memo(1), memo(2)])]))
            #expect(messages[0].status == .delivered)
            #expect(messages[0].txid == txid)
            #expect(messages[0].pendingMemos == nil)
            #expect(messages[0].interrupted == nil)
        }
    }

    @Test func interruptedSendStillWaitingToBeMinedIsSent() {
        var messages = [failed([memo(1)])]
        #expect(InterruptedSends.reconcile(&messages, sent: [tx([memo(1)], mined: false)]))
        #expect(messages[0].status == .sent)
        #expect(messages[0].txid == txid)
        #expect(messages[0].interrupted == nil)
        // Kept in case it expires: it then fails again and can be sent once more.
        #expect(messages[0].pendingMemos == [memo(1)])
    }

    @Test func refusedSendStaysReadyToSendAgain() {
        // A send the server refused leaves an unbroadcast transaction in the wallet.
        var messages = [failed([memo(1)], interrupted: false)]
        #expect(!InterruptedSends.reconcile(&messages, sent: [tx([memo(1)], mined: false)]))
        #expect(messages[0].status == .failed)
        #expect(messages[0].pendingMemos == [memo(1)])
    }

    @Test func minedCopyWinsOverOneStillWaiting() {
        let waiting = Data(repeating: 1, count: 32)
        for order in [[tx([memo(1)]), tx([memo(1)], mined: false, id: waiting)],
                      [tx([memo(1)], mined: false, id: waiting), tx([memo(1)])]] {
            var messages = [failed([memo(1)])]
            #expect(InterruptedSends.reconcile(&messages, sent: order))
            #expect(messages[0].status == .delivered)
            #expect(messages[0].txid == txid)
        }
    }

    @Test func sendAgainUsesTheCopyStillWaiting() {
        let waiting = Data(repeating: 1, count: 32)
        // Memos come back in output order, which is shuffled: any position counts.
        let sent = [tx([memo(3)], mined: false), tx([memo(2), memo(1)], mined: false, id: waiting), tx([memo(1)])]
        #expect(InterruptedSends.waitingCopy(of: memo(1), in: sent)?.txid == waiting)
        #expect(InterruptedSends.waitingCopy(of: memo(4), in: sent) == nil)
        // A mined copy is for `reconcile` (delivered), not for sending again.
        #expect(InterruptedSends.waitingCopy(of: memo(1), in: [tx([memo(1)])]) == nil)
    }

    @Test func interruptedSendShowsCheckingUntilTheWalletHasChecked() {
        #expect(InterruptedSends.isBeingChecked(failed([memo(1)]), checked: false))
        #expect(!InterruptedSends.isBeingChecked(failed([memo(1)]), checked: true))
        // A send that failed with a known outcome says "Not sent" straight away.
        #expect(!InterruptedSends.isBeingChecked(failed([memo(1)], interrupted: false), checked: false))
        var delivered = failed([memo(1)])
        delivered.status = .delivered
        #expect(!InterruptedSends.isBeingChecked(delivered, checked: false))
    }

    @Test @MainActor func aSlowCheckSaysSo() {
        #expect(InterruptedSends.checkingText(takingLong: false) == "Checking whether it went out…")
        #expect(InterruptedSends.checkingText(takingLong: true).contains("hasn't caught up"))
        #expect(ProfileSession.slowCheck == .seconds(60))
    }

    @Test func failedSendNotInTheWalletStaysFailed() {
        var messages = [failed([memo(1)])]
        #expect(!InterruptedSends.reconcile(&messages, sent: [tx([memo(3)])]))
        #expect(messages[0].status == .failed)
        #expect(messages[0].pendingMemos == [memo(1)])
    }

    @Test func otherMessagesAreLeftAlone() {
        var sent = failed([memo(1)])
        sent.status = .sent
        var messages = [sent, ChatMessage.incoming("yo", from: peer)]
        #expect(!InterruptedSends.reconcile(&messages, sent: [tx([memo(1)])]))
        #expect(messages[0].status == .sent)
        #expect(messages[1].status == .received)
    }
}

struct IncomingReadingTests {
    private func envelope(type: UInt8) -> Data {
        Data([0xFF, 0x5A, 0x57, 0x02, type]) + Data(count: 507)
    }

    private let textMemo = Data("Thanks for lunch".utf8) + Data(count: 496)

    @Test func recognizesZkwEnvelopes() {
        #expect(ZkwMemo.isEnvelope(envelope(type: 0x10)))
        // Build 8's memos (version 3) share the header's layout.
        let build8 = Data([0xFF, 0x5A, 0x57, 0x03, 0x03]) + Data(count: 507)
        #expect(ZkwMemo.isEnvelope(build8) && ZkwMemo.opensChat(build8))
        #expect(!ZkwMemo.isEnvelope(Data([0xFF, 0x5A, 0x57, 0x04]) + Data(count: 508))) // a later version
        #expect(ZkwMemo.opensChat(envelope(type: 0x03)))
        #expect(!ZkwMemo.opensChat(envelope(type: 0x10)))
        #expect(!ZkwMemo.isEnvelope(textMemo))
        #expect(!ZkwMemo.isEnvelope(Data([0xFF, 0x5A, 0x57, 0x01]) + Data(count: 508))) // another version
        #expect(!ZkwMemo.isEnvelope(Data([0xFF, 0x5A, 0x57, 0x02, 0x03]))) // not 512 bytes
    }

    @Test func chatOpeningTransactionsAreReadFirst() {
        let message = [envelope(type: 0x10)]
        let opening = [envelope(type: 0x03), envelope(type: 0x03)]
        #expect(IncomingReading.order([message, opening, [textMemo], opening]) == [1, 3, 0, 2])
        #expect(IncomingReading.order([]) == [])
    }

    @Test func unreadableZkwTransactionsAreTriedAgainForTwoDays() {
        let zkw = [envelope(type: 0x10)]
        let sent: UInt64 = 1_790_000_000
        #expect(IncomingReading.isDone(read: true, complete: false, memos: zkw, sentAt: sent, now: sent))
        // Before the wallet has scanned every block, nothing unread is set aside.
        #expect(!IncomingReading.isDone(read: false, complete: false, memos: [textMemo], sentAt: sent, now: sent))
        // Memos that aren't zkw envelopes will never be readable.
        #expect(IncomingReading.isDone(read: false, complete: true, memos: [textMemo], sentAt: sent, now: sent))
        #expect(!IncomingReading.isDone(read: false, complete: true, memos: zkw, sentAt: sent, now: sent + 3_600))
        #expect(IncomingReading.isDone(read: false, complete: true, memos: zkw, sentAt: sent,
                                       now: sent + IncomingReading.retryWindow + 1))
        // A block time a little ahead of the phone's clock doesn't count as old.
        #expect(!IncomingReading.isDone(read: false, complete: true, memos: zkw, sentAt: sent + 600, now: sent))
        // While the chain's time is unknown (0), nothing unread is set aside.
        #expect(!IncomingReading.isDone(read: false, complete: true, memos: zkw, sentAt: sent, now: 0))
    }
}

struct ChainClockTests {
    @Test func usesTheNewestScannedBlockOnlyWhenItIsNearTheTip() {
        let time = 1_790_000_000
        #expect(ChainClock.time(scannedHeight: 3_600_000, scannedTime: time, tipHeight: 3_600_000) == UInt64(time))
        #expect(ChainClock.time(scannedHeight: 3_600_000 - ChainClock.maxLag, scannedTime: time,
                                tipHeight: 3_600_000) == UInt64(time))
        // Still catching up: no clock yet, so nothing is sent on a stale day.
        #expect(ChainClock.time(scannedHeight: 3_600_000 - ChainClock.maxLag - 1, scannedTime: time,
                                tipHeight: 3_600_000) == nil)
        // Nothing scanned, no tip from the server, or no time: unknown.
        #expect(ChainClock.time(scannedHeight: 0, scannedTime: time, tipHeight: 3_600_000) == nil)
        #expect(ChainClock.time(scannedHeight: 3_600_000, scannedTime: time, tipHeight: 0) == nil)
        #expect(ChainClock.time(scannedHeight: 3_600_000, scannedTime: 0, tipHeight: 3_600_000) == nil)
        // A tip reported a moment ago, below a block scanned since: still now.
        #expect(ChainClock.time(scannedHeight: 3_600_005, scannedTime: time, tipHeight: 3_600_000) == UInt64(time))
    }

    @Test func messagesSentOnTheChainsDayAreReadWhateverThePhoneSays() throws {
        let chain: UInt64 = 1_790_000_000
        let alice = try ZkwInbox(seed: secureRandom(32), now: chain)
        let bob = try ZkwInbox(seed: secureRandom(32), now: chain)
        let invite = try bob.createInvite(myAddress: Data("utest1bob".utf8), now: chain)
        let first = try alice.startFromInvite(invite: invite, myAddress: Data("utest1alice".utf8), firstText: "hi", now: chain)
        for memo in first.memos { _ = try bob.receive(memo: memo, now: chain) }
        let bobId = try bob.myId()
        // A phone 3 days behind used to stamp this with its own day: Bob drops it.
        let wrongDay = try alice.sendText(peer: bobId, text: "lost", now: chain - 3 * 86_400)
        #expect(try wrongDay.memos.compactMap { try bob.receive(memo: $0, now: chain + 60) }.isEmpty)
        // Stamped with the chain's time, it is read at its block time.
        let chainDay = try alice.sendText(peer: bobId, text: "read", now: chain)
        #expect(try chainDay.memos.compactMap { try bob.receive(memo: $0, now: chain + 60) }.count == 1)
    }

    @Test func prekeysStampedByAPhoneDateFarAheadAreReplaced() throws {
        let chain: UInt64 = 1_790_000_000
        let ahead = try ZkwInbox(seed: secureRandom(32), now: chain + 60 * 86_400)
        #expect(try ahead.rotatePrekeysIfDue(now: chain))
        #expect(try !ahead.rotatePrekeysIfDue(now: chain))
        // Up to a day ahead is ordinary clock skew.
        let skewed = try ZkwInbox(seed: secureRandom(32), now: chain + 86_400 - 1)
        #expect(try !skewed.rotatePrekeysIfDue(now: chain))
    }

    @Test func blockTimesMustMatchTheirHeightBeforeAnythingIsDropped() throws {
        let height = 3_600_000
        let expected = try #require(HeightClock.time(at: height))
        // Up to a day either way from what the height says: the server's time is used.
        let near = try #require(ChainClock.reading(chain: expected + 3_600, height: height))
        #expect(near == ChainClock.Reading(time: expected + 3_600, agrees: true))
        #expect(ChainClock.agreed(near) == expected + 3_600)
        #expect(!ChainClock.disagree(near))
        #expect(ChainClock.agreed(ChainClock.reading(chain: expected + ChainClock.tolerance, height: height))
                == expected + ChainClock.tolerance)
        #expect(ChainClock.agreed(ChainClock.reading(chain: expected - ChainClock.tolerance, height: height))
                == expected - ChainClock.tolerance)
        // 22 days ahead, or a day and a second behind: messages use the height's time, nothing
        // that can't be undone runs, and the app warns. No phone date is involved.
        for wrong in [expected + 22 * 86_400, expected - ChainClock.tolerance - 1] {
            let reading = try #require(ChainClock.reading(chain: wrong, height: height))
            #expect(reading == ChainClock.Reading(time: expected, agrees: false))
            #expect(ChainClock.agreed(reading) == nil)
            #expect(ChainClock.disagree(reading))
        }
        // While the chain's time isn't known there is nothing to compare: no time, no warning.
        #expect(ChainClock.reading(chain: nil, height: height) == nil)
        #expect(ChainClock.agreed(nil) == nil)
        #expect(!ChainClock.disagree(nil))
    }

    /// A new profile's first prekeys aren't stamped with the phone's date: the first chain time
    /// replaces them, before any invite is made from them.
    @Test func aNewProfilesFirstPrekeysAreReplacedAtTheFirstChainTime() throws {
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let inbox = try ProfileSession.restoredInbox(try ProfileSession.emptyData(keys: keys).inbox, keys: keys)
        let chain: UInt64 = 1_795_627_200
        #expect(try inbox.rotatePrekeysIfDue(now: chain))
        #expect(try !inbox.rotatePrekeysIfDue(now: chain))
        // An invite made after that is answered at the chain's time.
        let invite = try inbox.createInvite(myAddress: Data("utest1new".utf8), now: chain)
        let other = try ZkwInbox(seed: secureRandom(32), now: chain)
        let first = try other.startFromInvite(invite: invite, myAddress: Data("utest1other".utf8), firstText: "hi", now: chain)
        #expect(try first.memos.compactMap { try inbox.receive(memo: $0, now: chain) }.count == 1)
    }

    @Test func aChainClockWeeksAheadDoesNotEndInvitesAlreadyHandedOut() throws {
        let chain: UInt64 = 1_790_000_000
        // Block times from a light server that is wrong, or lying: 22 days ahead.
        let ahead = chain + 22 * 86_400

        // Erasing what is past its time on that time alone drops a 7-day invite, and the
        // invite's first message can't be read any more.
        let bob = try ZkwInbox(seed: secureRandom(32), now: chain)
        let lostInvite = try bob.createInvite(myAddress: Data("utest1bob".utf8), now: chain)
        try bob.expire(now: ahead)
        let alice = try ZkwInbox(seed: secureRandom(32), now: chain)
        let lost = try alice.startFromInvite(invite: lostInvite, myAddress: Data("utest1alice".utf8), firstText: "hi", now: chain)
        #expect(try lost.memos.compactMap { try bob.receive(memo: $0, now: chain) }.isEmpty)

        // What the app does: a block time 22 days away from what its height says doesn't
        // match, so nothing is erased (`ProfileSession.refreshFromWallet`), and the invite
        // still opens its chat.
        let carol = try ZkwInbox(seed: secureRandom(32), now: chain)
        let keptInvite = try carol.createInvite(myAddress: Data("utest1carol".utf8), now: chain)
        let height = 3_600_000
        let real = try #require(HeightClock.time(at: height))
        let lying = ChainClock.reading(chain: real + (ahead - chain), height: height)
        #expect(ChainClock.agreed(lying) == nil)
        if let agreed = ChainClock.agreed(lying) {
            try carol.expire(now: agreed)
        }
        let dave = try ZkwInbox(seed: secureRandom(32), now: chain)
        let kept = try dave.startFromInvite(invite: keptInvite, myAddress: Data("utest1dave".utf8), firstText: "hi", now: chain)
        #expect(try kept.memos.compactMap { try carol.receive(memo: $0, now: chain) }.count == 1)
    }
}

/// The height clock (`HeightClock`): the chain's time from block height alone, to check the block
/// times a light server supplies.
struct HeightClockTests {
    /// Its anchors are checkpoints the SDK ships, and the newest one the SDK ships is the last.
    /// When an SDK update adds a newer checkpoint, this fails until it is added as an anchor.
    @Test func anchorsAreTheBundledCheckpoints() throws {
        let files = (FileManager.default.enumerator(at: Bundle.main.bundleURL, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension == "json" && $0.deletingLastPathComponent().lastPathComponent == "mainnet" }
        let heights = files.compactMap { Int($0.deletingPathExtension().lastPathComponent) }
        #expect(heights.max() == HeightClock.anchors.last?.height)
        for anchor in HeightClock.anchors {
            let url = try #require(files.first { $0.lastPathComponent == "\(anchor.height).json" })
            let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            #expect(json["height"] as? String == String(anchor.height))
            #expect((json["time"] as? Int).map { UInt64($0) } == anchor.time)
        }
    }

    @Test func theHeightClockFollowsTheBlockSpacing() throws {
        // Exact at the anchors.
        #expect(HeightClock.time(at: 3_390_000) == 1_782_372_852)
        #expect(HeightClock.time(at: 3_565_000) == 1_794_477_230)
        // 25 seconds a block since NU7: a day is 3,456 blocks.
        #expect(HeightClock.time(at: 3_565_000 + 3_456) == 1_794_477_230 + 86_400)
        #expect(HeightClock.elapsed(from: 3_543_404, to: 3_543_406) == 75 + 25)
        #expect(HeightClock.elapsed(from: 3_543_406, to: 3_543_404) == -(75 + 25))
        // Measured Nov 25, 2026: block 3,611,014 near 17:20 UTC.
        let tip = try #require(HeightClock.time(at: 3_611_014))
        #expect(tip > 1_795_627_200 - 3_600 && tip < 1_795_627_200 + 3_600)
        // Later blocks are later; nothing below the oldest anchor.
        var previous: UInt64 = 0
        for height in stride(from: 3_390_000, through: 3_700_000, by: 5_000) {
            let time = try #require(HeightClock.time(at: height))
            #expect(time > previous)
            previous = time
        }
        #expect(HeightClock.time(at: 3_389_999) == nil)
    }

    /// A block time more than a day from its height's time is replaced by it and flagged, so a
    /// server can't move the time a message is read at (and the core's replay records) by weeks.
    @Test func blockTimesFarFromTheHeightAreReplaced() throws {
        let height = 3_600_000
        let expected = try #require(HeightClock.time(at: height))
        let near = try #require(HeightClock.reading(claimed: expected + 3_600, height: height))
        #expect(near.time == expected + 3_600 && !near.mismatch)
        let edge = try #require(HeightClock.reading(claimed: expected + 86_400, height: height))
        #expect(edge.time == expected + 86_400 && !edge.mismatch)
        let ahead = try #require(HeightClock.reading(claimed: expected + 31 * 86_400, height: height))
        #expect(ahead.time == expected && ahead.mismatch)
        let behind = try #require(HeightClock.reading(claimed: expected - 2 * 86_400, height: height))
        #expect(behind.time == expected && behind.mismatch)
        let noClaim = try #require(HeightClock.reading(claimed: nil, height: height))
        #expect(noClaim.time == expected && !noClaim.mismatch)
        #expect(HeightClock.reading(claimed: nil, height: nil) == nil)
    }

    /// A block the clock can't date gives no time at all: the server's word alone is never taken.
    @Test func aBlockTheClockCantDateHasNoTime() throws {
        // No height, or one below the oldest anchor (older than Zignal): whatever the server says.
        #expect(HeightClock.reading(claimed: 42, height: nil) == nil)
        #expect(HeightClock.reading(claimed: 1_795_627_200 + 31 * 86_400, height: 3_389_999) == nil)
        #expect(HeightClock.reading(claimed: nil, height: 1_000_000) == nil)
        // The first height it dates is the oldest anchor's.
        #expect(HeightClock.reading(claimed: nil, height: 3_390_000)?.time == 1_782_372_852)
        // Heights no chain has don't overflow the arithmetic; they have no time either.
        let top = try #require(HeightClock.time(at: HeightClock.maxHeight))
        #expect(top > 1_794_477_230)
        for height in [HeightClock.maxHeight + 1, Int.max, -1, Int.min] {
            #expect(HeightClock.time(at: height) == nil)
            #expect(HeightClock.reading(claimed: 1_795_627_200, height: height) == nil)
        }
        // So the chain's clock has no reading there: nothing is sent, read or dropped on it.
        let below = ChainClock.reading(chain: 1_795_627_200, height: 3_389_999)
        #expect(below == nil)
        #expect(ChainClock.agreed(below) == nil)
        #expect(!ChainClock.disagree(below))
    }
}

/// What the light server says when it refuses a transaction is the server's to choose, so it is
/// never shown as it came (`ServerText`).
struct ServerTextTests {
    @Test func theServersWordsAreShownShortPlainAndAsItsOwn() {
        #expect(ServerText.plain("16: bad-txns-in-belowout") == "16: bad-txns-in-belowout")
        // One line; quotation marks, other alphabets and invisible characters are left out.
        #expect(ServerText.plain("  fee\ttoo \n\n low \u{202E}\u{200B}") == "fee too low")
        #expect(ServerText.plain("say \"hi\" \u{0430}\u{0431}c") == "say hi c")
        // At most 120 characters.
        let long = ServerText.plain(String(repeating: "word ", count: 100))
        #expect(long.count == ServerText.limit + 3 && long.hasSuffix("..."))
        // Named as the server's answer, inside quotation marks.
        #expect(ZignalError.serverRefused("Update your wallet at\nexample.com").errorDescription
                == "The light server didn't accept the message. Its answer: \"Update your wallet at example.com\"")
        #expect(ZignalError.serverRefused(" \n ").errorDescription == "The light server didn't accept the message.")
        // Zignal's own reasons are shown as before.
        #expect(ZignalError.sendRejected("The transaction was not sent.").errorDescription
                == "The network didn't accept the message: The transaction was not sent.")
    }

    /// A refusal because the server has the transaction already means it was sent. The server's
    /// answer to a question about that transaction decides, not the words of the refusal.
    @Test func aTransactionTheServerHasCountsAsSentWhateverItsWords() {
        #expect(ServerText.hasItAlready("-25: duplicate", serverHasIt: true))
        #expect(ServerText.hasItAlready("", serverHasIt: true))
        // It says "already", but about something else: it doesn't have this transaction.
        #expect(!ServerText.hasItAlready("nullifier already in the chain", serverHasIt: false))
        // It couldn't be asked: then its words decide, as before.
        #expect(ServerText.hasItAlready("transaction Already in mempool", serverHasIt: nil))
        #expect(!ServerText.hasItAlready("fee too low", serverHasIt: nil))
    }
}

/// With Tor on, a request that can't get through is never made directly instead, and the app
/// says what happened in plain words (`TorTrouble`).
@MainActor
struct TorTroubleTests {
    @Test func aRequestThatCantGetThroughTorSaysSo() {
        let words = "Zignal couldn't reach the server over Tor. Nothing was sent or fetched another way. Try again in a few minutes, or choose another server under Network."
        #expect(ZignalError.torCantConnect.errorDescription == words)
        #expect(TorTrouble.isTor(TorTrouble.sample))
        #expect(AppModel.describe(TorTrouble.sample) == words)
        // Other errors are described as before.
        #expect(!TorTrouble.isTor(ZignalError.walletNotReady))
        #expect(!TorTrouble.isTor(CancellationError()))
        #expect(AppModel.describe(ZignalError.walletNotReady) == ZignalError.walletNotReady.errorDescription)
    }

    /// A send brings the Tor error wrapped in others; the words are the same.
    @Test func aSendRefusedOverTorSaysSoToo() {
        for error in TorTrouble.wrappedSamples {
            #expect(TorTrouble.isTor(error) && !ServerTrouble.isServer(error))
            #expect(AppModel.describe(error) == ZignalError.torCantConnect.errorDescription)
        }
        #expect(!TorTrouble.isTor(TorTrouble.directSample) && ServerTrouble.isServer(TorTrouble.directSample))
    }
}

/// When the newest block is 30 minutes old and the server has nothing newer, the app says the
/// network looks paused (`NetworkPause`). It is shown and nothing more.
struct NetworkPauseTests {
    @Test func aBlockIsOldAfterThirtyMinutesByThePhonesDate() {
        let time = 1_798_000_000
        #expect(!NetworkPause.blockIsOld(blockTime: time, now: UInt64(time)))
        #expect(!NetworkPause.blockIsOld(blockTime: time, now: UInt64(time) + 30 * 60 - 1))
        #expect(NetworkPause.blockIsOld(blockTime: time, now: UInt64(time) + 30 * 60))
        #expect(NetworkPause.blockIsOld(blockTime: time, now: UInt64(time) + 86_400))
        // A phone whose date is behind the block's never says so; neither does an unknown time.
        #expect(!NetworkPause.blockIsOld(blockTime: time, now: UInt64(time) - 86_400))
        #expect(!NetworkPause.blockIsOld(blockTime: 0, now: UInt64(time)))
        #expect(!NetworkPause.blockIsOld(blockTime: -5, now: UInt64(time)))
    }

    @Test func pausedOnlyWhenTheServerHasNothingNewer() {
        let time = 1_798_000_000
        let later = UInt64(time) + 2 * 3_600
        // The server's newest block is the wallet's newest, and it is two hours old.
        #expect(NetworkPause.paused(scannedHeight: 3_780_000, scannedTime: time, serverTip: 3_780_000, now: later))
        // A server behind the wallet has stopped too.
        #expect(NetworkPause.paused(scannedHeight: 3_780_000, scannedTime: time, serverTip: 3_779_990, now: later))
        // One block ahead: a new block has come.
        #expect(!NetworkPause.paused(scannedHeight: 3_780_000, scannedTime: time, serverTip: 3_780_001, now: later))
        // A wallet that is still catching up.
        #expect(!NetworkPause.paused(scannedHeight: 3_700_000, scannedTime: time, serverTip: 3_780_000, now: later))
        // The newest block is ten minutes old.
        #expect(!NetworkPause.paused(scannedHeight: 3_780_000, scannedTime: time, serverTip: 3_780_000,
                                     now: UInt64(time) + 600))
        // A server that didn't answer, and a wallet that has scanned nothing, say nothing.
        #expect(!NetworkPause.paused(scannedHeight: 3_780_000, scannedTime: time, serverTip: 0, now: later))
        #expect(!NetworkPause.paused(scannedHeight: 0, scannedTime: time, serverTip: 3_780_000, now: later))
    }

    @Test func theWordsSayThatNothingIsLostAndWhatToDo() {
        #expect(NetworkPause.status == "Network paused")
        #expect(NetworkPause.title == "The Zcash network looks paused")
        #expect(NetworkPause.note == "This server has had no new block for more than 30 minutes, going by this phone's date. Your chats and your ZEC are safe. A message sent now waits until blocks come again; if it then shows as not sent, tap it to send it again. If only this server has stopped, another one under Network will be up to date.")
        #expect(NetworkPause.chatHint == "The Zcash network looks paused. A message sent now waits until blocks come again.")
    }
}

/// Blocks keep coming but hold no private transaction for an hour: the app says Zcash's private
/// pool looks frozen (`PoolPause`). It is shown and nothing more.
struct PoolPauseTests {
    @Test func frozenOnlyWhenAnHourOfBlocksHoldsNothingPrivate() {
        #expect(PoolPause.blocks == 144)
        #expect(PoolPause.looksFrozen(blocks: 144, actions: 0))
        // One action is enough to say it isn't.
        #expect(!PoolPause.looksFrozen(blocks: 144, actions: 1))
        // A wallet that has scanned fewer blocks can't tell, and neither can an empty one.
        #expect(!PoolPause.looksFrozen(blocks: 143, actions: 0))
        #expect(!PoolPause.looksFrozen(blocks: 0, actions: 0))
        // The quietest hundred blocks measured (Nov 25, 2026) held 15 such transactions.
        #expect(!PoolPause.looksFrozen(blocks: 144, actions: 15))
    }

    @Test func theWordsSayWhatHappenedAndWhatToDo() {
        #expect(PoolPause.status == "Private pool paused")
        #expect(PoolPause.title == "Zcash's private payments look paused")
        #expect(PoolPause.note == "New blocks are coming, but none in the last hour holds a private payment. Zcash can pause them in an emergency. Your chats are safe on this phone and your ZEC stays where it is, but messages can't go out until the pause ends. Then tap a message that shows as not sent to send it again.")
        #expect(PoolPause.chatHint == "Zcash's private payments look paused. A message sent now probably won't go out.")
        // Not the words for a network that has stopped altogether.
        #expect(PoolPause.status != NetworkPause.status && PoolPause.title != NetworkPause.title)
    }
}

/// A chat from before build 8 suggests a new invite, which brings the stronger encryption
/// (`ProfileSession.suggestsNewChat`). "Not now" puts it off for 7 days.
@MainActor
struct NewChatSuggestionTests {
    @Test func onlyOldChatsSuggestANewInviteAndNotNowIsKept() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        var data = try ProfileSession.emptyData(keys: keys)
        let old = try secureRandom(32)
        let new = Data([2]) + (try secureRandom(66))
        let demo = try secureRandom(32)
        data.contacts = [Contact(id: old, name: "Sam", added: Date()),
                         Contact(id: new, name: "Ana", added: Date()),
                         Contact(id: demo, name: "Demo contact", isDemo: true, added: Date())]
        try store.reset(with: [(data, keys)])
        let session = try await ProfileSession.open(keys: keys, store: store)
        let now = Date(timeIntervalSince1970: 1_798_000_000)
        #expect(session.suggestsNewChat(old, now: now))
        #expect(!session.suggestsNewChat(new, now: now))
        #expect(!session.suggestsNewChat(demo, now: now))
        #expect(!session.suggestsNewChat(try secureRandom(32), now: now))

        session.putOffNewChat(old, now: now)
        #expect(!session.suggestsNewChat(old, now: now))
        #expect(!session.suggestsNewChat(old, now: now.addingTimeInterval(7 * 86_400 - 1)))
        #expect(session.suggestsNewChat(old, now: now.addingTimeInterval(7 * 86_400)))
        // Kept across a lock.
        let again = try await ProfileSession.open(keys: keys, store: store)
        #expect(!again.suggestsNewChat(old, now: now))
    }

    @Test func aContactSavedBeforeThisExistedStillOpens() throws {
        let saved = Data(#"{"id":"AQID","name":"Sam","verified":true,"isDemo":false,"added":700000000}"#.utf8)
        let contact = try JSONDecoder().decode(Contact.self, from: saved)
        #expect(contact.name == "Sam" && contact.verified && contact.newChatAskAfter == nil)
    }
}

/// Chats from before build 8 have a last day (`OlderChats`). After it nothing is written in them;
/// they can still be read, linked and deleted. No other chat changes.
@MainActor
struct OlderChatsEndTests {
    @Test func theDateInTheWordsIsTheDateInTheCode() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let last = Date(timeIntervalSince1970: TimeInterval(OlderChats.end - 1))
        let day = calendar.dateComponents([.year, .month, .day], from: last)
        #expect(day.year == 2027 && day.month == 2 && day.day == 8)
        #expect(OlderChats.lastDay == "February 8, 2027")
        #expect(!OlderChats.haveEnded(at: OlderChats.end - 1) && OlderChats.haveEnded(at: OlderChats.end))
        #expect(OlderChats.rowBefore == "Read-only after February 8, 2027")
    }

    @Test func afterTheLastDayOnlyOlderChatsAreReadOnly() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        var data = try ProfileSession.emptyData(keys: keys)
        let old = try secureRandom(32)
        let new = Data([2]) + (try secureRandom(66))
        let demo = try secureRandom(32)
        data.contacts = [Contact(id: old, name: "Sam", added: Date()),
                         Contact(id: new, name: "Ana", added: Date()),
                         Contact(id: demo, name: "Demo contact", isDemo: true, added: Date())]
        try store.reset(with: [(data, keys)])
        let before = try await ProfileSession.open(keys: keys, store: store)
        #expect(before.canWrite(in: old) && before.canWrite(in: new) && before.canWrite(in: demo))
        #expect(before.olderChatNote(old) == OlderChats.rowBefore)
        #expect(before.olderChatNote(new) == nil && before.olderChatNote(demo) == nil)

        data.olderChatsEnded = true
        try store.reset(with: [(data, keys)])
        let after = try await ProfileSession.open(keys: keys, store: store)
        #expect(after.olderChatEnded(old) && !after.canWrite(in: old))
        #expect(!after.suggestsNewChat(old))
        #expect(after.olderChatNote(old) == OlderChats.rowAfter)
        #expect(after.canWrite(in: new) && after.canWrite(in: demo))
        #expect(!after.olderChatEnded(new) && !after.olderChatEnded(demo))
        // It can still be linked to a new chat with the same person.
        #expect(after.linkableOldChats.map(\.id) == [old])
        // Nothing goes out, and nothing is kept as if it had.
        await after.send("hello", to: old)
        #expect(after.errorText == ZignalError.olderChatEnded.errorDescription)
        #expect(after.messages(with: old).isEmpty)
        // Kept across a save and a lock.
        after.rename(old, to: "Samuel")
        let again = try await ProfileSession.open(keys: keys, store: store)
        #expect(again.olderChatsEnded && !again.canWrite(in: old))
    }
}

/// An iPhone below iOS 26 is told that Zignal will need it (`OlderIOS`). "Not now" puts it off
/// for 30 days.
@MainActor
struct OlderIOSTests {
    @Test func onlyOlderPhonesAreToldAndNotNowIsKept() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        try store.reset(with: [(try ProfileSession.emptyData(keys: keys), keys)])
        let session = try await ProfileSession.open(keys: keys, store: store)
        let now = Date(timeIntervalSince1970: 1_799_000_000)
        #expect(!session.suggestsNewerIOS(now: now, older: false))
        #expect(session.suggestsNewerIOS(now: now, older: true))
        session.putOffNewerIOS(now: now)
        #expect(!session.suggestsNewerIOS(now: now.addingTimeInterval(OlderIOS.pause - 1), older: true))
        #expect(session.suggestsNewerIOS(now: now.addingTimeInterval(OlderIOS.pause), older: true))
        let again = try await ProfileSession.open(keys: keys, store: store)
        #expect(!again.suggestsNewerIOS(now: now, older: true))
    }
}

/// A server that follows other network rules than this app: either Zignal needs an update, or the
/// server missed the last upgrade (`RulesTrouble`).
@MainActor
struct RulesTroubleTests {
    @Test func rulesThisVersionDoesntKnowMeanUpdateZignal() {
        // NU9's number in the drafts of December 2026.
        #expect(RulesTrouble.of(RulesTrouble.sample(found: 0x3d9f_4c21)) == .appIsOld)
        // The one before NU8: the server is behind, not Zignal.
        #expect(RulesTrouble.of(RulesTrouble.sample(found: 0x7719_0ad9)) == .serverIsOld)
        #expect(RulesTrouble.of(ZignalError.walletNotReady) == nil)
        #expect(RulesTrouble.of(CancellationError()) == nil)
    }

    @Test func theWordsSayWhatToDo() {
        #expect(RulesTrouble.appIsOld.status == "Update Zignal")
        #expect(RulesTrouble.appIsOld.smallPrint == nil)
        #expect(RulesTrouble.serverIsOld.status == "The server is out of date")
        #expect(RulesTrouble.serverIsOld.smallPrint?.contains("another server under Network") == true)
        #expect(RulesTrouble.isStatus(.failed("Update Zignal")) && RulesTrouble.isStatus(.failed("The server is out of date")))
        #expect(!RulesTrouble.isStatus(.ready) && !RulesTrouble.isStatus(.failed("Something else")))
        #expect(RulesTrouble.note.contains("Your chats are safe on this phone"))
    }
}

/// A sync that fails because the server can't be reached, or answers with an error, says so
/// in a few words in the wallet row, and small print under it says what that means and what
/// to do (`ServerTrouble`). Tor's own words stay.
@MainActor
struct ServerTroubleTests {
    @Test func aServerThatCantBeReachedSaysSoAndWhatToDo() {
        // The wallet row stays short; the rest is said under it.
        #expect(ServerTrouble.status == "Can't reach the server")
        #expect(ServerTrouble.note == "Your chats and your ZEC are safe, and Zignal keeps trying. If your connection is fine and this lasts, choose another server under Network.")
        #expect(ServerTrouble.isServer(ServerTrouble.sample))
        // Debug builds add the error itself after the words.
        #expect(ServerTrouble.detail(for: ServerTrouble.sample).hasPrefix(ServerTrouble.note))
        // A request that couldn't get through Tor keeps its own words, and other errors theirs.
        #expect(!ServerTrouble.isServer(TorTrouble.sample))
        #expect(!ServerTrouble.isServer(ZignalError.walletNotReady))
        #expect(!ServerTrouble.isServer(CancellationError()))
    }

    /// Blocks are never asked for above the newest one: strict servers refuse the whole range.
    @Test func blocksAreNeverAskedForAboveTheNewestOne() {
        let tip = 3_728_650
        for missing in [1, 2, 99, 100, 101, 299, 300, 301, 5_000] {
            let first = tip - missing + 1
            let wanted = min(tip, first + 99)
            let end = ServerTrouble.lastBlockAsked(from: first, wanted: wanted, newest: tip)
            #expect(end <= tip && end >= wanted)
        }
        // Far from the tip a stream still covers its whole span, or more when more is wanted.
        #expect(ServerTrouble.lastBlockAsked(from: 1_000, wanted: 1_100, newest: tip) == 1_300)
        #expect(ServerTrouble.lastBlockAsked(from: 1_000, wanted: 2_000, newest: tip) == 2_000)
    }

    /// A server that answers but doesn't have the newest block yet isn't called unreachable.
    @Test func aServerThatIsBehindIsNotCalledUnreachable() {
        let behind = ServerTrouble.behindSample
        #expect(ServerTrouble.isServer(behind) && ServerTrouble.isBehind(behind))
        #expect(ServerTrouble.status(for: behind) == "The server is behind")
        #expect(ServerTrouble.detail(for: behind).hasPrefix(ServerTrouble.behindNote))
        #expect(ServerTrouble.isStatus(.failed(ServerTrouble.behindStatus)))
        // Any other failure keeps the words it had.
        #expect(!ServerTrouble.isBehind(ServerTrouble.sample))
        #expect(ServerTrouble.status(for: ServerTrouble.sample) == ServerTrouble.status)
        #expect(ServerTrouble.isStatus(.failed(ServerTrouble.status)))
        #expect(!ServerTrouble.isStatus(.ready) && !ServerTrouble.isStatus(.failed("Something else")))
    }
}

struct FirstReplyTests {
    @Test func aChatWaitsForItsFirstReply() {
        let peer = Data(repeating: 7, count: 32)
        // Messages that only went out, in a block or not: still waiting for a first reply.
        var thread = [ChatMessage.outgoing("hi", to: peer, memos: 1),
                      ChatMessage.outgoing("anyone there?", to: peer, memos: 1)]
        thread[0].status = .delivered
        #expect(FirstReply.isWaiting(thread))
        // One message read from the contact ends the wait, wherever it is in the thread.
        thread.append(ChatMessage.incoming("here", from: peer))
        #expect(!FirstReply.isWaiting(thread))
        #expect(!FirstReply.isWaiting([ChatMessage.incoming("first", from: peer)] + thread))
    }
}

/// The line under each message: when, how many memos, and its status.
struct MessageCaptionTests {
    private func utc() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        return calendar
    }

    @Test func todayShowsTheTimeAndOtherDaysTheDate() throws {
        let calendar = try utc()
        // December 10, 2026, 15:00 UTC.
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 15)))
        func when(_ secondsAgo: TimeInterval) -> MessageCaption.When {
            MessageCaption.when(now.addingTimeInterval(-secondsAgo), now: now, calendar: calendar)
        }
        #expect(when(3_600) == .time)
        #expect(when(15 * 3_600) == .time)             // midnight, the day's first second
        #expect(when(15 * 3_600 + 1) == .dayAndTime)   // yesterday's last second
        #expect(when(30 * 86_400) == .dayAndTime)
        #expect(when(400 * 86_400) == .dateAndTime)
    }

    @Test func everyMessageSaysHowManyMemosAndItsStatus() {
        let peer = Data(repeating: 7, count: 32)
        #expect(MessageCaption.memos(0) == nil)
        #expect(MessageCaption.memos(1) == "1 memo")
        #expect(MessageCaption.memos(3) == "3 memos")

        var sent = ChatMessage.outgoing("hi", to: peer, memos: 2)
        sent.status = .sending
        #expect(MessageCaption.status(sent, network: true, waitingForReply: false) == "sending")
        sent.status = .sent
        #expect(MessageCaption.status(sent, network: true, waitingForReply: true) == "sent")
        sent.status = .delivered
        #expect(MessageCaption.status(sent, network: true, waitingForReply: true) == "sent, waiting for a first reply")
        #expect(MessageCaption.status(sent, network: true, waitingForReply: false) == "delivered")
        #expect(MessageCaption.text(sent, network: true, waitingForReply: false).hasSuffix(", 2 memos, delivered"))
        sent.status = .failed
        #expect(MessageCaption.status(sent, network: true, waitingForReply: false) == "not sent")
        #expect(MessageCaption.whenAndMemos(sent).hasSuffix(", 2 memos"))
        // The demo contact's messages never touch the network: no status on the ones going out.
        #expect(MessageCaption.status(sent, network: false, waitingForReply: false) == nil)

        let received = ChatMessage.incoming("hello", from: peer, memos: 3)
        #expect(received.memoCount == 3)
        #expect(MessageCaption.status(received, network: true, waitingForReply: false) == "received")
        #expect(MessageCaption.text(received, network: true, waitingForReply: false).hasSuffix(", 3 memos, received"))
        // A message received before the count was kept: no memo count, still a status.
        let older = MessageCaption.text(ChatMessage.incoming("old", from: peer), network: true, waitingForReply: false)
        #expect(older.hasSuffix(", received"))
        #expect(!older.contains("memo"))
    }

    @Test func aMemoSaysHowManyPartsItsMessageHas() {
        var memo = Data(repeating: 0, count: 512)
        memo.replaceSubrange(0..<5, with: [0xFF, 0x5A, 0x57, 0x02, 0x10])
        memo[14] = 3
        #expect(ZkwMemo.parts(memo) == 3)
        memo[14] = 15
        #expect(ZkwMemo.parts(memo) == 15)
        memo[14] = 0
        #expect(ZkwMemo.parts(memo) == nil)
        memo[14] = 16
        #expect(ZkwMemo.parts(memo) == nil)
        // Not a zkw envelope.
        #expect(ZkwMemo.parts(Data(repeating: 3, count: 512)) == nil)
        #expect(ZkwMemo.parts(Data()) == nil)
    }

    @Test func messagesSavedBeforeTheDayWasKeptStillOpen() throws {
        var message = ChatMessage.outgoing("hi", to: Data(repeating: 7, count: 32), memos: 1)
        let plain = try JSONEncoder().encode(message)
        var object = try #require(JSONSerialization.jsonObject(with: plain) as? [String: Any])
        #expect(object["taggedAt"] == nil)   // not written when there is none, as before
        let older = try JSONDecoder().decode(ChatMessage.self, from: plain)
        #expect(older.taggedAt == nil)
        #expect(older.id == message.id)

        message.taggedAt = 1_800_000_000
        let kept = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
        #expect(kept.taggedAt == 1_800_000_000)
        object["taggedAt"] = 1_800_000_000
        let added = try JSONDecoder().decode(ChatMessage.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(added.taggedAt == 1_800_000_000)
    }
}

struct WalletSettingsTests {
    @Test func parsesServers() {
        #expect(WalletSettings.Server("zec.rocks") == WalletSettings.Server(host: "zec.rocks", port: 443))
        #expect(WalletSettings.Server(" LWD1.zcash-infra.com:9067 \n") == WalletSettings.Server(host: "lwd1.zcash-infra.com", port: 9067))
        #expect(WalletSettings.Server("127.0.0.1:9067") == WalletSettings.Server(host: "127.0.0.1", port: 9067))
    }

    @Test(arguments: ["", ":443", "host:", "host:0", "host:65536", "a:b:c", "https://zec.rocks",
                      "zec.rocks/path", "zec rocks", "zec.rocks:44 3", "zéc.rocks", "[::1]:443"])
    func rejectsAnythingElse(text: String) {
        #expect(WalletSettings.Server(text) == nil)
    }

    @Test func newProfilesHaveTorOnAndKnownServers() {
        #expect(WalletSettings.standard.torEnabled)
        // A profile file without wallet settings is from before Tor was on by default: Tor off.
        #expect(!WalletSettings.savedBeforeTorDefault.torEnabled)
        #expect(WalletSettings.savedBeforeTorDefault.servers == WalletSettings.standard.servers)
        #expect(WalletSettings.standard.servers.first == WalletSettings.Server(host: "zec.rocks", port: 443))
        #expect(WalletSettings.standard.servers.allSatisfy { WalletSettings.Server($0.label) == $0 })
    }

    @Test func defaultServersComeFromThreeOperators() {
        let servers = WalletSettings.defaultServers
        #expect(Set(servers).count == servers.count)
        #expect(servers.allSatisfy { $0.port == 443 })
        let operators = Set(servers.map { $0.host.split(separator: ".").suffix(2).joined(separator: ".") })
        #expect(operators == ["zec.rocks", "stardust.rest", "cakewallet.com"])
    }

    @Test func olderProfileFilesHaveNoWalletFields() throws {
        let old = Data(#"{"version":1,"inbox":"AQ==","contacts":[],"messages":[]}"#.utf8)
        let data = try JSONDecoder().decode(ProfileData.self, from: old)
        #expect(data.walletRestored == nil)
        #expect(data.walletSettings == nil)
        #expect(data.processedTransactions == nil)
        #expect(data.preparedNoteValue == nil)
    }
}

struct RestoreStartTests {
    /// Fixed offsets, so the result doesn't depend on where the tests run.
    private func fixedCalendar(hoursFromUTC: Int) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: hoursFromUTC * 3600))
        return calendar
    }

    @Test(arguments: [-12, 0, 14])
    func startsAtTheBeginningOfTheDayBefore(hoursFromUTC: Int) throws {
        let calendar = try fixedCalendar(hoursFromUTC: hoursFromUTC)
        let picked = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 23, minute: 59)))
        let start = RestoreStart.date(for: picked, calendar: calendar)
        #expect(start == calendar.date(from: DateComponents(year: 2026, month: 11, day: 11)))
        // A wallet made in the first second of the picked day is still scanned from before it.
        let firstSecond = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, second: 1)))
        #expect(start < firstSecond)
    }

    /// Picking the day of the newest bundled checkpoint (block 3,565,000, mined
    /// 2026-11-12 09:53:50 UTC) never starts a restore at that checkpoint.
    @Test(arguments: [-12, 0, 14])
    func thePickedDaysCheckpointIsNeverTheStart(hoursFromUTC: Int) throws {
        let calendar = try fixedCalendar(hoursFromUTC: hoursFromUTC)
        let checkpointTime = Date(timeIntervalSince1970: 1_794_477_230)
        let pickedThatDay = calendar.date(bySettingHour: 23, minute: 0, second: 0, of: checkpointTime) ?? checkpointTime
        #expect(RestoreStart.date(for: pickedThatDay, calendar: calendar) < checkpointTime)
    }
}

struct BundledCheckpointTests {
    /// The checkpoint this fork adds (block 3,565,000, after NU7) ships inside the app with the
    /// fields the SDK reads. Its values were fetched from two separate operators and matched.
    @Test func recentCheckpointShipsWithTheApp() throws {
        let files = FileManager.default.enumerator(at: Bundle.main.bundleURL, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { $0.lastPathComponent == "3565000.json" && $0.deletingLastPathComponent().lastPathComponent == "mainnet" }
        let url = try #require(files?.first)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(json["network"] as? String == "main")
        #expect(json["height"] as? String == "3565000")
        #expect(json["hash"] as? String == "0000000000d850f57b9940a21e5865ed268fbb14ce7a48c8726a7e9bb3d3304f")
        #expect(json["time"] as? Int == 1_794_477_230)
        for tree in ["saplingTree", "orchardTree", "ironwoodTree"] {
            let hex = try #require(json[tree] as? String)
            #expect(!hex.isEmpty && hex.allSatisfy(\.isHexDigit))
        }
    }
}

struct ChatReadinessTests {
    @Test func readyWhenEnoughPreparedNotesAreSpendable() {
        #expect(ChatReadiness.assess(spendable: 400_000, pending: 0, preparedNoteValue: 100_000) == .ready(messages: 4))
    }

    @Test func waitsWhileRecentMessagesLockPreparedNotes() {
        // Five notes of 100,000: two spendable, three locked until their change confirms.
        #expect(ChatReadiness.assess(spendable: 200_000, pending: 300_000, preparedNoteValue: 100_000) == .confirming)
    }

    @Test func suggestsASplitOnlyWhenItHelps() {
        #expect(ChatReadiness.assess(spendable: 500_000, pending: 0, preparedNoteValue: nil) == .prepare)
        // Prepared notes worn down by fees: two left, nothing confirming.
        #expect(ChatReadiness.assess(spendable: 200_000, pending: 0, preparedNoteValue: 100_000) == .prepare)
    }

    @Test func confirmingFundsWaitBeforeSplitting() {
        #expect(ChatReadiness.assess(spendable: 0, pending: 900_000, preparedNoteValue: nil) == .confirming)
    }

    @Test func tooLittleToSplitNamesTheMinimum() {
        #expect(ChatReadiness.assess(spendable: 50_000, pending: 0, preparedNoteValue: nil) == .notEnough(minimum: 105_000))
    }

    @Test func postageIsReadyWithoutASplit() {
        for total: Int64 in [20_000, 50_000, 100_000] {
            #expect(ChatReadiness.assess(spendable: total, pending: 0, preparedNoteValue: nil, postage: [total]) == .ready(messages: 5))
            #expect(ChatReadiness.assess(spendable: 0, pending: total, preparedNoteValue: nil, postage: [total]) == .confirming)
        }
        // Mostly used up, or topped up from elsewhere: as without postage.
        #expect(ChatReadiness.assess(spendable: 4_000, pending: 0, preparedNoteValue: nil, postage: [20_000]) == .notEnough(minimum: 105_000))
        #expect(ChatReadiness.assess(spendable: 60_000, pending: 0, preparedNoteValue: nil, postage: [20_000]) == .notEnough(minimum: 105_000))
        #expect(ChatReadiness.assess(spendable: 300_000, pending: 0, preparedNoteValue: nil, postage: [20_000]) == .prepare)
    }
}

struct PrepareSplitTests {
    @Test func feeCountsTheLargerOfSpendsAndOutputs() {
        #expect(PrepareSplit.fee(spends: 1, outputs: 1) == 2_000)
        #expect(PrepareSplit.fee(spends: 1, outputs: 5) == 5_000)
        // The Oct 27 split that spent 11 notes into 10 cost 55,000 zatoshis at 5,000 per action.
        #expect(PrepareSplit.fee(spends: 11, outputs: 10) == 11_000)
    }

    @Test func theFeeIsZip2009s() {
        // 1,000 zatoshis per action since mainnet block 3,590,000; a one-memo message is two.
        #expect(PrepareSplit.feePerAction == 1_000)
        #expect(PrepareSplit.fee(spends: 1, outputs: 2) == 2_000)
        #expect(PaymentRequest.zec(PrepareSplit.fee(spends: 1, outputs: 2)) == "0.00002")
    }

    @Test func changeIsAtLeastAsLargeAsEachNote() {
        let each = PrepareSplit.noteValue(spendable: 900_000, count: 5, fee: 5_000)
        #expect(each == 179_000)
        #expect(900_000 - 4 * each - 5_000 >= each)
    }

    @Test func minimumCoversNotesAndFee() {
        #expect(PrepareSplit.minimum(count: 5) == 105_000)
        #expect(PrepareSplit.minimum(count: 10) == 210_000)
    }
}

struct WalletWipeTests {
    @Test func aliasIsStableAndDiffersPerProfile() throws {
        let secret = try secureRandom(32)
        let one = try ProfileKeyset(secret: secret)
        let again = try ProfileKeyset(secret: secret)
        let other = try ProfileKeyset(secret: secureRandom(32))
        #expect(one.walletAlias.count == 16)
        #expect(one.walletAlias == again.walletAlias)
        #expect(one.walletAlias != other.walletAlias)
    }

    /// After a silent wipe, the wiped profile's file is gone, replaced by filler of the same
    /// size, and the open profile is untouched.
    @Test func wipeLeavesOnlyTheOpenProfilesFile() throws {
        let store = try makeTempStore()
        let real = try ProfileKeyset(secret: secureRandom(32))
        let decoy = try ProfileKeyset(secret: secureRandom(32))
        try store.reset(with: [(ProfileSession.emptyData(keys: real), real),
                               (ProfileSession.emptyData(keys: decoy), decoy)])
        let before = try fileNames(store)
        let decoyData = try store.load(decoy)

        let realBefore = try Data(contentsOf: store.fileURL(for: real))

        try store.removeOthers(keeping: decoy)

        // Same names as before: finishing a wipe renames nothing. The wiped profile's file is
        // filler now and can't be opened.
        let after = try fileNames(store)
        #expect(after == before)
        #expect(try Data(contentsOf: store.fileURL(for: real)) != realBefore)
        #expect((try? store.load(real)) == nil)
        #expect(try store.load(decoy) == decoyData)
        let sizes = Set(try after.map {
            try FileManager.default.attributesOfItem(atPath: store.directory.appending(path: $0).path)[.size] as? Int
        })
        #expect(sizes.count == 1)
    }

    /// After a silent wipe, only the open profile's wallet files may remain.
    @Test func wipeLeavesOnlyTheOpenProfilesWallet() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "zignal-wallet-\(UUID().uuidString)",
                                                    directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let keep = "aaaaaaaaaaaaaaaa", wiped = "bbbbbbbbbbbbbbbb"
        for alias in [keep, wiped] {
            try Data("db".utf8).write(to: root.appending(path: "c_\(alias)_data.db"))
            try Data("wal".utf8).write(to: root.appending(path: "c_\(alias)_data.db-wal"))
            let cache = root.appending(path: "c_\(alias)_fs_cache", directoryHint: .isDirectory)
            try fm.createDirectory(at: cache, withIntermediateDirectories: true)
            try Data("block".utf8).write(to: cache.appending(path: "1.block"))
            try fm.createSymbolicLink(at: root.appending(path: "c_\(alias)_sapling-spend.params"),
                                      withDestinationURL: root.appending(path: "missing.params"))
        }
        WalletFiles.removeWallets(except: keep, root: root)
        let left = try fm.contentsOfDirectory(atPath: root.path).sorted()
        #expect(left == ["c_\(keep)_data.db", "c_\(keep)_data.db-wal", "c_\(keep)_fs_cache",
                         "c_\(keep)_sapling-spend.params"])
    }

    /// The SDK keeps one preference per wallet; after a silent wipe only the open profile's
    /// remain, and unrelated preferences are untouched.
    @Test func wipeLeavesOnlyTheOpenProfilesSDKSettings() throws {
        let suite = "zignal-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keep = "aaaaaaaaaaaaaaaa", wiped = "bbbbbbbbbbbbbbbb"
        defaults.set("1.0", forKey: "ud_fixWitnessesLastVersionCall_c_\(keep)")
        defaults.set("1.0", forKey: "ud_fixWitnessesLastVersionCall_c_\(wiped)")
        defaults.set(1, forKey: "c_\(wiped)_someFutureSetting")
        defaults.set(true, forKey: "installed")
        defaults.set("x", forKey: "abc_c_short")

        WalletFiles.removeSDKDefaults(except: keep, defaults: defaults)

        #expect(defaults.string(forKey: "ud_fixWitnessesLastVersionCall_c_\(keep)") == "1.0")
        #expect(defaults.object(forKey: "ud_fixWitnessesLastVersionCall_c_\(wiped)") == nil)
        #expect(defaults.object(forKey: "c_\(wiped)_someFutureSetting") == nil)
        #expect(defaults.bool(forKey: "installed"))
        #expect(defaults.string(forKey: "abc_c_short") == "x")
    }

    /// Older versions let the SDK keep one setting per wallet in the app's preferences, which
    /// go into device backups. Launch removes all of them and nothing else.
    @Test func olderSDKSettingsAreRemovedAtLaunch() throws {
        let suite = "zignal-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("1.0", forKey: "ud_fixWitnessesLastVersionCall_c_aaaaaaaaaaaaaaaa")
        defaults.set("1.0", forKey: "ud_fixWitnessesLastVersionCall_c_bbbbbbbbbbbbbbbb")
        defaults.set(true, forKey: "installed")
        defaults.set("x", forKey: "abc_c_short")

        WalletFiles.removeAllSDKDefaults(defaults: defaults)

        #expect(defaults.object(forKey: "ud_fixWitnessesLastVersionCall_c_aaaaaaaaaaaaaaaa") == nil)
        #expect(defaults.object(forKey: "ud_fixWitnessesLastVersionCall_c_bbbbbbbbbbbbbbbb") == nil)
        #expect(defaults.bool(forKey: "installed"))
        #expect(defaults.string(forKey: "abc_c_short") == "x")
    }

    /// A wipe counts as finished only when nothing but the open profile's wallet is left.
    @Test func walletFolderCheckSeesLeftovers() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "zignal-wallet-\(UUID().uuidString)",
                                                    directoryHint: .isDirectory)
        #expect(WalletFiles.holdsOnly("aaaaaaaaaaaaaaaa", root: root)) // no folder yet
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data("db".utf8).write(to: root.appending(path: "c_aaaaaaaaaaaaaaaa_data.db"))
        #expect(WalletFiles.holdsOnly("aaaaaaaaaaaaaaaa", root: root))
        // Hidden system names aren't wallet files and don't keep a wipe pending forever.
        try Data().write(to: root.appending(path: ".DS_Store"))
        #expect(WalletFiles.holdsOnly("aaaaaaaaaaaaaaaa", root: root))
        try Data("db".utf8).write(to: root.appending(path: "c_bbbbbbbbbbbbbbbb_data.db"))
        #expect(!WalletFiles.holdsOnly("aaaaaaaaaaaaaaaa", root: root))
    }

    /// A wipe cut short after its filler was written leaves three files. Finishing it ends
    /// with the usual two, and running it again changes nothing that can be told apart.
    @Test func anInterruptedWipeFinishesWithTheUsualTwoFiles() throws {
        let store = try makeTempStore()
        let real = try ProfileKeyset(secret: secureRandom(32))
        let decoy = try ProfileKeyset(secret: secureRandom(32))
        try store.reset(with: [(ProfileSession.emptyData(keys: real), real),
                               (ProfileSession.emptyData(keys: decoy), decoy)])
        let decoyData = try store.load(decoy)
        let size = try Data(contentsOf: store.fileURL(for: decoy)).count
        // As if the app stopped right after writing the filler, before deleting anything.
        let extra = try secureRandom(16).map { String(format: "%02x", $0) }.joined()
        try secureRandom(size).write(to: store.directory.appending(path: extra))
        let three = try fileNames(store)
        #expect(three.count == 3)

        try store.removeOthers(keeping: decoy)
        let two = try fileNames(store)
        #expect(two.count == 2)
        #expect(Set(two).isSubset(of: Set(three))) // no new names
        #expect((try? store.load(real)) == nil)
        #expect(try store.load(decoy) == decoyData)

        try store.removeOthers(keeping: decoy)
        #expect(try fileNames(store) == two) // the same two names again
        #expect(try store.load(decoy) == decoyData)
    }
}

/// The record that a panic wipe still has to be finished lives in the open profile's own data.
@MainActor
struct WipePendingTests {
    @Test func wipePendingSurvivesSavesUntilCleared() async throws {
        let store = try makeTempStore()
        let real = try ProfileKeyset(secret: secureRandom(32))
        let decoy = try ProfileKeyset(secret: secureRandom(32))
        try store.reset(with: [(ProfileSession.emptyData(keys: real), real),
                               (ProfileSession.emptyData(keys: decoy), decoy)])
        #expect(try !store.wipePending(for: decoy))

        try store.setWipePending(true, for: decoy)
        #expect(try store.wipePending(for: decoy))
        #expect(try !store.wipePending(for: real))

        // Opening the profile and saving from the session keeps the record.
        let session = try await ProfileSession.open(keys: decoy, store: store)
        await session.updateWalletSettings(WalletSettings(servers: [.init(host: "lwd.example.net", port: 9067)],
                                                          torEnabled: true))
        #expect(try store.wipePending(for: decoy))
        session.close()

        try store.setWipePending(false, for: decoy)
        #expect(try !store.wipePending(for: decoy))
        #expect(try store.load(decoy)?.wipePending == nil)
        #expect(try store.load(decoy)?.walletSettings?.torEnabled == true)
    }

    /// A wipe counts as finished only after two unlocks in a row find nothing left; a pass
    /// that finds something starts the count again, and a locked profile records nothing.
    @Test func aWipeIsFinishedAfterTwoCleanPasses() async throws {
        let store = try makeTempStore()
        let real = try ProfileKeyset(secret: secureRandom(32))
        let decoy = try ProfileKeyset(secret: secureRandom(32))
        try store.reset(with: [(ProfileSession.emptyData(keys: real), real),
                               (ProfileSession.emptyData(keys: decoy), decoy)])
        try store.setWipePending(true, for: decoy)

        var session = try await ProfileSession.open(keys: decoy, store: store)
        session.recordWipePass(clean: true)
        #expect(try store.load(decoy)?.wipePending == true)
        #expect(try store.load(decoy)?.wipeCleanPasses == 1)
        session.recordWipePass(clean: false)
        #expect(try store.load(decoy)?.wipePending == true)
        #expect(try store.load(decoy)?.wipeCleanPasses == nil)
        session.recordWipePass(clean: true)
        session.close()
        session.recordWipePass(clean: true) // locked: ignored
        #expect(try store.load(decoy)?.wipeCleanPasses == 1)

        session = try await ProfileSession.open(keys: decoy, store: store)
        session.recordWipePass(clean: true)
        #expect(try store.load(decoy)?.wipePending == nil)
        #expect(try store.load(decoy)?.wipeCleanPasses == nil)
        #expect(try !store.wipePending(for: decoy))
        session.close()
    }
}

/// A wallet stopped on lock may still be finishing a step; the wipe waits for it.
@MainActor
struct WalletShutdownTests {
    final class Flag { var isSet = false }

    @Test func waitsForStoppedWalletsToFinish() async {
        let finished = Flag()
        WalletShutdown.begin {
            try? await Task.sleep(for: .milliseconds(100))
            finished.isSet = true
        }
        #expect(WalletShutdown.isBusy)
        let settled = await WalletShutdown.waitForAll(timeout: .seconds(5))
        #expect(settled)
        #expect(finished.isSet)
        #expect(!WalletShutdown.isBusy)
    }

    @Test func givesUpAfterTheTimeout() async {
        WalletShutdown.begin { _ = try? await Task.sleep(for: .milliseconds(500)) }
        let settled = await WalletShutdown.waitForAll(timeout: .milliseconds(50))
        #expect(!settled)
        await WalletShutdown.waitForAll(timeout: .seconds(5))
        #expect(!WalletShutdown.isBusy)
    }

    /// Settings changes can outlast a lock and still write wallet files, so a wipe waits for
    /// them too, and a failed one doesn't leave the wipe waiting.
    @Test func trackedSettingsWorkCountsAsWindingDown() async {
        struct Refused: Error {}
        let finished = Flag()
        let work = Task { @MainActor in
            await WalletShutdown.track {
                try? await Task.sleep(for: .milliseconds(100))
                finished.isSet = true
            }
        }
        await Task.yield()
        let settled = await WalletShutdown.waitForAll(timeout: .seconds(5))
        #expect(settled)
        #expect(finished.isSet)
        await work.value

        await #expect(throws: Refused.self) {
            try await WalletShutdown.track { throw Refused() }
        }
        #expect(await WalletShutdown.waitForAll(timeout: .seconds(5)))
    }
}

@MainActor
struct WalletSessionTests {
    @Test func settingsPersistAndNewProfilesSaveTorOn() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        try store.reset(with: [(ProfileSession.emptyData(keys: keys), keys)])
        #expect(try store.load(keys)?.walletSettings == WalletSettings.standard)

        let session = try await ProfileSession.open(keys: keys, store: store)
        #expect(session.walletSettings == .standard)
        #expect(session.walletSettings.torEnabled)
        let own = WalletSettings(servers: [.init(host: "lwd.example.net", port: 9067)], torEnabled: true)
        await session.updateWalletSettings(own)
        #expect(try store.load(keys)?.walletSettings == own)
        let reopened = try await ProfileSession.open(keys: keys, store: store)
        #expect(reopened.walletSettings == own)

        await reopened.updateWalletSettings(.standard)
        #expect(try store.load(keys)?.walletSettings == WalletSettings.standard)
        // An empty server list is never saved.
        await reopened.updateWalletSettings(WalletSettings(servers: [], torEnabled: true))
        #expect(reopened.walletSettings == .standard)
    }

    /// A profile saved before Tor was on by default has no wallet settings in its file. It keeps
    /// Tor off, as it had, and its choice is saved from then on; turning Tor on still works.
    @Test func aProfileFromBeforeKeepsTorOff() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        var older = try ProfileSession.emptyData(keys: keys)
        older.walletSettings = nil
        try store.reset(with: [(older, keys)])

        let session = try await ProfileSession.open(keys: keys, store: store)
        #expect(session.walletSettings == .savedBeforeTorDefault)
        #expect(!session.walletSettings.torEnabled)
        // Whatever the file holds now (nothing, or the setting it had), it still means Tor off.
        let saved = try store.load(keys)?.walletSettings ?? .savedBeforeTorDefault
        #expect(!saved.torEnabled)
        let reopened = try await ProfileSession.open(keys: keys, store: store)
        #expect(!reopened.walletSettings.torEnabled)

        await reopened.updateWalletSettings(.standard)
        #expect(try store.load(keys)?.walletSettings?.torEnabled == true)
    }

    /// A profile whose file isn't on the phone starts again with the new-profile settings: its
    /// old choice was in that file.
    @Test func aProfileWithoutItsFileStartsWithTorOn() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let session = try await ProfileSession.open(keys: keys, store: store)
        #expect(session.walletSettings == .standard)
        #expect(try store.load(keys)?.walletSettings == WalletSettings.standard)
    }

    @Test func restoredFlagIsSavedOnlyForRestoredProfiles() async throws {
        let store = try makeTempStore()
        let fresh = try ProfileKeyset(secret: secureRandom(32))
        let restored = try ProfileKeyset(secret: secureRandom(32))
        try store.reset(with: [(ProfileSession.emptyData(keys: fresh), fresh),
                               (ProfileSession.emptyData(keys: restored, restored: true), restored)])
        _ = try await ProfileSession.open(keys: fresh, store: store)
        _ = try await ProfileSession.open(keys: restored, store: store)
        #expect(try store.load(fresh)?.walletRestored == nil)
        #expect(try store.load(restored)?.walletRestored == true)
    }

    @Test func interruptedSendShowsAsFailedAndKeepsItsMemos() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        var data = try ProfileSession.emptyData(keys: keys)
        let peer = try secureRandom(32)
        let memos = [Data([0xFF]) + (try secureRandom(511))]
        var message = ChatMessage.outgoing("hello", to: peer, memos: 1)
        message.status = .sending
        message.pendingMemos = memos
        data.contacts = [Contact(id: peer, name: "Contact", added: Date())]
        data.messages = [message]
        try store.reset(with: [(data, keys)])

        let session = try await ProfileSession.open(keys: keys, store: store)
        let reloaded = try #require(session.messages.first)
        #expect(reloaded.status == .failed)
        #expect(reloaded.interrupted == true)
        #expect(reloaded.pendingMemos == memos)
        #expect(try store.load(keys)?.messages.first?.status == .failed)
    }

    @Test func realChatsWaitForTheWallet() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        try store.reset(with: [(ProfileSession.emptyData(keys: keys), keys)])
        let session = try await ProfileSession.open(keys: keys, store: store)
        let before = try store.load(keys)

        // No wallet in tests: nothing is encrypted, saved or sent.
        let started = await session.acceptInvite("zignal:AAAA", firstText: "hi")
        #expect(started == nil)
        #expect(session.errorText == ZignalError.walletNotReady.errorDescription)
        #expect(session.contacts.isEmpty)
        let prepared = await session.prepareForChatting()
        #expect(!prepared)
        await #expect(throws: ZignalError.self) { try await session.makeInvite() }
        #expect(try store.load(keys) == before)
    }
}

@MainActor
struct WalletDateTests {
    /// After restoring a phone backup the profile's file isn't there (backups never hold it).
    /// The profile opens empty and its wallet waits for a date, instead of starting at the
    /// chain tip and missing the funds it has.
    @Test func aProfileWithoutItsFileAsksForTheWalletDate() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let session = try await ProfileSession.open(keys: keys, store: store)
        #expect(session.walletDateNeeded)
        #expect(session.walletCreated == nil)
        // Opened again before a date is picked: it still asks.
        let again = try await ProfileSession.open(keys: keys, store: store)
        #expect(again.walletDateNeeded)

        let picked = Date(timeIntervalSince1970: 1_790_000_000)
        await session.setWalletStart(date: picked, height: nil)
        #expect(!session.walletDateNeeded)
        #expect(session.walletCreated == picked)
        let saved = try #require(try store.load(keys))
        #expect(saved.walletRestored == true)
        #expect(saved.walletCreated == picked)
        #expect(saved.walletDateNeeded == nil)
        #expect(saved.walletStartHeight == nil)

        // A profile made at setup never asks.
        let other = try ProfileKeyset(secret: secureRandom(32))
        try store.reset(with: [(ProfileSession.emptyData(keys: other), other)])
        let fromSetup = try await ProfileSession.open(keys: other, store: store)
        #expect(!fromSetup.walletDateNeeded)
    }

    /// A block height typed instead of a date is kept with the profile, and the wallet starts
    /// from it; the date stays empty.
    @Test func aTypedBlockHeightIsKeptWithTheProfile() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let session = try await ProfileSession.open(keys: keys, store: store)
        await session.setWalletStart(date: nil, height: 3_550_000)
        #expect(!session.walletDateNeeded)
        #expect(session.walletStartHeight == 3_550_000)
        let saved = try #require(try store.load(keys))
        #expect(saved.walletRestored == true)
        #expect(saved.walletCreated == nil)
        #expect(saved.walletStartHeight == 3_550_000)
        let reopened = try await ProfileSession.open(keys: keys, store: store)
        #expect(reopened.walletStartHeight == 3_550_000)
        #expect(!reopened.walletDateNeeded)
    }

    /// With nothing entered, a restored wallet starts at October 1, 2026, never at today.
    @Test func thePickersStartBeforeAnyZignalWallet() {
        let first = Calendar(identifier: .gregorian)
            .dateComponents([.year, .month, .day], from: WalletDates.zignalFirst)
        #expect(first.year == 2026 && first.month == 10 && first.day == 1)
        #expect(WalletDates.earliest < WalletDates.zignalFirst)
        #expect(WalletDates.zignalFirst < Date())
    }

    /// A restored profile's Network settings can be changed before "Find my funds", so its
    /// first sync already uses the chosen server and Tor setting.
    @Test func networkSettingsCanBeChangedBeforeTheWalletStarts() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let session = try await ProfileSession.open(keys: keys, store: store)
        #expect(session.walletDateNeeded)
        let chosen = WalletSettings(servers: [WalletSettings.Server(host: "node.example", port: 9067)],
                                    torEnabled: false)
        await session.updateWalletSettings(chosen)
        #expect(session.walletSettings == chosen)
        #expect(session.wallet == nil)
        #expect(session.walletDateNeeded)
        let saved = try #require(try store.load(keys))
        #expect(saved.walletSettings == chosen)
    }
}

/// Where a restored wallet starts: a typed block height, a picked date, both or neither.
struct WalletStartTests {
    /// A stand-in for the SDK's date estimate: a block every 75 seconds from a known checkpoint
    /// (3,390,000, June 25, 2026).
    private static func estimate(_ date: Date) -> Int {
        3_390_000 + Int((date.timeIntervalSince1970 - 1_782_372_852) / 75)
    }

    private static func start(_ date: Date?, _ height: Int?) -> Int {
        WalletStart.birthday(for: RestorePoint(date: date, height: height), estimate: estimate)
    }

    @Test func theEarlierOfHeightAndDateIsWhereScanningStarts() {
        let oct15 = Date(timeIntervalSince1970: 1_792_022_400) // 2026-10-15 00:00 UTC
        let fromDate = Self.estimate(RestoreStart.date(for: oct15))
        #expect(Self.start(oct15, nil) == fromDate)
        // A typed height: one block earlier, so funds in that very block are found.
        #expect(Self.start(nil, 3_550_000) == 3_549_999)
        // Both: whichever is earlier.
        #expect(Self.start(oct15, 3_600_000) == fromDate)
        #expect(Self.start(oct15, 3_400_000) == 3_399_999)
        // Neither: October 1, 2026, which is before October 15.
        let neither = Self.start(nil, nil)
        #expect(neither == Self.estimate(RestoreStart.date(for: WalletDates.zignalFirst)))
        #expect(neither < fromDate)
        // Never below Sapling activation.
        #expect(Self.start(nil, WalletStart.earliestHeight) == WalletStart.earliestHeight)
    }

    @Test func typedBlockHeightsAreCheckedBeforeUse() {
        let now = Date(timeIntervalSince1970: 1_794_960_000) // 2026-11-18 00:00 UTC
        #expect(WalletStart.check("", now: now) == .empty)
        #expect(WalletStart.check("   ", now: now) == .empty)
        #expect(WalletStart.check("3,543,405", now: now) == .valid(3_543_405))
        #expect(WalletStart.check("3 500 000", now: now) == .valid(3_500_000))
        #expect(WalletStart.check("3.500.000", now: now) == .valid(3_500_000))
        #expect(WalletStart.check("12ab", now: now) == .notANumber)
        #expect(WalletStart.check("-5", now: now) == .notANumber)
        #expect(WalletStart.check("3'500'000", now: now) == .valid(3_500_000))
        // Digits from other keyboards count (Arabic-Indic here); other number signs don't.
        #expect(WalletStart.check("\u{0663}\u{0665}\u{0660}\u{0660}\u{0660}\u{0660}\u{0660}", now: now) == .valid(3_500_000))
        #expect(WalletStart.check("\u{5341}", now: now) == .notANumber)
        #expect(WalletStart.check("1e7", now: now) == .notANumber)
        #expect(WalletStart.check("9999999999", now: now) == .notANumber)
        #expect(WalletStart.check("419199", now: now) == .tooLow)
        #expect(WalletStart.check("419200", now: now) == .valid(419_200))
        // A typo with an extra digit is refused, not taken as a start past the chain's end.
        #expect(WalletStart.check("35434050", now: now) == .notMinedYet)
        #expect(WalletStart.check(String(WalletStart.exampleHeight), now: now) == .valid(WalletStart.exampleHeight))
        #expect(WalletStart.exampleHeight < WalletStart.nu7Height)
        #expect(WalletStart.check("35434050", now: now).message != nil)
        #expect(WalletStart.check("", now: now).isUsable)
        #expect(!WalletStart.check("12ab", now: now).isUsable)
    }
}

struct InboxRollbackTests {
    /// Sending and starting a chat seal the inbox first; when the save after the change fails,
    /// the session puts that sealed copy back (`ProfileSession.rollBack`). The copy must bring
    /// back the chat as it was, so the contact still reads what comes next.
    @Test func aSealedCopyBringsBackTheChatAfterAFailedStartOver() throws {
        let now = unixNow()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let alice = try ZkwInbox(seed: keys.identitySeed, now: now)
        let bob = try ZkwInbox(seed: ProfileKeyset(secret: secureRandom(32)).identitySeed, now: now)
        let first = try alice.startFromInvite(invite: try bob.createInvite(myAddress: Data("u1bob".utf8), now: now),
                                              myAddress: Data("u1alice".utf8), firstText: "hi", now: now)
        for memo in first.memos { _ = try bob.receive(memo: memo, now: now) }

        // "Start over" from a new invite of Bob's, whose save then fails.
        let before = try alice.exportSealed(stateKey: keys.stateKey)
        _ = try alice.startFromInvite(invite: try bob.createInvite(myAddress: Data("u1bob".utf8), now: now),
                                      myAddress: Data("u1alice".utf8), firstText: "again", now: now)
        let restored = try ProfileSession.restoredInbox(before, keys: keys)

        func readByBob(_ memos: [Data]) throws -> String? {
            var read: String?
            for memo in memos {
                if case .message(_, let text)? = try bob.receive(memo: memo, now: now) { read = text }
            }
            return read
        }
        let bobId = try bob.myId()
        // Rolled back: Bob reads it.
        #expect(try readByBob(try restored.sendText(peer: bobId, text: "still here", now: now).memos) == "still here")
        // Not rolled back: the chat Alice now has is one Bob never got.
        #expect(try readByBob(try alice.sendText(peer: bobId, text: "lost", now: now).memos) == nil)
    }
}

@MainActor
struct ScannerCameraTests {
    /// Add contact turns the camera off as soon as it reads an invite. Off stays off: the
    /// scanner doesn't start again on that screen, and turning off twice is harmless.
    @Test func turnsOffForGood() {
        let camera = ScannerCamera()
        #expect(!camera.isOff)
        camera.turnOff()
        #expect(camera.isOff)
        camera.turnOff()
        #expect(camera.isOff)
    }
}

@MainActor
struct UnreadTests {
    @Test func aMessageThatArrivesOffScreenIsNewUntilItsChatOpens() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        try store.reset(with: [(ProfileSession.emptyData(keys: keys), keys)])
        let session = try await ProfileSession.open(keys: keys, store: store)
        session.demoReplyDelay = .zero
        await session.startDemoChat()
        let demo = try #require(session.contacts.first)
        // The demo contact's reply came in while the chat list was showing, not the chat.
        #expect(session.unreadCount(with: demo.id) == 1)
        #expect(session.messages(with: demo.id).first?.unread == nil) // our own message

        // Still new after a lock and an unlock: the mark is saved with the profile.
        let reopened = try await ProfileSession.open(keys: keys, store: store)
        #expect(reopened.unreadCount(with: demo.id) == 1)
        reopened.chatOpened(demo.id)
        #expect(reopened.unreadCount(with: demo.id) == 0)
        #expect(reopened.errorText == nil)

        let again = try await ProfileSession.open(keys: keys, store: store)
        #expect(again.unreadCount(with: demo.id) == 0)
        #expect(again.messages(with: demo.id).count == 2)
    }

    @Test func whatArrivesWhileItsChatIsOpenIsNeverNew() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        try store.reset(with: [(ProfileSession.emptyData(keys: keys), keys)])
        let session = try await ProfileSession.open(keys: keys, store: store)
        session.demoReplyDelay = .zero
        await session.startDemoChat()
        let demo = try #require(session.contacts.first)

        session.chatOpened(demo.id)
        await session.send("while open", to: demo.id)
        #expect(session.messages(with: demo.id).count == 4)
        #expect(session.unreadCount(with: demo.id) == 0)

        // Back on the chat list: the next reply is new again.
        session.chatClosed(demo.id)
        await session.send("after leaving", to: demo.id)
        #expect(session.unreadCount(with: demo.id) == 1)

        // A locked profile changes nothing and reports nothing.
        session.close()
        session.chatOpened(demo.id)
        #expect(session.unreadCount(with: demo.id) == 1)
        #expect(session.errorText == nil)
    }

    @Test func theNewMarkIsSavedOnlyWhenSet() throws {
        var message = ChatMessage.incoming("hi", from: Data([1, 2, 3]))
        let plain = try JSONEncoder().encode(message)
        // Messages saved before the mark existed have no such field, and decode the same way.
        #expect(!String(decoding: plain, as: UTF8.self).contains("unread"))
        #expect(try JSONDecoder().decode(ChatMessage.self, from: plain).unread == nil)
        message.unread = true
        let marked = try JSONEncoder().encode(message)
        #expect(try JSONDecoder().decode(ChatMessage.self, from: marked).unread == true)
    }
}

struct ReminderTests {
    @Test func theReminderSaysTheSameWordsEveryDayAndNothingElse() throws {
        let time = try #require(Reminder.Time(hour: 21, minute: 30))
        let request = Reminder.request(at: time)
        #expect(request.identifier == Reminder.identifier)
        #expect(request.content.title == "Zignal")
        #expect(request.content.body == "Open to check")
        #expect(request.content.subtitle.isEmpty)
        #expect(request.content.userInfo.isEmpty)
        #expect(request.content.attachments.isEmpty)
        #expect(request.content.badge == nil)
        #expect(request.content.sound == nil)
        let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)
        #expect(trigger.repeats)
        #expect(trigger.dateComponents.hour == 21)
        #expect(trigger.dateComponents.minute == 30)
        // Every day: no date, weekday or time zone is fixed.
        #expect(trigger.dateComponents.day == nil)
        #expect(trigger.dateComponents.weekday == nil)
        #expect(trigger.dateComponents.timeZone == nil)
    }

    @Test func theTimeIsReadBackFromThePendingReminder() throws {
        let time = try #require(Reminder.Time(hour: 7, minute: 5))
        let request = Reminder.request(at: time)
        #expect(Reminder.time(of: request) == time)
        // A notification under another name isn't the reminder.
        let other = UNNotificationRequest(identifier: "other", content: request.content,
                                          trigger: request.trigger)
        #expect(Reminder.time(of: other) == nil)
        // Nor is one that fires once.
        var when = DateComponents()
        when.hour = 7
        when.minute = 5
        let once = UNNotificationRequest(
            identifier: Reminder.identifier, content: request.content,
            trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
        #expect(Reminder.time(of: once) == nil)
    }

    @Test func timesOutsideTheDayAreRefused() {
        #expect(Reminder.Time(hour: 0, minute: 0) != nil)
        #expect(Reminder.Time(hour: 23, minute: 59) != nil)
        #expect(Reminder.Time(hour: 24, minute: 0) == nil)
        #expect(Reminder.Time(hour: -1, minute: 0) == nil)
        #expect(Reminder.Time(hour: 0, minute: 60) == nil)
        #expect(Reminder.Time(hour: 0, minute: -1) == nil)
    }

    @Test func aCountdownSaysTheSameWordsAndWaitsThePickedTime() throws {
        let interval = try #require(Reminder.Interval(hours: 1, minutes: 30))
        #expect(interval.seconds == 5_400)
        for repeats in [false, true] {
            let request = Reminder.request(after: Reminder.Countdown(interval: interval, repeats: repeats))
            #expect(request.identifier == Reminder.countdownIdentifier)
            #expect(request.content.title == "Zignal")
            #expect(request.content.body == "Open to check")
            #expect(request.content.subtitle.isEmpty)
            #expect(request.content.userInfo.isEmpty)
            #expect(request.content.attachments.isEmpty)
            #expect(request.content.badge == nil)
            #expect(request.content.sound == nil)
            let trigger = try #require(request.trigger as? UNTimeIntervalNotificationTrigger)
            #expect(trigger.timeInterval == 5_400)
            #expect(trigger.repeats == repeats)
        }
    }

    @Test func theCountdownIsReadBackWithItsRepeat() throws {
        let short = try #require(Reminder.Interval(hours: 0, minutes: 5))
        let long = try #require(Reminder.Interval(hours: 23, minutes: 59))
        for interval in [short, long] {
            for repeats in [false, true] {
                let countdown = Reminder.Countdown(interval: interval, repeats: repeats)
                #expect(Reminder.countdown(of: Reminder.request(after: countdown)) == countdown)
            }
        }
    }

    @Test func theDailyReminderAndTheCountdownAreKeptApart() throws {
        let time = try #require(Reminder.Time(hour: 21, minute: 0))
        let interval = try #require(Reminder.Interval(hours: 0, minutes: 10))
        let daily = Reminder.request(at: time)
        let countdown = Reminder.request(after: Reminder.Countdown(interval: interval, repeats: false))
        #expect(daily.identifier != countdown.identifier)
        #expect(Reminder.countdown(of: daily) == nil)
        #expect(Reminder.time(of: countdown) == nil)
        // A notification under another name isn't the countdown.
        let other = UNNotificationRequest(identifier: "other", content: countdown.content,
                                          trigger: countdown.trigger)
        #expect(Reminder.countdown(of: other) == nil)
    }

    @Test func aCountdownIsAtLeastAMinuteAndLessThanADay() {
        #expect(Reminder.Interval(hours: 0, minutes: 0) == nil)
        #expect(Reminder.Interval(hours: 0, minutes: 1) != nil)
        #expect(Reminder.Interval(hours: 23, minutes: 59) != nil)
        #expect(Reminder.Interval(hours: 24, minutes: 0) == nil)
        #expect(Reminder.Interval(hours: -1, minutes: 30) == nil)
        #expect(Reminder.Interval(hours: 0, minutes: 60) == nil)
        #expect(Reminder.Interval(hours: 1, minutes: -1) == nil)
    }
}

/// The full check of an invite's address before a chat starts (`ContactAddress`). The addresses
/// below were made for this test (the ZIP 316 encoding of fixed bytes): no wallet holds them.
struct ContactAddressTests {
    static let orchardOnly = "u18ty6gm2w7ych9ynzgs072r8cz4hadh5ddp2ckya4d0ncyydwgx64sl63ddhntwscxt7dvlhnnuf4vpp9kl38e34kkfr3n744kyyfq5w8"
    static let saplingOnly = "u1mvjqs5z5nfvwe9ts2rjqyhj57ewvqds9n3hz8rt5zuqamwydew75lzd7kmg5khqpeacx2suswh7vlggxjyxej4et2jrhp0cv6ylpjzuv"
    static let saplingAndOrchard = "u1tvhr9fg96kusecjatcwqsv5827trd9gxv6m7yue4a9j4gc5s02g5y8g4uxcqexcvyrju7f56j34l6lqugl0pny7dn9w4m9ulj4qjqw752zc8k8nz0xrsndvl5v5msqf733q2e8nejtxuez2z3v85amwuevel2u7tl8ceuueguvr2t79f"

    @Test func anInvitesAddressMustDecodeAndHaveAnOrchardReceiver() {
        #expect(ContactAddress.isValid(Self.orchardOnly))
        #expect(ContactAddress.isValid(Self.saplingAndOrchard))
        // No Orchard receiver: Zignal's invites always have one.
        #expect(!ContactAddress.isValid(Self.saplingOnly))
        // The right characters but a wrong checksum: the character check alone lets them through.
        let damaged = Self.orchardOnly.replacingOccurrences(of: "x64sl", with: "x6qsl")
        #expect(damaged != Self.orchardOnly)
        #expect(PaymentRequest.isShieldedAddress(damaged))
        #expect(!ContactAddress.isValid(damaged))
        #expect(PaymentRequest.isShieldedAddress(sampleAddress))
        #expect(!ContactAddress.isValid(sampleAddress))
        // What the character check refuses stays refused.
        #expect(!ContactAddress.isValid(Self.orchardOnly + "&amount=5"))
        #expect(!ContactAddress.isValid(Self.orchardOnly.uppercased()))
        #expect(!ContactAddress.isValid(""))
    }
}

/// NU7.1 (ZIP 223) moves blocks from 25 to 20 seconds. The "not mined yet" check must never
/// refuse a real height, even if every block since NU7 had come 20 seconds apart.
struct BlockSpacingTests {
    @Test func aRealHeightIsNeverRefusedWhenBlocksComeFaster() {
        let later = WalletStart.nu7Time.addingTimeInterval(365 * 86_400)
        let fastest = WalletStart.nu7Height + 365 * 86_400 / 20
        #expect(WalletStart.likelyTip(now: later) >= fastest)
        #expect(WalletStart.check(String(fastest), now: later) == .valid(fastest))
        #expect(WalletStart.check("35434050", now: later) == .notMinedYet)
    }
}


/// Build 8: chats made before it keep working, every new chat is build 8, and a chat can be
/// deleted or ended by the contact.
@MainActor
struct Build8ChatTests {
    /// A profile whose inbox already holds a build 8 chat with `other` (who has read its first
    /// message), saved as the app saves it.
    private func profileWithChat() async throws -> (ProfileSession, ProfileStore, ProfileKeyset, ZkwInbox, Data) {
        let now = unixNow()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        let other = try ZkwInbox(seed: secureRandom(32), now: now)
        let mine = try ZkwInbox(seed: keys.identitySeed, now: now)
        let first = try mine.startFromInvite(invite: try other.createInvite(myAddress: Data(sampleAddress.utf8), now: now),
                                             myAddress: Data(sampleAddress.utf8), firstText: "hi", now: now)
        for memo in first.memos { _ = try other.receive(memo: memo, now: now) }
        let peer = try other.myId()
        var data = try ProfileSession.emptyData(keys: keys)
        data.inbox = try mine.exportSealed(stateKey: keys.stateKey)
        data.contacts = [Contact(id: peer, name: "Sam", added: Date())]
        data.messages = [ChatMessage.outgoing("hi", to: peer, memos: first.memos.count)]
        let store = try makeTempStore()
        try store.reset(with: [(data, keys)])
        return (try await ProfileSession.open(keys: keys, store: store), store, keys, other, peer)
    }

    @Test func aNewChatIsBuild8() async throws {
        let (session, _, _, _, peer) = try await profileWithChat()
        #expect(peer.count == 67)
        #expect(!session.isOldChat(peer))
        #expect(session.chatStatus(peer) == .open)
        #expect(session.oldChat(linkedTo: peer) == nil)
        #expect(session.linkableOldChats.isEmpty)
        let number = try #require(session.safetyNumber(for: peer))
        #expect(number.filter(\.isNumber).count == 60)
        #expect(number.split(separator: " ").count == 12)
        #expect(protocolVersion() == "zkw v0.4")
    }

    @Test func anInviteMadeBeforeBuild8IsRefusedAndOneOfOursIsOurs() async throws {
        let (session, _, keys, _, _) = try await profileWithChat()
        let address = Data(sampleAddress.utf8)
        func older(_ key: Data) -> Data {
            Data("ZWI1".utf8) + Data([UInt8(address.count >> 8), UInt8(address.count & 0xFF)]) + address
                + key + (try! secureRandom(64))
        }
        #expect(try session.checkInvite(older(try secureRandom(32))) == .olderVersion)
        // One this profile made before updating is still its own.
        let oldID = try ZkwInbox(seed: keys.identitySeed, now: 0).myOldId()
        #expect(try session.checkInvite(older(oldID)) == .ownInvite)
        let ownNew = try ZkwInbox(seed: keys.identitySeed, now: 0).createInvite(myAddress: address, now: unixNow())
        #expect(try session.checkInvite(ownNew) == .ownInvite)
        #expect(ZignalError.olderInvite.errorDescription?.contains("older version") == true)
    }

    @Test func deleteErasesTheChatAndSendsNothing() async throws {
        let (session, store, keys, other, peer) = try await profileWithChat()
        #expect(await session.deleteChat(peer, inform: false))
        #expect(session.contacts.isEmpty && session.messages.isEmpty)
        #expect(session.errorText == nil)
        // Saved: the reopened profile has no chat, and what the contact sends isn't read.
        let reopened = try await ProfileSession.open(keys: keys, store: store)
        #expect(reopened.contacts.isEmpty)
        let inbox = try ProfileSession.restoredInbox(try #require(try store.load(keys)).inbox, keys: keys)
        #expect(try inbox.contacts().isEmpty)
        let later = try other.sendText(peer: try inbox.myId(), text: "still there?", now: unixNow())
        #expect(try later.memos.compactMap { try inbox.receive(memo: $0, now: unixNow()) }.isEmpty)
        // Nothing to delete twice.
        #expect(await !reopened.deleteChat(peer, inform: false))
    }

    @Test func informingTheContactNeedsTheWalletAndChangesNothingWithout() async throws {
        let (session, store, keys, _, peer) = try await profileWithChat()
        let before = try store.load(keys)
        #expect(await !session.deleteChat(peer, inform: true))
        #expect(session.errorText == ZignalError.walletNotReady.errorDescription)
        #expect(session.contacts.count == 1)
        #expect(try store.load(keys) == before)
    }

    @Test func aChatTheContactEndedShowsAsEndedAndSendsNothing() async throws {
        let (session, store, keys, other, peer) = try await profileWithChat()
        // The contact deletes the chat and informs this phone; the notice is read as the wallet
        // would read it, into the saved inbox.
        let inbox = try ProfileSession.restoredInbox(try #require(try store.load(keys)).inbox, keys: keys)
        let notice = try other.closeChat(peer: try inbox.myId(), now: unixNow())
        #expect(notice.memos.count == 1)
        var events: [ZkwEvent] = []
        for memo in notice.memos { if let event = try inbox.receive(memo: memo, now: unixNow()) { events.append(event) } }
        #expect(events == [.closed(peer: peer)])
        var data = try #require(try store.load(keys))
        data.inbox = try inbox.exportSealed(stateKey: keys.stateKey)
        try store.save(data, keys)
        session.close()

        let reopened = try await ProfileSession.open(keys: keys, store: store)
        #expect(reopened.chatStatus(peer) == .endedByContact)
        await reopened.send("hello?", to: peer)
        #expect(reopened.errorText == ZignalError.chatEnded.errorDescription)
        #expect(reopened.messages(with: peer).count == 1)
        // Telling them is refused (nobody is left to read it); deleting works.
        reopened.errorText = nil
        #expect(await !reopened.deleteChat(peer, inform: true))
        #expect(await reopened.deleteChat(peer, inform: false))
        #expect(reopened.contacts.isEmpty)
    }

    @Test func theDemoContactCanBeDeletedAndStartedAgain() async throws {
        let store = try makeTempStore()
        let keys = try ProfileKeyset(secret: secureRandom(32))
        try store.reset(with: [(ProfileSession.emptyData(keys: keys), keys)])
        let session = try await ProfileSession.open(keys: keys, store: store)
        session.demoReplyDelay = .zero
        await session.startDemoChat()
        let demo = try #require(session.contacts.first)
        #expect(demo.id.count == 67)
        #expect(await session.deleteChat(demo.id, inform: true)) // the demo is never told: plain delete
        #expect(session.contacts.isEmpty && !session.hasDemoContact)
        #expect(try store.load(keys)?.demoContact == nil)
        await session.startDemoChat()
        #expect(session.messages.count == 2)
        #expect(session.errorText == nil)
    }
}
