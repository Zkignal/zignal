import CryptoKit
import Foundation
import Security

/// The PIN vault and the device key for the profile files, kept in the Keychain sealed by keys
/// in this phone's Secure Enclave.
///
/// The Secure Enclave keys never leave the chip. The Keychain holds only opaque handles that
/// work on this phone, while it's unlocked, for this app. So a copy of the Keychain taken off
/// the phone can't be opened anywhere else, and the PINs can't be guessed offline.
///
/// On iOS 26 and later the seal is post-quantum: a P-256 key and an ML-KEM-1024 key, both in
/// the Secure Enclave, and opening needs both (format 2).
///
///     sealed = 0x02 || ephemeral P-256 public key (65) || ML-KEM-1024 ciphertext (1568)
///                   || AES-GCM(key, secret)
///     key    = HKDF-SHA512(ECDH(ephemeral key, P-256 key) || ML-KEM-1024 shared secret,
///                          salt: ephemeral public key || ML-KEM-1024 ciphertext,
///                          info: "zkw/app/seal-key/v2" || label || P-256 public key
///                                || ML-KEM-1024 public key)
///
/// Earlier iOS versions use the P-256 key alone (format 1):
///
///     sealed = 0x01 || ephemeral P-256 public key (65 bytes) || AES-GCM(key, secret)
///     key    = HKDF-SHA256(ECDH(ephemeral key, Secure Enclave key), salt: ephemeral public key,
///                          info: "zkw/app/seal-key/v1" || label || Secure Enclave public key)
///
/// Older copies move to the newest seal the first time they're read: plain items from versions
/// before the seal, and format 1 items once the phone runs iOS 26. The new copy is written, read
/// back and opened, and only then is the older one deleted. If any step fails, the older copy
/// stays as it was and the move is tried again next time; a phone where the post-quantum seal
/// fails keeps the P-256 seal. Once nothing is sealed under the P-256-only key, it is deleted.
///
/// Without a Secure Enclave, debug builds use software keys kept in the Keychain (so a copy of
/// the Keychain includes them); release builds refuse.
struct DeviceSecrets: Sendable {
    enum Secret: CaseIterable, Sendable {
        case vault
        case fileKey

        var plainItem: Keychain.Item {
            switch self {
            case .vault: return .vault
            case .fileKey: return .fileKey
            }
        }

        var sealedItem: Keychain.Item {
            switch self {
            case .vault: return .sealedVault
            case .fileKey: return .sealedFileKey
            }
        }

        var pqSealedItem: Keychain.Item {
            switch self {
            case .vault: return .pqSealedVault
            case .fileKey: return .pqSealedFileKey
            }
        }

        var label: Data {
            switch self {
            case .vault: return Data("zkw/app/sealed-vault/v1".utf8)
            case .fileKey: return Data("zkw/app/sealed-file-key/v1".utf8)
            }
        }
    }

    /// The key that seals and opens.
    enum SealKey {
        case enclave(SecureEnclave.P256.KeyAgreement.PrivateKey)
        case software(P256.KeyAgreement.PrivateKey) // debug builds without a Secure Enclave, and tests

        var publicKey: P256.KeyAgreement.PublicKey {
            switch self {
            case .enclave(let key): return key.publicKey
            case .software(let key): return key.publicKey
            }
        }

        func sharedSecret(with other: P256.KeyAgreement.PublicKey) throws -> SharedSecret {
            switch self {
            case .enclave(let key): return try key.sharedSecretFromKeyAgreement(with: other)
            case .software(let key): return try key.sharedSecretFromKeyAgreement(with: other)
            }
        }
    }

    /// A sealed item that doesn't open: damaged, sealed under another key, or its key is gone.
    struct Unreadable: Error {}

    /// The post-quantum seal couldn't be used this time (tests make it fail on purpose).
    struct PostQuantumUnavailable: Error {}

    /// Which seal this phone's secrets are under, for the line in Network settings.
    enum SealStatus: Equatable, Sendable {
        /// P-256 and ML-KEM-1024 in the Secure Enclave.
        case postQuantum
        /// P-256 alone; moves at the next unlock.
        case classic
        /// P-256 alone; the post-quantum seal needs iOS 26.
        case classicNeedsNewerIOS
    }

