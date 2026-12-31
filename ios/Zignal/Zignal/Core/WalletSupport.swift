import CryptoKit
import Foundation

/// Server and Tor choices for one profile's wallet. Stored inside that profile's encrypted
/// file, so the real and decoy profiles can differ and nothing about them shows on disk.
struct WalletSettings: Codable, Equatable, Sendable {
    struct Server: Codable, Hashable, Sendable {
        var host: String
        var port: Int

        var label: String { "\(host):\(port)" }

        /// Parses "host:port" or "host" (port 443). Nil for anything else.
        init?(_ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count), let host = parts.first, !host.isEmpty,
                  host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
            else { return nil }
            let port = parts.count == 2 ? Int(parts[1]) : 443
            guard let port, (1...65535).contains(port) else { return nil }
            self.host = String(host)
            self.port = port
        }

        init(host: String, port: Int) {
            self.host = host
            self.port = port
        }
    }

    /// Only the first server is used, for syncing and for sending. The others are there to be
    /// moved to the top by hand (Network settings); the app never switches on its own.
    var servers: [Server]
    var torEnabled: Bool

    /// Public lightwalletd servers from three separate operators: zec.rocks, Stardust and Cake
    /// Wallet. Not run by Zignal. The user can replace them with any server, including their own.
    static let defaultServers: [Server] = [
        Server(host: "zec.rocks", port: 443),
        Server(host: "na.zec.rocks", port: 443),
        Server(host: "eu.zec.rocks", port: 443),
        Server(host: "us.zec.stardust.rest", port: 443),
        Server(host: "eu.zec.stardust.rest", port: 443),
        Server(host: "zec-node.cakewallet.com", port: 443),
    ]

    #if DEBUG
    /// Public servers that run other software than lightwalletd (ztreamer and Zinder), one tap
    /// away in the Network screen of a debug build. Not defaults, and not in Release builds.
    static let testServers: [Server] = [
        Server(host: "rpc.fastz.cash", port: 443),
        Server(host: "lwd.zfnd.org", port: 443),
    ]
    #endif

    /// What a new profile starts with: Tor on, so the server sees a Tor exit instead of this
    /// phone's IP address when messages are sent and fetched (blocks still download directly).
    /// Turning it off in Network makes the wallet start faster. Saved in every new profile's
    /// file (`ProfileSession.emptyData`), and what "Restore defaults" puts back.
    static let standard = WalletSettings(servers: defaultServers, torEnabled: true)

    /// What a profile file without wallet settings means. Before Tor was on by default, Tor
    /// started off and a profile saved nothing until its settings were changed, so such a
    /// profile keeps Tor off, as it had, until the user turns it on.
    static let savedBeforeTorDefault = WalletSettings(servers: defaultServers, torEnabled: false)
}

extension ProfileKeyset {
    /// Names this profile's wallet files ("c_<alias>_data.db" and so on). Derived from the
    /// profile key, so it says nothing about which profile is which.
    var walletAlias: String { subkeyBytes(KeyLabel.walletAlias, count: 8).hexString }
}

/// Dates the wallet-date pickers offer (restoring from a phrase, and a profile whose file wasn't
/// on the phone).
enum WalletDates {
    /// Sapling activation (2018-10-29). No Zcash shielded wallet can be older.
    static let earliest = day(2018, 10, 29)
    /// October 1, 2026: the first Zignal wallets were made in October 2026, so no wallet made in
    /// Zignal is older. The pickers start here, which is safe for every Zignal wallet; a later
    /// date only makes the first sync faster.
    static let zignalFirst = day(2026, 10, 1)

    /// Midnight in the phone's time zone, so the pickers show this very day.
    private static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar(identifier: .gregorian)
            .date(from: DateComponents(year: year, month: month, day: day)) ?? .distantPast
    }
}

/// Where a wallet restored from its recovery phrase starts scanning.
///
/// The restore screen asks only for a day, but the date it hands over keeps the time of day the
/// screen was opened at, which can be later than the wallet's real start on that day. The SDK
/// starts from the newest bundled checkpoint before that moment, and a checkpoint made later
/// that same day would skip the wallet's first transactions. So scanning starts at the
/// beginning of the day before the picked one: at most a day more to scan, never too late,
/// whatever the phone's time zone.
enum RestoreStart {
    static func date(for picked: Date, calendar: Calendar = .current) -> Date {
        let startOfDay = calendar.startOfDay(for: picked)
        return calendar.date(byAdding: .day, value: -1, to: startOfDay) ?? startOfDay.addingTimeInterval(-86_400)
    }
}

/// What was entered for a restored wallet's start: a block height, a date, both or neither.
struct RestorePoint: Equatable, Sendable {
    var date: Date?
    var height: Int?
}

/// The block a restored wallet starts scanning from.
///
/// A typed block height and a picked date can both be given. Starting too early only makes the
/// first sync slower; starting too late misses funds. So with both, the earlier one wins, and
/// with neither, October 1, 2026 stands in (the recovery phrase doesn't hold the wallet's real
/// start, and no Zignal wallet is older).
enum WalletStart {
    /// Sapling activation: no shielded wallet can start earlier.
    static let earliestHeight = 419_200
    /// NU7's activation block and its time (2026-11-06 02:34 UTC). After it, a block about every
    /// 25 seconds, and every 20 once NU7.1 (ZIP 223) activates; used only to tell a height that
    /// can't have been mined yet.
    static let nu7Height = 3_543_405
    static let nu7Time = Date(timeIntervalSince1970: 1_793_932_440)
    /// Shown in the height field as an example: a block a little before October 1, 2026.
    static let exampleHeight = 3_500_000

    enum HeightCheck: Equatable {
        case empty, valid(Int), notANumber, tooLow, notMinedYet

        /// The height to use, or nil (nothing typed, or not usable).
        var value: Int? {
            if case .valid(let height) = self { return height }
            return nil
        }

        /// Nothing typed, or a height that can be used.
        var isUsable: Bool { self == .empty || value != nil }

        var message: String? {
            switch self {
            case .empty, .valid: return nil
            case .notANumber: return "A block height is a whole number, like 3,500,000."
            case .tooLow: return "Shielded Zcash wallets start at block 419,200 or later."
            case .notMinedYet: return "That block hasn't been mined yet. Check the number, or pick a date instead."
            }
        }
    }

    /// Reads a typed block height. Spaces and separators between digits are ignored, and the
    /// digits of any keyboard count (Arabic, Persian or Hindi numerals as well as 0 to 9).
    static func check(_ text: String, now: Date = Date()) -> HeightCheck {
        let digits = text.filter { !$0.isWhitespace && !",.'\u{066C}".contains($0) }
        if digits.isEmpty { return .empty }
        guard digits.count <= 9 else { return .notANumber }
        var height = 0
        for character in digits {
            guard let digit = character.wholeNumberValue, (0...9).contains(digit) else {
                return .notANumber
            }
            height = height * 10 + digit
        }
        if height < earliestHeight { return .tooLow }
        if height > likelyTip(now: now) { return .notMinedYet }
        return .valid(height)
    }