    /// Whether this iOS has ML-KEM in CryptoKit.
    static var postQuantumAvailable: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    /// The app's own items.
    static let app = DeviceSecrets(service: Keychain.appService)

    /// The Keychain service the items are stored under. Tests use their own.
    let service: String
    let useSecureEnclave: Bool
    /// Seal with P-256 and ML-KEM-1024 (iOS 26 and later). Tests turn it off to stand in for an
    /// earlier iOS.
    let postQuantum: Bool
    /// Tests only: every post-quantum seal fails, as on a phone where it can't be made.
    let failPostQuantum: Bool

    init(service: String, useSecureEnclave: Bool = SecureEnclave.isAvailable,
         postQuantum: Bool = DeviceSecrets.postQuantumAvailable, failPostQuantum: Bool = false) {
        self.service = service
        self.useSecureEnclave = useSecureEnclave
        self.postQuantum = postQuantum && Self.postQuantumAvailable
        self.failPostQuantum = failPostQuantum
    }

    /// Returns nil when there's no such secret.
    func read(_ secret: Secret) throws -> Data? {
        try locked {
            var leftover = false
            if let pqSealed = try Keychain.read(secret.pqSealedItem, service: service) {
                do {
                    let opened = try openPQ(pqSealed, as: secret)
                    // The post-quantum copy is the newest. Older copies next to it are left from
                    // a move or a write whose last step didn't finish.
                    try? Keychain.delete(secret.sealedItem, service: service)
                    try? Keychain.delete(secret.plainItem, service: service)
                    try? retireClassicKeyIfUnused()
                    return opened
                } catch is Unreadable {
                    // A move cut short before its new copy could be opened: an older copy is
                    // still the real one.
                    let sealedCopy = try Keychain.read(secret.sealedItem, service: service)
                    let plainCopy = try Keychain.read(secret.plainItem, service: service)
                    guard sealedCopy != nil || plainCopy != nil else { throw ZignalError.damagedProfile }
                    leftover = true
                }
            }
            guard let found = try readClassic(secret) else { return nil }
            let (original, wasPlain) = found
            if leftover {
                // The older copy opened, and the post-quantum copy next to it can't be opened by
                // anything (a damaged item, or its key is gone; a Secure Enclave that only fails
                // for now throws instead and never gets here). Left in place it would stop a new
                // post-quantum key from ever being made, and the move below from ever working.
                try? Keychain.delete(secret.pqSealedItem, service: service)
            }
            // Move to the newest seal. If that fails, the older copy works as before and the
            // move is tried again next time.
            if postQuantum, (try? movePQ(original, to: secret)) != nil { return original }
            if wasPlain { try? move(original, to: secret) }
            return original
        }
    }

    /// The P-256 sealed copy, or the plain copy from before the seal. `wasPlain` says which.
    private func readClassic(_ secret: Secret) throws -> (Data, wasPlain: Bool)? {
        let plain = try Keychain.read(secret.plainItem, service: service)
        if let sealed = try Keychain.read(secret.sealedItem, service: service) {
            do {
                let opened = try open(sealed, as: secret)
                // The sealed copy is the newer one. A plain copy next to it is left from a
                // move or a write whose last step didn't finish.
                if plain != nil { try? Keychain.delete(secret.plainItem, service: service) }
                return (opened, false)
            } catch is Unreadable {
                guard plain != nil else { throw ZignalError.damagedProfile }
                // A move was cut short before its sealed copy could be opened: the plain
                // copy is still the real one.
            }
        }
        guard let original = plain else { return nil }
        return (original, true)
    }

    /// Seals and stores a secret, replacing any earlier copy, sealed or plain.
    func write(_ data: Data, to secret: Secret) throws {
        try locked {
            if postQuantum {
                do {
                    try writePQ(data, to: secret)
                    // Older copies must not outlive this write: after a panic wipe they would
                    // still hold the wiped profile's slot.
                    try Keychain.delete(secret.sealedItem, service: service)
                    try Keychain.delete(secret.plainItem, service: service)
                    try? retireClassicKeyIfUnused()
                    return
                } catch {
                    // Keep the P-256 seal and try again next time. The post-quantum copy goes
                    // first, so an older one can never be read instead of this write.
                    try Keychain.delete(secret.pqSealedItem, service: service)
                }
            }
            do {
                try Keychain.write(try seal(data, as: secret), to: secret.sealedItem, service: service)
                // Read back and opened before anything else changes, as when moving an older
                // plain item: a write the Keychain didn't keep must not count as stored.
                guard let stored = try Keychain.read(secret.sealedItem, service: service),
                      try open(stored, as: secret) == data else { throw Unreadable() }
            } catch is Unreadable {
                throw ZignalError.damagedProfile
            }
            // Older copies must not outlive this write: after a panic wipe they would still hold
            // the wiped profile's slot.
            try Keychain.delete(secret.plainItem, service: service)
            try Keychain.delete(secret.pqSealedItem, service: service)
        }
    }