    /// About how far the chain could have got at `now`, plus a week, so a phone clock that's a
    /// little off never refuses a real height. Counted at the fastest spacing that may apply,
    /// 20 seconds (NU7.1, ZIP 223, whenever it activates): too high only lets a typo through to
    /// the SDK, too low would refuse a real height.
    static func likelyTip(now: Date) -> Int {
        let seconds = max(0, now.timeIntervalSince(nu7Time))
        return nu7Height + Int(seconds / 20) + 7 * 4_320
    }

    /// The height handed to the SDK, which starts from its newest checkpoint at or below it.
    /// `estimate` is the SDK's estimate of the block at a date.
    static func birthday(for point: RestorePoint, estimate: (Date) -> Int) -> Int {
        var candidates: [Int] = []
        if let height = point.height {
            // One block earlier: a checkpoint holds the chain after its block, so a wallet whose
            // first funds came in the typed block still finds them.
            candidates.append(max(height - 1, earliestHeight))
        }
        if let date = point.date {
            candidates.append(estimate(RestoreStart.date(for: date)))
        }
        if candidates.isEmpty {
            candidates.append(estimate(RestoreStart.date(for: WalletDates.zignalFirst)))
        }
        return candidates.min() ?? earliestHeight
    }
}

/// ZIP-321 payment requests for the wallet.
enum PaymentRequest {
    private static let bech32Characters = Set("qpzry9x8gf2tvdw0s3jn54khce6mua7l")

    /// A mainnet unified address and nothing else: "u1" followed only by bech32 characters.
    /// Addresses from invites go into payment requests, so anything that could add request
    /// parameters ("&", "=", "?") or point elsewhere is rejected here.
    static func isShieldedAddress(_ address: String) -> Bool {
        guard address.hasPrefix("u1"), (20...1000).contains(address.count) else { return false }
        return address.dropFirst(2).allSatisfy { bech32Characters.contains($0) }
    }

    /// One zero-value payment per memo, all to `address`, in one transaction. The memos go on
    /// chain byte for byte: ZIP-321 carries them as base64url and the wallet writes them as is.
    static func memos(_ memos: [Data], to address: String) -> String {
        uri(memos.map { (address, "0", $0) })
    }

    /// The same with an amount (zatoshis) on each memo's payment: a chat's first message with
    /// postage (`Postage`). No payment is added, so the transaction has the size, the fee and
    /// the look of a first message without it. The caller has checked `amounts`
    /// (`Postage.isAllowed`): one for each memo.
    static func memos(_ memos: [Data], amounts: [Int64], to address: String) -> String {
        uri(zip(memos, amounts).map { (address, zec($0.1), $0.0) })
    }

    /// Payments of `amounts` (zatoshis) to `address`, without memos.
    static func payments(_ amounts: [Int64], to address: String) -> String {
        uri(amounts.map { (address, zec($0), nil) })
    }

    /// ZIP-321 indexes: the first payment has no index, the next ones use .1, .2, ...
    private static func uri(_ payments: [(address: String, amount: String, memo: Data?)]) -> String {
        var params: [String] = []
        for (i, payment) in payments.enumerated() {
            let suffix = i == 0 ? "" : ".\(i)"
            params.append("address\(suffix)=\(payment.address)")
            params.append("amount\(suffix)=\(payment.amount)")
            if let memo = payment.memo {
                params.append("memo\(suffix)=\(Base64URL.encode(memo))")
            }
        }
        return "zcash:?" + params.joined(separator: "&")
    }

    /// Zatoshis as a ZIP-321 decimal ZEC amount: "0.0001", "1", never exponent notation.
    static func zec(_ zatoshis: Int64) -> String {
        let whole = zatoshis / 100_000_000
        let fraction = zatoshis % 100_000_000
        guard fraction != 0 else { return "\(whole)" }
        var digits = String(format: "%08lld", fraction)
        while digits.hasSuffix("0") { digits.removeLast() }
        return "\(whole).\(digits)"
    }
}

/// Unpadded base64url (RFC 4648 section 5), as ZIP-321 and invite codes use.
enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        guard base64.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "/") }) else {
            return nil
        }
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }
}

/// The text form of a zkw invite, shown as a QR code or shared as text: "zignal:" + base64url.
///
/// Two kinds are read. Build 8 and later make "ZWI2" invites (protocol v0.4: the inviter's key
/// is a 67-byte P-521 key). "ZWI1" invites come from builds 1 to 7 (v0.3, 32-byte key): they
/// are recognised so the screen can say why they can't be used, and are never accepted.
enum InviteCode {
    static let prefix = "zignal:"
    private static let current = Data("ZWI2".utf8)
    private static let older = Data("ZWI1".utf8)

    static func encode(_ invite: Data) -> String {
        prefix + Base64URL.encode(invite)
    }

    /// Accepts the code with or without the prefix and ignores whitespace and line breaks.
    static func decode(_ text: String) -> Data? {
        var body = text.filter { !$0.isWhitespace }
        if body.lowercased().hasPrefix(prefix) { body.removeFirst(prefix.count) }
        guard let bytes = Base64URL.decode(body), bytes.count > 6,
              bytes.prefix(4) == current || bytes.prefix(4) == older else {
            return nil
        }
        return bytes
    }

    /// True for an invite made by a version before build 8. It can't start a chat any more: the
    /// person who made it has to update Zignal and make a new one.
    static func isOlderVersion(_ invite: Data) -> Bool {
        invite.prefix(4) == older
    }

    /// Length of the inviter's identity key in this kind of invite.
    private static func keyLength(_ invite: Data) -> Int {
        isOlderVersion(invite) ? 32 : 67
    }

    /// True for a code that asks for ZEC: a payment request, or an invite with anything added
    /// to it. An invite has no place for an amount and `decode` refuses all of these; this only
    /// decides which words the refusal uses (`ZignalError.codeAsksForZec`).
    static func asksForZec(_ text: String) -> Bool {
        let body = text.filter { !$0.isWhitespace }.lowercased()
        if ["zcash:", "zcash%3a", "amount=", "amount%3d"].contains(where: { body.contains($0) }) { return true }
        return body.hasPrefix(prefix) && body.contains { "?&=".contains($0) }
    }

    /// The address the invite asks to be paid at, as text. Nil if it runs past the end.
    static func address(_ invite: Data) -> String? {
        let bytes = [UInt8](invite)
        guard bytes.count > 6 else { return nil }
        let length = Int(bytes[4]) << 8 | Int(bytes[5])
        guard bytes.count >= 6 + length else { return nil }
        return String(bytes: bytes[6..<6 + length], encoding: .utf8)
    }

    /// The inviter's identity key, read from the invite layout in zkw-core (magic, address
    /// length, address, then that key): 67 bytes in a build 8 invite, 32 in an older one.
    static func inviterID(_ invite: Data) -> Data? {
        let bytes = [UInt8](invite)
        guard bytes.count > 6 else { return nil }
        let addressLength = Int(bytes[4]) << 8 | Int(bytes[5])
        let start = 6 + addressLength
        let length = keyLength(invite)
        guard bytes.count >= start + length else { return nil }
        return Data(bytes[start..<start + length])
    }

    /// Recognizes an invite seen before without keeping the invite itself: SHA-256 of its bytes.
    static func fingerprint(_ invite: Data) -> Data {
        Data(SHA256.hash(data: invite))
    }

    /// The invite's ID: its last 16 bytes in zkw-core's layout (magic, address length, address,
    /// keys, ID). The first message of the chat it starts carries the same ID
    /// (`ZkwMemo.inviteID`). Nil if the invite is too short to hold the inviter's key and an ID.
    static func inviteID(_ invite: Data) -> Data? {
        let bytes = [UInt8](invite)
        guard bytes.count > 6 else { return nil }
        let addressLength = Int(bytes[4]) << 8 | Int(bytes[5])
        guard bytes.count >= 6 + addressLength + keyLength(invite) + 16 else { return nil }
        return Data(bytes[(bytes.count - 16)...])
    }
}

/// The one rule for a contact's name, wherever it is typed: trimmed, 40 characters at most.
enum ContactName {
    /// The name as it is kept, or nil when nothing is left of it.
    static func clean(_ text: String) -> String? {
        let trimmed = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// The names typed for invites that haven't been answered yet (`InviteName`).
enum InviteNames {
    /// As many as wait at a time; one more pushes out the oldest.
    static let limit = 20
    /// How long a name waits for its invite's first message, in seconds: as long as an invite
    /// can work at the most. An invite stops working when its prekeys are dropped, 21 days
    /// after they were made (zkw-core, `SPK_LIFETIME_S` + `SPK_GRACE_S`), so 14 to 21 days
    /// after the invite was. A name never outlives the invite it was typed for.
    static let lifetime: UInt64 = 21 * 86_400

    /// Sets or changes the name for one invite; an empty name removes it.
    static func set(_ names: inout [InviteName], id: Data, name: String, made: UInt64) {
        names.removeAll { $0.id == id }
        guard let name = ContactName.clean(name) else { return }
        names.append(InviteName(id: id, name: name, made: made))
        if names.count > limit { names.removeFirst(names.count - limit) }
    }

    /// The name for the invite that was just answered, taken off the list.
    static func take(_ names: inout [InviteName], id: Data) -> String? {
        guard let index = names.firstIndex(where: { $0.id == id }) else { return nil }
        return names.remove(at: index).name
    }

    /// Drops the names whose invites are too old to be answered. `now` is the chain's time
    /// (`ChainClock`), never the phone's. Returns true if any went.
    static func dropExpired(_ names: inout [InviteName], now: UInt64) -> Bool {
        let before = names.count
        names.removeAll { now > $0.made && now - $0.made > lifetime }
        return names.count != before
    }
}

/// One shielded output of a wallet transaction, reduced to what decides whether it carries a
/// message for us. Mapped from the SDK's output type so this logic stays testable.
struct WalletOutput: Equatable {
    enum Memo: Equatable {
        /// The wallet hasn't fetched the full transaction yet, so the memo isn't known.
        case notFetched
        /// ZIP-302 binary memo: the 511 bytes after the leading 0xFF.
        case binary([UInt8])
        /// Text, empty or any other memo: not a zkw envelope.
        case other
    }

    /// The output was created by this wallet (our own sends and self-transfers).
    let fromUs: Bool
    let isChange: Bool
    let isShielded: Bool
    let memo: Memo
    /// Zatoshis in this output, as the wallet read them from the chain.
    var value: Int64 = 0
}

enum IncomingMemos {
    /// The 512-byte memos addressed to us in one transaction, or nil while the wallet is still
    /// fetching it (memos unknown). Our own outputs, change and transparent outputs never
    /// carry messages for us.
    static func extract(from outputs: [WalletOutput]) -> [Data]? {
        withValues(from: outputs)?.map { $0.memo }
    }

    /// The same memos, each with the zatoshis its output holds.
    static func withValues(from outputs: [WalletOutput]) -> [(memo: Data, value: Int64)]? {
        var found: [(memo: Data, value: Int64)] = []
        for output in outputs where output.isShielded && !output.fromUs && !output.isChange {
            switch output.memo {
            case .notFetched:
                return nil
            case .binary(let bytes):
                if let memo = fullMemo(binary: bytes) { found.append((memo, max(0, output.value))) }
            case .other:
                continue
            }
        }
        return found
    }

    /// Rebuilds the 512-byte memo from the bytes after its 0xFF marker.
    static func fullMemo(binary bytes: [UInt8]) -> Data? {
        guard bytes.count <= 511 else { return nil }
        var memo = Data([0xFF])
        memo.append(contentsOf: bytes)
        memo.append(Data(count: 512 - memo.count))
        return memo
    }
}

enum SentMemos {
    /// The 512-byte memos one of our own transactions carried to other wallets, or nil while
    /// the wallet is still fetching it. Change and transparent outputs carry no messages, and
    /// Prepare's payments to ourselves have empty memos.
    static func extract(from outputs: [WalletOutput]) -> [Data]? {
        var memos: [Data] = []
        for output in outputs where output.isShielded && output.fromUs && !output.isChange {
            switch output.memo {
            case .notFetched:
                return nil
            case .binary(let bytes):
                if let memo = IncomingMemos.fullMemo(binary: bytes) { memos.append(memo) }
            case .other:
                continue
            }
        }
        return memos
    }
}

/// One of our own transactions, with the 512-byte memos it carried to other wallets.
struct SentTransaction: Equatable {
    let txid: Data
    let memos: [Data]
    /// In a block. Otherwise it is still waiting to be mined and hasn't expired.
    let mined: Bool
}

/// Sends cut short by a lock or a crash. `LoadedProfile.load` shows them as failed because it
/// can't know whether their transaction reached the network. This finds the ones the wallet
/// holds, so they aren't paid for twice.
enum InterruptedSends {
    /// For each failed outgoing message whose first memo one of our transactions carried:
    /// - a mined transaction marks it delivered;
    /// - one still waiting to be mined marks it sent, but only if the send was interrupted. A
    ///   send the server refused also leaves an unbroadcast transaction in the wallet, and that
    ///   message must stay ready to send again.
    /// A sent message then turns delivered once mined, or failed again if it expires, and
    /// keeps its memos for that case. Returns true if any message changed.
    static func reconcile(_ messages: inout [ChatMessage], sent: [SentTransaction]) -> Bool {
        var byMemo: [Data: SentTransaction] = [:]
        for tx in sent {
            // A mined copy wins over one still waiting (a message sent twice).
            for memo in tx.memos where byMemo[memo]?.mined != true { byMemo[memo] = tx }
        }
        var changed = false
        for i in messages.indices where messages[i].outgoing && messages[i].status == .failed {
            guard let first = messages[i].pendingMemos?.first, let tx = byMemo[first],
                  tx.mined || messages[i].interrupted == true else { continue }
            messages[i].txid = tx.txid
            messages[i].interrupted = nil
            if tx.mined {
                messages[i].status = .delivered
                messages[i].pendingMemos = nil
            } else {
                messages[i].status = .sent
            }
            changed = true
        }
        return changed
    }

    /// True while a send cut short by a lock or a crash waits for the wallet's first check after
    /// unlock: the chat shows "Checking…" instead of "Not sent". Send again is safe either way.
    static func isBeingChecked(_ message: ChatMessage, checked: Bool) -> Bool {
        !checked && message.outgoing && message.status == .failed && message.interrupted == true
    }

    /// What such a message says while it waits. The check runs once the wallet has caught up
    /// with the network; when that takes long (no server reached, or a long sync), it says so.
    /// Sending again needs the network too, so the button still waits.
    static func checkingText(takingLong: Bool) -> String {
        takingLong
            ? "Still checking whether it went out: the wallet hasn't caught up with the network yet. Zignal keeps trying."
            : "Checking whether it went out…"
    }

    /// Our transaction still waiting to be mined that carries a message's first memo, if the
    /// wallet holds one. "Send again" sends that same transaction again instead of a new one:
    /// the SDK keeps resending it on its own, so a new one could be paid for twice.
    static func waitingCopy(of firstMemo: Data, in sent: [SentTransaction]) -> SentTransaction? {
        sent.first { !$0.mined && $0.memos.contains(firstMemo) }
    }
}

/// When one of our transactions counts as expired: it was never mined, and the wallet has
/// scanned past its expiry height, so it has read every block the transaction could be in.
/// Measured from the wallet's fully scanned height, never from the chain tip: after a long
/// pause the tip is far ahead of what has been scanned, and a message mined meanwhile would
/// show as not sent, and "Tap to send again" would pay for it twice.
enum TransactionExpiry {
    static func hasExpired(minedHeight: Int?, expiryHeight: Int?, fullyScanned: Int) -> Bool {
        guard minedHeight == nil, let expiryHeight, expiryHeight > 0 else { return false }
        return fullyScanned > expiryHeight
    }
}

/// What "Tap to send again" does for a message that shows as not sent (`ProfileSession.retry`).
/// It never pays for a message twice: while one of its transactions may still be mined, or
/// the wallet couldn't be read, nothing new goes out.
enum SendAgain: Equatable {
    /// Nothing is sent: the wallet holds a copy that may still be mined and hasn't caught up
    /// with the network yet, a copy is mined already (the next pass marks it delivered), or
    /// the wallet's transactions couldn't be read.
    case wait
    /// The wallet has caught up and its copy is still waiting to be mined: that same
    /// transaction goes out again, with no new fee.
    case resend(Data)
    /// No copy can be mined any more (none was made, or it expired): a new transaction.
    case sendNew

    /// `sent`: our transactions that are mined or may still be (`WalletEngine.sentMemos`), nil
    /// if they couldn't be read. `caughtUp`: `WalletEngine.isCaughtUp`.
    static func step(firstMemo: Data, sent: [SentTransaction]?, caughtUp: Bool) -> SendAgain {
        guard let sent else { return .wait }
        if sent.contains(where: { $0.mined && $0.memos.contains(firstMemo) }) { return .wait }
        guard let copy = InterruptedSends.waitingCopy(of: firstMemo, in: sent) else { return .sendNew }
        return caughtUp ? .resend(copy.txid) : .wait
    }

    /// Whether sending again must encrypt the text again as a new message, instead of sending
    /// the saved memos once more. Asked only when no copy of the message can be mined any more
    /// (`sendNew`).
    ///
    /// A message's memos carry a tag made from the UTC day they were written on, and the
    /// contact's phone reads a message only when it is mined the day before, on, or the day
    /// after that day (zkw-core, `Session::tags`). Saved memos sent again later than that are
    /// paid for, shown as delivered here, and never read there. So on any other day than the
    /// one they were made on, the text is encrypted again with today's tag: a transaction
    /// lasts under an hour, so it is mined today or tomorrow. On the same day the saved memos
    /// go out again, and the chat's keys don't move. A chat's first message has no day in its
    /// tag and always goes out as it is.
    /// `taggedAt`: `ChatMessage.taggedAt`; nil (not known) counts as another day. `now`: the
    /// chain's time, in seconds.
    static func needsNewMessage(firstMemo: Data, taggedAt: UInt64?, now: UInt64) -> Bool {
        guard !ZkwMemo.opensChat(firstMemo) else { return false }
        guard let taggedAt else { return true }
        return taggedAt / secondsPerDay != now / secondsPerDay
    }

    private static let secondsPerDay: UInt64 = 86_400

    static let waitText = "Checking whether this message already went out. The wallet is still catching up with the network, so nothing was sent again. Try again once it says Up to date."
}

/// zkw envelopes as they look in a memo. Their header can be read without any key.
/// Both protocols share the header's layout and differ in its version byte.
enum ZkwMemo {
    /// The memo starts like a zkw envelope: 0xFF, "ZW", then version 2 (protocol v0.3, chats
    /// made before build 8) or 3 (v0.4, build 8).
    static func isEnvelope(_ memo: Data) -> Bool {
        memo.count == 512 && memo.starts(with: [0xFF, 0x5A, 0x57])
            && (memo[memo.startIndex + 3] == 0x02 || memo[memo.startIndex + 3] == 0x03)
    }

    /// The envelope is a chat's first message (type INIT).
    static func opensChat(_ memo: Data) -> Bool {
        isEnvelope(memo) && memo[memo.startIndex + 4] == 0x03
    }

    /// How many memos the message this envelope belongs to was split into (1 to 15), read
    /// from its header (zkw-core, `envelope.rs`: byte 14). Nil for anything else.
    static func parts(_ memo: Data) -> Int? {
        guard isEnvelope(memo) else { return nil }
        let total = Int(memo[memo.startIndex + 14])
        return (1...15).contains(total) ? total : nil
    }

    /// The ID of the invite that a chat's first message answers, read from the message's own
    /// memos. An INIT message's first part starts with that ID, in the clear (zkw-core,
    /// `session::initiate`), and the core accepts the message only for an invite it made
    /// itself. `memo` is the memo that completed the message, and `memos` the transaction's
    /// memos in the order they were read. The ID is taken only from the one first part of the
    /// same message (same message ID, tag and number of parts) that comes before `memo`, as the
    /// core read it. Two such first parts, which only someone holding two of this phone's
    /// invites could make, leave it unknown which one the core used: nil, so no name is given.
    /// Nil for every other memo.
    static func inviteID(opening memo: Data, among memos: [Data]) -> Data? {
        guard opensChat(memo), let end = memos.firstIndex(of: memo) else { return nil }
        let done = [UInt8](memo)
        var found: [UInt8]?
        for (index, candidate) in memos.enumerated() where opensChat(candidate) {
            let bytes = [UInt8](candidate)
            // Only memos the core itself reads for this message count: the same protocol version,
            // and a body length that fits in a memo (zkw-core, `Envelope::decode`: at most 487).
            guard bytes[3] == done[3], Int(bytes[23]) << 8 | Int(bytes[24]) <= 487 else { continue }
            guard bytes[13] == 0, bytes[14] == done[14], Array(bytes[5..<13]) == Array(done[5..<13]),
                  Array(bytes[15..<23]) == Array(done[15..<23]) else { continue }
            guard found == nil, index <= end else { return nil }
            found = bytes
        }
        guard let first = found, Int(first[23]) << 8 | Int(first[24]) >= 16 else { return nil }
        return Data(first[25..<41])
    }
}

/// The small line under each message: when, how many memos, and its status.
enum MessageCaption {
    /// How much of a message's date its caption shows.
    enum When: Equatable {
        /// Today: the time alone.
        case time
        /// Another day of this year: month, day and time.
        case dayAndTime
        /// Another year: the full date and the time.
        case dateAndTime
    }

    static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> When {
        if calendar.isDate(date, inSameDayAs: now) { return .time }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) { return .dayAndTime }
        return .dateAndTime
    }

    static func dateText(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        switch when(date, now: now, calendar: calendar) {
        case .time:
            return date.formatted(date: .omitted, time: .shortened)
        case .dayAndTime:
            return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        case .dateAndTime:
            return date.formatted(date: .abbreviated, time: .shortened)
        }
    }

    /// "1 memo", "3 memos"; nil when the count isn't known (0).
    static func memos(_ count: Int) -> String? {
        if count < 1 { return nil }
        return count == 1 ? "1 memo" : "\(count) memos"
    }

    /// The status in words. `network` is false for the demo contact, whose messages never touch
    /// the network: the ones going out show no status. `waitingForReply`: nothing from the
    /// contact has been read in this chat yet (`FirstReply`).
    static func status(_ message: ChatMessage, network: Bool, waitingForReply: Bool) -> String? {
        guard message.outgoing else { return "received" }
        guard network else { return nil }
        switch message.status {
        case .sending:
            return "sending"
        case .sent:
            return "sent"
        case .delivered:
            // In a block, which is all "delivered" can mean. Say so while nothing has come back.
            return waitingForReply ? "sent, waiting for a first reply" : "delivered"
        case .failed:
            return "not sent"
        case .received:
            return nil
        }
    }

    /// When and how many memos: "Dec 8, 1:44 PM, 2 memos".
    static func whenAndMemos(_ message: ChatMessage, now: Date = Date(), calendar: Calendar = .current) -> String {
        [dateText(message.date, now: now, calendar: calendar), memos(message.memoCount)]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    /// The whole line: "Dec 8, 1:44 PM, 2 memos, delivered".
    static func text(_ message: ChatMessage, network: Bool, waitingForReply: Bool, now: Date = Date(),
                     calendar: Calendar = .current) -> String {
        [whenAndMemos(message, now: now, calendar: calendar),
         status(message, network: network, waitingForReply: waitingForReply)]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}

/// In what order received transactions are read, and when one is finished with.
///
/// A contact can send a second message before their first is mined. The wallet may then list
/// the second one first, and it can only be read once the first has opened the chat.
enum IncomingReading {
    /// How long a transaction with zkw memos that can't be read yet keeps being tried.
    static let retryWindow: UInt64 = 2 * 86_400

    /// Indexes into `memos` (one list per transaction): transactions that open a chat first,
    /// otherwise in the order given.
    static func order(_ memos: [[Data]]) -> [Int] {
        let opens = memos.map { $0.contains(where: ZkwMemo.opensChat) }
        return memos.indices.filter { opens[$0] } + memos.indices.filter { !opens[$0] }
    }

    /// Whether a transaction is finished with, so it isn't read again. One with zkw memos that
    /// couldn't be read is tried again for `retryWindow` after it was sent (`sentAt`, its block
    /// time): the message that opens its chat may still be on its way. `now` is the chain's time
    /// (`ChainClock`), never the phone's; 0 while it isn't known, or while it doesn't match its
    /// block's height (`ChainClock.agreed`), which keeps trying.
    static func isDone(read: Bool, complete: Bool, memos: [Data], sentAt: UInt64, now: UInt64) -> Bool {
        if read { return true }
        // Until the wallet has scanned every block, anything may still be missing.
        guard complete else { return false }
        guard memos.contains(where: ZkwMemo.isEnvelope) else { return true }
        return now > sentAt && now - sentAt > retryWindow
    }
}

/// A chat nothing has come back on yet. Its messages are in blocks (all "delivered" can mean),
/// but nothing shows that the contact's phone could read them: an invite that was used before,
/// crossed invites and a contact who restored their profile all look the same from here.
enum FirstReply {
    /// True while no message from the contact has been read in this chat.
    static func isWaiting(_ thread: [ChatMessage]) -> Bool {
        !thread.contains { !$0.outgoing }
    }
}

/// The clock Zignal's protocol runs on: the time in the chain's own blocks, not the phone's date.
///
/// The contact reads each message at its block time, and picks its chat by a tag that changes
/// every UTC day. If the sender picked the day from the phone's clock, a phone whose date was 2
/// or more days off sent messages nobody could read, shown as delivered. Prekeys (and so
/// invites) were stamped with the phone's date too, so a wrong date made invites expire early,
/// or live too long. Now both sides use block times from the same chain.
///
/// Block times reach the wallet through its light server, which can be wrong or lie. So the
/// chain's time is checked against the height clock (`HeightClock`, `reading`): a time more
/// than a day off is replaced by the height's; steps that can't be undone wait while they
/// don't match (`agreed`), and the chat list says so (`disagree`). The phone's date plays no
/// part: a phone with a wrong date works normally.
enum ChainClock {
    /// How far (in blocks) the newest scanned block may be behind the chain tip the server
    /// reports and still count as "now": 2 hours at 25 seconds a block, 6 at 75. The contact
    /// accepts the day before and after, so anything under a day would still be read.
    static let maxLag = 288

    /// The chain's time in Unix seconds, from the newest block the wallet has scanned: nil while
    /// that block is more than `maxLag` blocks behind the tip (the wallet is still catching up),
    /// or when either height or the time is unknown.
    static func time(scannedHeight: Int, scannedTime: Int, tipHeight: Int) -> UInt64? {
        guard scannedHeight > 0, tipHeight > 0, scannedTime > 0,
              tipHeight - scannedHeight <= maxLag else { return nil }
        return UInt64(scannedTime)
    }

    /// How far the chain's time may be from what its block's height says: a day (`HeightClock`).
    static let tolerance = HeightClock.tolerance

    /// The chain's time after the height check: the server's block time while it matches the
    /// block's height (`agrees`), otherwise the height's.
    struct Reading: Equatable, Sendable {
        let time: UInt64
        let agrees: Bool
    }

    /// Checks `chain`, the time of the block at `height`, against the height clock. Nil while the
    /// chain's time isn't known, and for a block the height clock can't date
    /// (`HeightClock.reading`).
    static func reading(chain: UInt64?, height: Int) -> Reading? {
        guard let chain, let checked = HeightClock.reading(claimed: chain, height: height) else { return nil }
        return Reading(time: checked.time, agrees: !checked.mismatch)
    }

    /// True when the server's block time is more than a day away from what its height says.
    /// The chat list says so.
    static func disagree(_ reading: Reading?) -> Bool {
        reading?.agrees == false
    }

    /// The time for steps that can't be undone (dropping old prekeys, which ends every invite
    /// made from them, and giving up on a transaction that couldn't be read) and for making an
    /// invite: the chain's time, but only while it matches its block's height. Nil otherwise, so
    /// a lying server alone never destroys anything. Messages still go out and are read on the
    /// height-checked time either way.
    static func agreed(_ reading: Reading?) -> UInt64? {
        guard let reading, reading.agrees else { return nil }
        return reading.time
    }
}

/// A wallet that has read every block says "Up to date" even when no block has come for hours,
/// and then looks broken: nothing sent is confirmed and nothing arrives. That happens when the
/// Zcash network stops (for an upgrade, or a fault), and when a light server's own node has
/// stopped following it. Zignal says so then (`WalletEngine.networkPaused`). Nothing else
/// changes: messages can still be written and sent, and wait.
///
/// Unlike the clocks above, this compares a block's time with the phone's date, because only
/// the phone knows how long ago a block was. It is shown and nothing more: no message, key or
/// invite depends on it. A phone whose date is more than 30 minutes ahead can show it when
/// nothing is wrong; one whose date is behind never shows it.
enum NetworkPause {
    /// How old the newest block must be before the network counts as paused: 30 minutes, which
    /// is 72 blocks at 25 seconds each.
    static let after: UInt64 = 30 * 60

    /// True when a block with this header time (Unix seconds) is at least `after` old at `now`.
    /// False for a time that isn't known and for one ahead of `now`.
    static func blockIsOld(blockTime: Int, now: UInt64) -> Bool {
        guard blockTime > 0 else { return false }
        let time = UInt64(blockTime)
        return now >= time && now - time >= after
    }

    /// True when the server, asked just now, has no block above the newest one the wallet has
    /// scanned, and that block is old (`blockIsOld`). A server that is one block ahead has a
    /// new block, so nothing is paused. A wallet still catching up, and heights that aren't
    /// known (0), say nothing.
    static func paused(scannedHeight: Int, scannedTime: Int, serverTip: Int, now: UInt64) -> Bool {
        guard scannedHeight > 0, serverTip > 0, serverTip <= scannedHeight else { return false }
        return blockIsOld(blockTime: scannedTime, now: now)
    }

    /// The wallet row's status while paused, in place of "Up to date".
    static let status = "Network paused"
    /// The chat list's heading while paused, and the words under it.
    static let title = "The Zcash network looks paused"
    static let note = "This server has had no new block for more than 30 minutes, going by this phone's date. Your chats and your ZEC are safe. A message sent now waits until blocks come again; if it then shows as not sent, tap it to send it again. If only this server has stopped, another one under Network will be up to date."
    /// Under a chat's message field while paused.
    static let chatHint = "The Zcash network looks paused. A message sent now waits until blocks come again."
}

/// In an emergency Zcash can freeze its private pools: blocks keep coming, but none may hold a
/// private transaction, so no Zignal message can go out and `NetworkPause` says nothing. How a
/// server would word its refusal isn't known, so this goes by the blocks the wallet has scanned:
/// an hour of them without one Ironwood action. (Measured Nov 25, 2026: at least 15 transactions
/// with Ironwood actions in every 100 blocks.) It is shown and nothing more: nothing is held
/// back because of it.
enum PoolPause {
    /// How many blocks in a row must hold nothing: an hour at 25 seconds a block.
    static let blocks = 144

    /// True when the wallet's newest `blocks` blocks hold no Ironwood action at all. A wallet that
    /// has scanned fewer blocks says nothing.
    static func looksFrozen(blocks scanned: Int, actions: Int) -> Bool {
        scanned >= blocks && actions == 0
    }

    /// The wallet row's status while the pool looks frozen, in place of "Up to date".
    static let status = "Private pool paused"
    /// The chat list's heading, and the words under it.
    static let title = "Zcash's private payments look paused"
    static let note = "New blocks are coming, but none in the last hour holds a private payment. Zcash can pause them in an emergency. Your chats are safe on this phone and your ZEC stays where it is, but messages can't go out until the pause ends. Then tap a message that shows as not sent to send it again."
    /// Under a chat's message field.
    static let chatHint = "Zcash's private payments look paused. A message sent now probably won't go out."
}

/// Chats made before build 8 use X25519, Ed25519 and ML-KEM-768, a step below what every new chat
/// has (P-521 with ML-KEM-1024). They have a last day: after it nothing is written in them, what
/// arrives is still shown, and a new invite starts a chat with the stronger encryption
/// (`ProfileSession.olderChatEnded`). One date for everybody, on the chain's time, so both sides
/// of a chat stop on the same day whatever their phones' clocks say.
enum OlderChats {
    /// The first second after `lastDay`, in Unix seconds (UTC).
    static let end: UInt64 = 1_802_131_200
    static let lastDay = "February 8, 2027"

    static func haveEnded(at chainTime: UInt64) -> Bool { chainTime >= end }

    /// Under the chat's name in the chat list, before and after.
    static let rowBefore = "Read-only after \(lastDay)"
    static let rowAfter = "Read-only: older encryption"
}

/// A phone below iOS 26 has no ML-KEM in its Secure Enclave, so what Zignal keeps there is sealed
/// by P-256 alone (`DeviceSecrets`). The chat list says so, and that Zignal will need iOS 26.
/// "Not now" puts it off for 30 days.
enum OlderIOS {
    static let pause: TimeInterval = 30 * 86_400
    static let title = "Zignal will need iOS 26 or later"
    static let note = "The keys Zignal keeps on this iPhone have a classical lock only. iOS 26 and later add a post-quantum one. Before the end of 2027 Zignal will stop working on older versions. iPhone 11 and newer can update: Settings > General > Software Update."

    static var isOlder: Bool {
        #if DEBUG
        // Debug builds only, to preview the message on a newer iPhone: with the launch argument
        // `-ZignalDebugOlderIOS YES`. Not in Release builds.
        if UserDefaults.standard.bool(forKey: "ZignalDebugOlderIOS") { return true }
        #endif
        return !DeviceSecrets.postQuantumAvailable
    }
}

/// The chain's time worked out from block height alone, to check the block times the light
/// server supplies (a server could date a block weeks ahead). No phone clock and no network:
/// anchored to checkpoints the SDK ships, and to the block spacing each network upgrade sets
/// (75 seconds; 25 from NU7, block 3,543,405, ZIP 218). Between two anchors, the difference
/// between the spacing and the real time is spread evenly. Never re-anchored from what a
/// server says. Measured Nov 25, 2026: 6 minutes off, 13 days after the newest anchor.
enum HeightClock {
    struct Anchor: Equatable, Sendable {
        let height: Int
        let time: UInt64
    }

    /// Mainnet checkpoints the SDK ships (`Resources/checkpoints/mainnet`), oldest first. The
    /// newest one it ships must be the last: a test checks, so an SDK update with a newer
    /// checkpoint asks for it here.
    static let anchors = [Anchor(height: 3_390_000, time: 1_782_372_852),
                          Anchor(height: 3_565_000, time: 1_794_477_230)]

    /// Seconds per block from each height on. A network upgrade that changes the spacing comes
    /// with an SDK update (without one the wallet stops following the chain); its row goes here.
    static let spacing: [(from: Int, seconds: Int64)] = [(0, 75), (3_543_405, 25)]

    /// How far a block's time may be from the height clock: a day.
    static let tolerance: UInt64 = 86_400

    /// The highest block height the clock dates. Block heights are 32-bit numbers in Zcash; a
    /// larger one can only come from a broken or lying server, and would overflow the
    /// arithmetic below.
    static let maxHeight = Int(UInt32.max)

    /// The expected time of the block at `height`, in Unix seconds; nil below the oldest anchor
    /// and above `maxHeight`.
    static func time(at height: Int) -> UInt64? {
        guard let first = anchors.first, let last = anchors.last,
              height >= first.height, height <= maxHeight else { return nil }
        let seconds: Int64
        if height >= last.height {
            seconds = Int64(last.time) + elapsed(from: last.height, to: height)
        } else {
            guard let upper = anchors.firstIndex(where: { $0.height > height }), upper > 0 else { return nil }
            let low = anchors[upper - 1], high = anchors[upper]
            let drift = (Int64(high.time) - Int64(low.time)) - elapsed(from: low.height, to: high.height)
            seconds = Int64(low.time) + elapsed(from: low.height, to: height)
                + drift * Int64(height - low.height) / Int64(high.height - low.height)
        }
        return seconds > 0 ? UInt64(seconds) : nil
    }

    /// Seconds from height `a` to height `b` by the spacing table (negative when `b` is lower).
    static func elapsed(from a: Int, to b: Int) -> Int64 {
        if b < a { return -elapsed(from: b, to: a) }
        var total: Int64 = 0
        for (index, step) in spacing.enumerated() {
            let end = index + 1 < spacing.count ? spacing[index + 1].from : Int.max
            let low = max(a, step.from), high = min(b, end)
            if high > low { total += Int64(high - low) * step.seconds }
        }
        return total
    }

    /// The time to read a transaction at: the server's block time while it is within a day of
    /// the height clock, otherwise the height clock's, with `mismatch` set. Nil without a
    /// height, and for a height the clock can't date (below the oldest anchor, which is older
    /// than Zignal itself, or above `maxHeight`): the time isn't known then, and the server's
    /// word alone is never taken for it.
    static func reading(claimed: UInt64?, height: Int?) -> (time: UInt64, mismatch: Bool)? {
        guard let height, let expected = time(at: height) else { return nil }
        guard let claimed else { return (expected, false) }
        let apart = claimed > expected ? claimed - expected : expected - claimed
        return apart > tolerance ? (expected, true) : (claimed, false)
    }
}

/// Whether "Prepare for chatting" would help right now.
///
/// Each message spends one note. Its change comes back as a new note of almost the same value,
/// but that note stays locked until it has 3 confirmations. So after one split the wallet keeps
/// about the same number of notes, and splitting again only helps once they have been worn
/// down by fees, or when new funds arrived as one note. The SDK doesn't report how many notes
/// the wallet holds, so the count is estimated from the spendable balance and the note value
/// of the last split.
enum ChatReadiness: Equatable, Sendable {
    /// About this many messages can go out back to back now. No split needed.
    case ready(messages: Int)
    /// Funds or change are confirming. Wait instead of splitting.
    case confirming
    /// Splitting would let several messages go out in a row.
    case prepare
    /// Too little confirmed ZEC to split. Single messages may still work.
    case notEnough(minimum: Int64)

    /// Notes a split aims for: enough for a burst of messages while earlier change confirms.
    static let target = 5
    /// With at least this many spendable notes, a split isn't worth its fee.
    static let readyAt = 3

    /// `postage`: what arrived as postage with chats this profile still has (`Postage.received`).
    static func assess(spendable: Int64, pending: Int64, preparedNoteValue: Int64?,
                       postage: [Int64] = []) -> ChatReadiness {
        if let value = preparedNoteValue, value > 0 {
            let now = Int(spendable / value)
            if now >= readyAt { return .ready(messages: now) }
            // The notes still exist; recent messages locked some of them until their change confirms.
            if Int((spendable + pending) / value) >= readyAt { return .confirming }
        }
        let minimum = PrepareSplit.minimum(count: target)
        if spendable >= minimum { return .prepare }
        // Too little to split, but postage arrives split already.
        let notes = Postage.notesReady(spendable: spendable, pending: pending, postage: postage)
        if notes >= readyAt { return .ready(messages: notes) }
        return pending > 0 ? .confirming : .notEnough(minimum: minimum)
    }
}

/// The arithmetic of "Prepare for chatting": `count - 1` new notes paid to ourselves, plus the
/// change, which becomes the last note.
enum PrepareSplit {
    /// The smallest note worth making: room for a few messages' fees.
    static let minimumNote: Int64 = 20_000

    /// The standard fee per logical action: 1,000 zatoshis on mainnet since block 3,590,000
    /// (ZIP 2009; 5,000 before). The wallet library sets the real fee of every transaction;
    /// this is the app's own arithmetic, for splitting and for its texts.
    static let feePerAction: Int64 = 1_000

    /// ZIP 317 fee: `feePerAction` per logical action, at least 2. In one shielded pool the
    /// actions are the larger of the spends and the outputs (change included).
    static func fee(spends: Int, outputs: Int) -> Int64 {
        feePerAction * Int64(max(2, spends, outputs))
    }

    /// Smallest spendable balance that splits into `count` notes from a single spend.
    static func minimum(count: Int) -> Int64 {
        minimumNote * Int64(count) + fee(spends: 1, outputs: count)
    }

    /// Value of each new note once `fee` is paid. The change is at least as large.
    static func noteValue(spendable: Int64, count: Int, fee: Int64) -> Int64 {
        (spendable - fee) / Int64(max(1, count))
    }
}

/// Postage: a little ZEC that goes to a new contact with a chat's first message, so they can
/// answer without buying any first.
///
/// The rules:
/// - Only the person who scans or pastes an invite can add it, by a switch that is off until
///   they turn it on, and after a question that names the amount. Nothing a contact, an invite
///   or a message says can ask for it or change it.
/// - It goes with a chat's first message to someone who isn't a contact yet, and never again in
///   that chat: not on Start over, not on linking chats, not for the demo contact.
/// - At most `hardCap`. `WalletEngine.send` checks the cap and the first-message rule once more,
///   just before the wallet is asked to pay; more than that is refused, never trimmed.
///
/// The ZEC sits on the first message's own memo outputs, in `notes` equal parts, so the contact
/// gets that many notes to spend and the transaction costs and looks the same as without it.
enum Postage {
    /// What can be picked, in messages.
    static let sizes = [10, 25, 50]
    /// How many notes it arrives in. A chat's first message always has at least this many memos.
    static let notes = 5
    /// The most one first message can carry: 0.01 ZEC.
    static let hardCap: Int64 = 1_000_000

    /// The network fee of a one-memo message: one memo and the change.
    static let messageFee = PrepareSplit.fee(spends: 1, outputs: 2)

    /// What postage for `messages` one-memo messages comes to, in zatoshis.
    static func total(messages: Int) -> Int64 { Int64(messages) * messageFee }

    /// About how many one-memo messages `total` zatoshis pay for.
    static func messages(total: Int64) -> Int { Int(max(0, total) / messageFee) }

    /// How many memos a chat's first message takes for a text of this many UTF-8 bytes: 5 up to
    /// 318 bytes, then one for every 487 more (zkw-core v0.4, `initiate`; a test compares them).
    static func firstMessageMemos(textBytes: Int) -> Int {
        textBytes <= 318 ? 5 : 5 + (textBytes - 318 + 486) / 487
    }

    /// The network fee of a first message of `memos` memos, paid from one note.
    static func firstMessageFee(memos: Int) -> Int64 {
        PrepareSplit.fee(spends: 1, outputs: memos + 1)
    }

    /// Whether the sender still has at least `keeping` messages' worth once the first message
    /// and its postage are paid.
    static func isCovered(messages: Int, keeping: Int, spendable: Int64, memos: Int) -> Bool {
        spendable - firstMessageFee(memos: memos) - total(messages: messages) >= total(messages: keeping)
    }

    /// The sizes this wallet can give and still send at least 10 messages of its own. Empty:
    /// postage isn't offered.
    static func offered(spendable: Int64, memos: Int) -> [Int] {
        sizes.filter { isCovered(messages: $0, keeping: 10, spendable: spendable, memos: memos) }
    }

    /// The size picked when the switch is turned on: 25 if the sender keeps at least 25 messages'
    /// worth, otherwise 10 if that is offered. 50 is only ever picked by hand.
    static func preselected(spendable: Int64, memos: Int) -> Int? {
        if isCovered(messages: 25, keeping: 25, spendable: spendable, memos: memos) { return 25 }
        return offered(spendable: spendable, memos: memos).contains(10) ? 10 : nil
    }

    /// The zatoshis for each of `memos` memo outputs: `notes` equal parts on the first ones and
    /// nothing on the rest. All zero without postage. Throws for a total that is over the cap,
    /// doesn't split evenly or has too few memos to sit on; nothing is ever rounded or trimmed.
    static func amounts(total: Int64?, memos: Int) throws -> [Int64] {
        guard let total else { return Array(repeating: 0, count: memos) }
        guard total > 0, total <= hardCap, total % Int64(notes) == 0, memos >= notes else {
            throw ZignalError.postageRefused
        }
        return (0..<memos).map { $0 < notes ? total / Int64(notes) : 0 }
    }

    /// The wallet's own check, just before it is asked to pay: one amount for each memo, none
    /// negative, at most `hardCap` together, and any ZEC at all only with a chat's first message.
    static func isAllowed(_ amounts: [Int64], for memos: [Data]) -> Bool {
        guard amounts.count == memos.count, amounts.allSatisfy({ (0...hardCap).contains($0) }) else { return false }
        let sum = amounts.reduce(0, +) // at most 15 amounts of at most `hardCap`: can't overflow
        if sum == 0 { return true }
        return sum <= hardCap && memos.allSatisfy(ZkwMemo.opensChat)
    }

    /// The postage that came with a chat's first message, from what the wallet received and never
    /// from anything the message says. `opening`: the memo that completed the message. Counts the
    /// outputs that carried that same message, and only notes that each pay for a message of
    /// their own: smaller ones can add up to an amount that no message can be paid from. Nil if
    /// none does.
    static func received(opening memo: Data, among outputs: [(memo: Data, value: Int64)]) -> Int64? {
        guard ZkwMemo.opensChat(memo) else { return nil }
        let whole = [UInt8](memo)
        let total = outputs.reduce(Int64(0)) { sum, output in
            guard ZkwMemo.opensChat(output.memo), output.value >= messageFee else { return sum }
            let part = [UInt8](output.memo)
            // Same version, tag, number of parts and message ID (zkw-core, `envelope.rs`).
            guard part[3] == whole[3], part[5..<13] == whole[5..<13], part[14..<23] == whole[14..<23] else { return sum }
            let (next, overflow) = sum.addingReportingOverflow(output.value)
            return overflow ? sum : next
        }
        return messages(total: total) > 0 ? total : nil
    }

    /// At least this many notes are ready to spend in a wallet that holds nothing but postage,
    /// each at most one part of the postage it came with. 0 when the wallet holds more than
    /// arrived as postage: then the other notes' sizes aren't known.
    static func notesReady(spendable: Int64, pending: Int64, postage: [Int64]) -> Int {
        let arrived = postage.reduce(Int64(0)) { sum, total in
            let (next, overflow) = sum.addingReportingOverflow(total)
            return overflow ? .max : next
        }
        guard spendable > 0, pending >= 0, spendable <= arrived, pending <= arrived - spendable,
              let part = postage.map({ $0 / Int64(notes) }).max(), part >= messageFee else { return 0 }
        let count = spendable / part + (spendable % part == 0 ? 0 : 1)
        return Int(min(count, Int64(notes * postage.count)))
    }

    /// What sending a failed first message with postage again can do.
    enum Again: Equatable, Sendable {
        /// The postage is covered as when it was confirmed: the same amount goes out.
        case same
        /// The message can still go out, but not with its postage and 10 messages' worth kept.
        case onlyWithout
        /// Not even the message can be paid for.
        case notEnough
    }

    /// The rule of `isCovered` once more, on what the wallet holds now: ZEC may have been spent
    /// in other chats since the first try.
    static func again(total: Int64, spendable: Int64, memos: Int) -> Again {
        guard spendable >= firstMessageFee(memos: memos) else { return .notEnough }
        return isCovered(messages: messages(total: total), keeping: 10, spendable: spendable, memos: memos)
            ? .same : .onlyWithout
    }

    /// "Postage from Sam: about 25 messages", or "Postage for Sam: ..." on the sender's side. Nil
    /// for a message without postage.
    static func line(_ message: ChatMessage, name: String) -> String? {
        guard let total = message.postage else { return nil }
        let count = messages(total: total)
        guard count > 0 else { return nil }
        return "Postage \(message.outgoing ? "for" : "from") \(name): about \(count) \(count == 1 ? "message" : "messages")"
    }
}

/// Amounts for display: ZEC with up to 8 decimals, trailing zeros trimmed.
enum ZecFormat {
    static func string(_ zatoshis: Int64) -> String {
        let sign = zatoshis < 0 ? "-" : ""
        return "\(sign)\(PaymentRequest.zec(abs(zatoshis))) ZEC"
    }
}