    /// Deletes a secret, sealed and plain.
    func delete(_ secret: Secret) throws {
        try locked {
            try Keychain.delete(secret.pqSealedItem, service: service)
            try Keychain.delete(secret.sealedItem, service: service)
            try Keychain.delete(secret.plainItem, service: service)
        }
    }

    /// Deletes both secrets and the sealing keys. Setup starts here, so every setup gets new keys.
    func removeAll() throws {
        try locked {
            for secret in Secret.allCases { try delete(secret) }
            try Keychain.delete(.sealKey, service: service)
            try Keychain.delete(.pqSealKey, service: service)
        }
    }

    /// Which seal the secrets are under now.
    func sealStatus() -> SealStatus {
        locked {
            guard postQuantum else { return .classicNeedsNewerIOS }
            let read = { (item: Keychain.Item) in (try? Keychain.read(item, service: service)) != nil }
            let allMoved = Secret.allCases.allSatisfy { !read($0.sealedItem) && !read($0.plainItem) }
            return allMoved && read(Secret.vault.pqSealedItem) ? .postQuantum : .classic
        }
    }

    // MARK: - Sealing

    private static let format: UInt8 = 1
    private static let enclaveKey: UInt8 = 1
    private static let softwareKey: UInt8 = 2
    private static let publicKeyLength = 65 // x9.63, uncompressed
    private static let kdfLabel = Data("zkw/app/seal-key/v1".utf8)

    static func seal(_ data: Data, to key: SealKey, label: Data) throws -> Data {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let ephemeralPublic = ephemeral.publicKey.x963Representation
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: key.publicKey)
        let box = try AES.GCM.seal(data, using: derive(shared, ephemeralPublic, key.publicKey, label),
                                   authenticating: Data([format]) + label)
        guard let combined = box.combined else { throw ZignalError.damagedProfile }
        return Data([format]) + ephemeralPublic + combined
    }

    static func open(_ sealed: Data, with key: SealKey, label: Data) throws -> Data {
        guard sealed.count >= 1 + publicKeyLength + 12 + 16, sealed.first == format else {
            throw Unreadable()
        }
        let ephemeralPublic = Data(sealed.dropFirst().prefix(publicKeyLength))
        let ephemeral: P256.KeyAgreement.PublicKey
        do {
            ephemeral = try P256.KeyAgreement.PublicKey(x963Representation: ephemeralPublic)
        } catch {
            throw Unreadable()
        }
        // Errors from the Secure Enclave itself pass through: they don't mean the item is damaged.
        let shared = try key.sharedSecret(with: ephemeral)
        let symmetric = derive(shared, ephemeralPublic, key.publicKey, label)
        do {
            let box = try AES.GCM.SealedBox(combined: Data(sealed.dropFirst(1 + publicKeyLength)))
            return try AES.GCM.open(box, using: symmetric, authenticating: Data([format]) + label)
        } catch {
            throw Unreadable()
        }
    }

    private static func derive(_ shared: SharedSecret, _ ephemeralPublic: Data,
                               _ recipient: P256.KeyAgreement.PublicKey, _ label: Data) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeralPublic,
                                       sharedInfo: kdfLabel + label + recipient.x963Representation,
                                       outputByteCount: 32)
    }

    private func seal(_ data: Data, as secret: Secret) throws -> Data {
        let key: SealKey
        if let existing = try loadKey() {
            key = existing
        } else {
            // A new key would strand anything sealed under a lost one, so one is made only while
            // nothing is sealed yet.
            let sealedSomething = try Secret.allCases.contains {
                try Keychain.read($0.sealedItem, service: service) != nil
            }
            guard !sealedSomething else { throw ZignalError.damagedProfile }
            key = try newKey()
        }
        return try Self.seal(data, to: key, label: secret.label)
    }

    private func open(_ sealed: Data, as secret: Secret) throws -> Data {
        guard let key = try loadKey() else { throw Unreadable() }
        return try Self.open(sealed, with: key, label: secret.label)
    }

    /// Writes the sealed copy, reads it back and opens it, and only then deletes the plain copy.
    private func move(_ plain: Data, to secret: Secret) throws {
        try Keychain.write(try seal(plain, as: secret), to: secret.sealedItem, service: service)
        guard let stored = try Keychain.read(secret.sealedItem, service: service),
              try open(stored, as: secret) == plain else { throw Unreadable() }
        try Keychain.delete(secret.plainItem, service: service)
    }

    // MARK: - The sealing key

    private func loadKey() throws -> SealKey? {
        guard let stored = try Keychain.read(.sealKey, service: service) else { return nil }
        guard let kind = stored.first else { throw Unreadable() }
        let body = Data(stored.dropFirst())
        switch kind {
        case Self.enclaveKey:
            return .enclave(try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: body))
        case Self.softwareKey:
            #if DEBUG
            do {
                return .software(try P256.KeyAgreement.PrivateKey(rawRepresentation: body))
            } catch {
                throw Unreadable()
            }
            #else
            throw ZignalError.noSecureEnclave
            #endif
        default:
            throw Unreadable()
        }
    }

    private func newKey() throws -> SealKey {
        let key: SealKey
        let stored: Data
        if useSecureEnclave {
            // Usable only while the phone is unlocked, never moved to another device, and with no
            // Face ID prompt: Zignal's own PIN screen stays the only prompt.
            guard let access = SecAccessControlCreateWithFlags(
                kCFAllocatorDefault, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, nil)
            else { throw ZignalError.noSecureEnclave }
            let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
            key = .enclave(enclave)
            stored = Data([Self.enclaveKey]) + enclave.dataRepresentation
        } else {
            #if DEBUG
            let software = P256.KeyAgreement.PrivateKey()
            key = .software(software)
            stored = Data([Self.softwareKey]) + software.rawRepresentation
            #else
            throw ZignalError.noSecureEnclave
            #endif
        }
        try Keychain.write(stored, to: .sealKey, service: service)
        return key
    }

    // MARK: - The post-quantum seal (iOS 26 and later)

    private static let pqFormat: UInt8 = 2
    private static let pqEnclaveKey: UInt8 = 3
    private static let pqSoftwareKey: UInt8 = 4
    private static let kemCiphertextLength = 1568 // ML-KEM-1024
    private static let pqKdfLabel = Data("zkw/app/seal-key/v2".utf8)

    /// The pair of keys that seals and opens on iOS 26 and later. Opening needs both.
    @available(iOS 26.0, *)
    enum PQSealKey {
        case enclave(SecureEnclave.P256.KeyAgreement.PrivateKey, SecureEnclave.MLKEM1024.PrivateKey)
        case software(P256.KeyAgreement.PrivateKey, MLKEM1024.PrivateKey) // debug without a Secure Enclave, and tests

        var classicPublicKey: P256.KeyAgreement.PublicKey {
            switch self {
            case .enclave(let key, _): return key.publicKey
            case .software(let key, _): return key.publicKey
            }
        }

        var kemPublicKey: MLKEM1024.PublicKey {
            switch self {
            case .enclave(_, let key): return key.publicKey
            case .software(_, let key): return key.publicKey
            }
        }

        func sharedSecret(with other: P256.KeyAgreement.PublicKey) throws -> SharedSecret {
            switch self {
            case .enclave(let key, _): return try key.sharedSecretFromKeyAgreement(with: other)
            case .software(let key, _): return try key.sharedSecretFromKeyAgreement(with: other)
            }
        }

        func decapsulate(_ ciphertext: Data) throws -> SymmetricKey {
            switch self {
            case .enclave(_, let key): return try key.decapsulate(ciphertext)
            case .software(_, let key): return try key.decapsulate(ciphertext)
            }
        }
    }

    @available(iOS 26.0, *)
    static func sealPQ(_ data: Data, to key: PQSealKey, label: Data) throws -> Data {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let ephemeralPublic = ephemeral.publicKey.x963Representation
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: key.classicPublicKey)
        let encapsulation = try key.kemPublicKey.encapsulate()
        let ciphertext = encapsulation.encapsulated
        guard ciphertext.count == kemCiphertextLength else { throw ZignalError.damagedProfile }
        let symmetric = derivePQ(shared, encapsulation.sharedSecret, ephemeralPublic, ciphertext,
                                 key, label)
        let box = try AES.GCM.seal(data, using: symmetric, authenticating: Data([pqFormat]) + label)
        guard let combined = box.combined else { throw ZignalError.damagedProfile }
        return Data([pqFormat]) + ephemeralPublic + ciphertext + combined
    }

    @available(iOS 26.0, *)
    static func openPQ(_ sealed: Data, with key: PQSealKey, label: Data) throws -> Data {
        guard sealed.count >= 1 + publicKeyLength + kemCiphertextLength + 12 + 16,
              sealed.first == pqFormat else { throw Unreadable() }
        let ephemeralPublic = Data(sealed.dropFirst().prefix(publicKeyLength))
        let ciphertext = Data(sealed.dropFirst(1 + publicKeyLength).prefix(kemCiphertextLength))
        let ephemeral: P256.KeyAgreement.PublicKey
        do {
            ephemeral = try P256.KeyAgreement.PublicKey(x963Representation: ephemeralPublic)
        } catch {
            throw Unreadable()
        }
        // Errors from the Secure Enclave itself pass through: they don't mean the item is damaged.
        // A changed ML-KEM ciphertext doesn't throw: it gives a different secret, so AES-GCM fails.
        let shared = try key.sharedSecret(with: ephemeral)
        let kemSecret = try key.decapsulate(ciphertext)
        let symmetric = derivePQ(shared, kemSecret, ephemeralPublic, ciphertext, key, label)
        do {
            let box = try AES.GCM.SealedBox(
                combined: Data(sealed.dropFirst(1 + publicKeyLength + kemCiphertextLength)))
            return try AES.GCM.open(box, using: symmetric, authenticating: Data([pqFormat]) + label)
        } catch {
            throw Unreadable()
        }
    }

    /// Both secrets go into one key: breaking P-256 alone, or ML-KEM-1024 alone, opens nothing.
    @available(iOS 26.0, *)
    private static func derivePQ(_ shared: SharedSecret, _ kemSecret: SymmetricKey,
                                 _ ephemeralPublic: Data, _ ciphertext: Data,
                                 _ recipient: PQSealKey, _ label: Data) -> SymmetricKey {
        var input = Data()
        shared.withUnsafeBytes { input.append(contentsOf: $0) }
        kemSecret.withUnsafeBytes { input.append(contentsOf: $0) }
        defer { input.resetBytes(in: 0..<input.count) }
        return HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: input),
            salt: ephemeralPublic + ciphertext,
            info: pqKdfLabel + label + recipient.classicPublicKey.x963Representation
                + recipient.kemPublicKey.rawRepresentation,
            outputByteCount: 32)
    }

    /// Seals under the post-quantum keys, stores, then reads back and opens: a write the Keychain
    /// didn't keep must not count as stored.
    private func writePQ(_ data: Data, to secret: Secret) throws {
        guard #available(iOS 26.0, *), !failPostQuantum else { throw PostQuantumUnavailable() }
        let key: PQSealKey
        if let existing = try loadPQKey() {
            key = existing
        } else {
            // A new key would strand anything sealed under a lost one, so one is made only while
            // nothing is sealed under the post-quantum keys yet.
            let sealedSomething = try Secret.allCases.contains {
                try Keychain.read($0.pqSealedItem, service: service) != nil
            }
            guard !sealedSomething else { throw ZignalError.damagedProfile }
            key = try newPQKey()
        }
        try Keychain.write(try Self.sealPQ(data, to: key, label: secret.label),
                           to: secret.pqSealedItem, service: service)
        guard let stored = try Keychain.read(secret.pqSealedItem, service: service),
              try openPQ(stored, as: secret) == data else { throw Unreadable() }
    }

    private func openPQ(_ sealed: Data, as secret: Secret) throws -> Data {
        guard #available(iOS 26.0, *), let key = try loadPQKey() else { throw Unreadable() }
        return try Self.openPQ(sealed, with: key, label: secret.label)
    }

    /// Writes the post-quantum copy, reads it back and opens it, and only then deletes the older
    /// copies.
    private func movePQ(_ data: Data, to secret: Secret) throws {
        try writePQ(data, to: secret)
        try Keychain.delete(secret.sealedItem, service: service)
        try Keychain.delete(secret.plainItem, service: service)
        try? retireClassicKeyIfUnused()
    }

    /// The P-256-only key goes once nothing is sealed under it any more.
    private func retireClassicKeyIfUnused() throws {
        let stillUsed = try Secret.allCases.contains {
            try Keychain.read($0.sealedItem, service: service) != nil
        }
        if !stillUsed { try Keychain.delete(.sealKey, service: service) }
    }

    @available(iOS 26.0, *)
    private func loadPQKey() throws -> PQSealKey? {
        guard let stored = try Keychain.read(.pqSealKey, service: service) else { return nil }
        // kind (1) || length of the P-256 part (2, big-endian) || P-256 part || ML-KEM-1024 part
        guard stored.count > 3, let kind = stored.first else { throw Unreadable() }
        let classicLength = Int(stored[stored.startIndex + 1]) << 8 | Int(stored[stored.startIndex + 2])
        guard stored.count > 3 + classicLength else { throw Unreadable() }
        let classic = Data(stored.dropFirst(3).prefix(classicLength))
        let kem = Data(stored.dropFirst(3 + classicLength))
        switch kind {
        case Self.pqEnclaveKey:
            return .enclave(try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: classic),
                            try SecureEnclave.MLKEM1024.PrivateKey(dataRepresentation: kem))
        case Self.pqSoftwareKey:
            #if DEBUG
            do {
                return .software(try P256.KeyAgreement.PrivateKey(rawRepresentation: classic),
                                 try MLKEM1024.PrivateKey(integrityCheckedRepresentation: kem))
            } catch {
                throw Unreadable()
            }
            #else
            throw ZignalError.noSecureEnclave
            #endif
        default:
            throw Unreadable()
        }
    }

    @available(iOS 26.0, *)
    private func newPQKey() throws -> PQSealKey {
        let key: PQSealKey
        let kind: UInt8
        let classic: Data
        let kem: Data
        if useSecureEnclave {
            // As for the P-256 key: usable only while the phone is unlocked, never moved to
            // another device, and with no Face ID prompt.
            guard let access = SecAccessControlCreateWithFlags(
                kCFAllocatorDefault, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, nil)
            else { throw ZignalError.noSecureEnclave }
            let classicKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
            let kemKey = try SecureEnclave.MLKEM1024.PrivateKey(accessControl: access)
            key = .enclave(classicKey, kemKey)
            kind = Self.pqEnclaveKey
            classic = classicKey.dataRepresentation
            kem = kemKey.dataRepresentation
        } else {
            #if DEBUG
            let classicKey = P256.KeyAgreement.PrivateKey()
            let kemKey = try MLKEM1024.PrivateKey()
            key = .software(classicKey, kemKey)
            kind = Self.pqSoftwareKey
            classic = classicKey.rawRepresentation
            kem = kemKey.integrityCheckedRepresentation
            #else
            throw ZignalError.noSecureEnclave
            #endif
        }
        guard classic.count < 1 << 16 else { throw ZignalError.noSecureEnclave }
        let stored = Data([kind, UInt8(classic.count >> 8), UInt8(classic.count & 0xFF)]) + classic + kem
        try Keychain.write(stored, to: .pqSealKey, service: service)
        // Read back and opened before it is used, so nothing gets sealed under a key that
        // can't be loaded again.
        guard let reloaded = try loadPQKey(),
              reloaded.kemPublicKey.rawRepresentation == key.kemPublicKey.rawRepresentation,
              reloaded.classicPublicKey.x963Representation == key.classicPublicKey.x963Representation
        else {
            try? Keychain.delete(.pqSealKey, service: service)
            throw Unreadable()
        }
        return key
    }

    // MARK: - One at a time

    /// One call at a time across the app, so a move or a new key never races another call.
    private static let lock = NSRecursiveLock()

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        return try body()
    }
}
