import Combine
import Foundation
// The SDK predates Swift concurrency checking; every call into it is made on the main actor.
@preconcurrency import ZcashLightClientKit

/// The Zcash wallet of the unlocked profile, on mainnet.
///
/// Started after unlock and stopped on lock. Each profile has its own wallet (its own seed,
/// files and settings), so the duress PIN opens a separate wallet that works like a real one.
/// This is the only type that talks to the Zcash SDK; everything it hands back is plain data.
@MainActor
@Observable
final class WalletEngine {
    enum Phase: Equatable {
        case starting
        case syncing(Int) // percent
        case ready
        case stopped
        case failed(String)
    }

    /// What the wallet holds, as of its latest sync.
    struct Snapshot {
        /// Transactions from others, oldest first, with their block time (unix seconds) and
        /// the 512-byte memos they carry for us, each with the zatoshis its output holds.
        var incoming: [(txid: Data, time: UInt64, outputs: [(memo: Data, value: Int64)])] = []
        /// Transactions that are in a block.
        var mined: Set<Data> = []
        /// Our transactions that expired without being mined (`TransactionExpiry`).
        var expired: Set<Data> = []
        /// The wallet had scanned every block when this was read. Before that, newer blocks
        /// can be scanned before older ones, so a reply can show up before the message that
        /// started its chat.
        var complete = false
        /// A block time the light server gave was more than a day away from what its height
        /// says (`HeightClock`); the height's time was used.
        var timesMismatch = false
    }

    private(set) var phase: Phase = .starting
    /// Zatoshis that can be spent now.
    private(set) var spendable: Int64 = 0
    /// Zatoshis received or returned as change that aren't spendable yet.
    private(set) var pending: Int64 = 0
    private(set) var settings: WalletSettings
    /// True while the Zcash network, or this light server, looks paused: the server, asked a
    /// moment ago, had no block above the wallet's newest, and that one is at least 30 minutes
    /// old (`NetworkPause`). The wallet row, the chat list and each chat say so. It is shown
    /// and nothing more: nothing is held back or cleaned up because of it.
    private(set) var networkPaused = false
    /// Zcash's private pool looks frozen: blocks come, but the newest hour of them holds no
    /// private transaction (`PoolPause`). Shown in the same places, and nothing more.
    private(set) var poolPaused = false
    /// While a sync is failing because the light server can't be reached, or answers with an
    /// error: what that means and what to do (`ServerTrouble`), shown in small print under the
    /// wallet row, which then says only `ServerTrouble.status`. Nil otherwise.
    private(set) var serverTrouble: String?
    /// The Zcash network has moved to rules this version doesn't know: nothing can be sent or
    /// read until Zignal is updated (`RulesTrouble`).
    var needsUpdate: Bool { phase == .failed(RulesTrouble.appIsOld.status) }

    /// Prepared and able to build transactions (also while it keeps syncing).
    var canTransact: Bool {
        guard account != nil else { return false }
        switch phase {
        case .stopped, .failed: return false
        default: return true
        }
    }

    /// The wallet has scanned every block up to the chain tip it knows of (one block of
    /// slack, for one that has just arrived). Until then, one of our transactions may be
    /// mined in a block it hasn't read yet (`SendAgain`).
    var isCaughtUp: Bool {
        guard let sync = synchronizer else { return false }
        let state = sync.latestState
        return state.latestBlockHeight > 0 && state.fullyScannedHeight + 1 >= state.latestBlockHeight
    }

    /// Called whenever new or newly mined transactions may be readable.
    @ObservationIgnored var onChange: (@MainActor () async -> Void)?

    @ObservationIgnored private let seed: [UInt8]
    @ObservationIgnored private let alias: String
    @ObservationIgnored private let restoreFrom: RestorePoint?
    @ObservationIgnored private var synchronizer: SDKSynchronizer?
    @ObservationIgnored private var account: Account?
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []
    @ObservationIgnored private let networkType: NetworkType = .mainnet
    /// A check for a paused network is running (`checkNetworkPause`).
    @ObservationIgnored private var pauseChecking = false
    /// When the server was last asked for its newest block by that check.
    @ObservationIgnored private var lastPauseAsk: ContinuousClock.Instant?

    /// - Parameters:
    ///   - seed: the profile's 64-byte BIP-39 wallet seed.
    ///   - alias: names this profile's wallet files; derived from the profile key.
    ///   - restoreFrom: for a restored profile, the date and block height entered (see
    ///     `WalletStart`). Nil for a new wallet, which starts at the current chain height.
    init(seed: Data, alias: String, settings: WalletSettings, restoreFrom: RestorePoint?) {
        self.seed = [UInt8](seed)
        self.alias = alias
        self.settings = settings
        self.restoreFrom = restoreFrom
    }

    // MARK: - Lifecycle

    func start() async {
        guard synchronizer == nil else { return }
        phase = .starting
        do {
            let files = try WalletFiles(alias: alias)
            let initializer = Initializer(
                cacheDbURL: nil,
                fsBlockDbRoot: files.fsBlockDbRoot,
                generalStorageURL: files.generalStorage,
                dataDbURL: files.dataDb,
                torDirURL: files.torDir,
                endpoint: Self.endpoint(settings.servers.first ?? WalletSettings.defaultServers[0]),
                network: ZcashNetworkBuilder.network(for: networkType),
                spendParamsURL: files.spendParams,
                outputParamsURL: files.outputParams,
                saplingParamsSourceURL: .default,
                alias: .custom(alias),
                loggingPolicy: .noLogging,
                isTorEnabled: settings.torEnabled,
                isExchangeRateEnabled: false
            )
            let sync = SDKSynchronizer(initializer: initializer)
            synchronizer = sync
            let birthday = restoreFrom.map { point in
                WalletStart.birthday(for: point) { sync.estimateBirthdayHeight(for: $0) }
            }
            let result = try await sync.prepare(with: seed, walletBirthday: birthday, name: "Zignal", keySource: nil)
            guard synchronizer === sync else { return } // locked while preparing
            guard result == .success, let first = try await sync.listAccounts().first else {
                throw ZignalError.walletMismatch
            }
            guard synchronizer === sync else { return }
            account = first
            files.protectContents()
            observe(sync)
            try await sync.start(retry: true)
            // Locked while the SDK was starting: stop() already ran, possibly before the sync
            // began, so stop this wallet again now that it has started.
            if synchronizer !== sync { WalletShutdown.begin { await sync.stopAndWait() } }
        } catch {
            guard synchronizer != nil else { return }
            phase = .failed(AppModel.describe(error))
        }
    }

    /// Stops syncing and drops the wallet. Called on lock. The SDK finishes the step it's on in
    /// the background; `WalletShutdown.waitForAll()` waits for that.
    func stop() {
        subscriptions.removeAll()
        if let sync = synchronizer {
            WalletShutdown.begin { await sync.stopAndWait() }
        }
        synchronizer = nil
        account = nil
        phase = .stopped
        networkPaused = false
        poolPaused = false
        serverTrouble = nil
    }

    /// Applies new server or Tor settings to the running wallet.
    func apply(_ newSettings: WalletSettings) async {
        let old = settings
        settings = newSettings
        // Another server is asked afresh whether the network has stopped (`checkNetworkPause`).
        lastPauseAsk = nil
        if networkPaused { networkPaused = false }
        guard let sync = synchronizer else { return }
        do {
            // Counted like a wallet winding down, so a silent wipe waits for it: these calls can
            // still write the wallet's files after a lock.
            try await WalletShutdown.track {
                if newSettings.torEnabled != old.torEnabled {
                    try await sync.tor(enabled: newSettings.torEnabled)
                }
                guard synchronizer === sync else { return } // locked meanwhile
                if let server = newSettings.servers.first, server != old.servers.first {
                    try await sync.switchTo(endpoint: Self.endpoint(server))
                }
            }
        } catch {
            if synchronizer === sync { phase = .failed(AppModel.describe(error)) }
        }
        // Locked while the settings were applied: a server switch restarts the SDK, so stop
        // this wallet again.
        if synchronizer !== sync { WalletShutdown.begin { await sync.stopAndWait() } }
    }

    // MARK: - Reading

    /// Reads the wallet's transactions. Transactions in `processed` are skipped, and so is any
    /// transaction whose memos the wallet hasn't fetched yet (it comes back on a later call).
    func snapshot(skipping processed: Set<Data>) async throws -> Snapshot {
        guard let sync = synchronizer, let account else { return Snapshot() }
        // For a transaction not in a block yet: the chain's time, never the phone's.
        let scanned = try? await sync.latestScannedBlock()
        let chainNow = scanned.flatMap {
            ChainClock.time(scannedHeight: $0.height, scannedTime: $0.time,
                            tipHeight: sync.latestState.latestBlockHeight)
        }
        var snapshot = Snapshot()
        snapshot.complete = phase == .ready
        // The newest scanned block's own time, checked against its height.
        if let scanned,
           HeightClock.reading(claimed: UInt64(max(0, scanned.time)), height: scanned.height)?.mismatch == true {
            snapshot.timesMismatch = true
        }
        // The SDK lists newest first. Messages are read oldest first, as they were sent.
        let transactions = try await sync.allTransactions()
            .filter { $0.accountUUID == account.id }
            .sorted { ($0.minedHeight ?? .max, $0.index ?? 0) < ($1.minedHeight ?? .max, $1.index ?? 0) }
        // Expired only once the wallet has read every block the transaction could be in
        // (`TransactionExpiry`), not by the SDK's state, which goes by the chain tip.
        let fullyScanned = sync.latestState.fullyScannedHeight
        for tx in transactions {
            if tx.minedHeight != nil { snapshot.mined.insert(tx.rawID) }
            if TransactionExpiry.hasExpired(minedHeight: tx.minedHeight, expiryHeight: tx.expiryHeight,
                                            fullyScanned: fullyScanned) {
                snapshot.expired.insert(tx.rawID)
            }
            guard !tx.isSentTransaction, !processed.contains(tx.rawID) else { continue }
            // Mined at a height the height clock can't date (below its oldest anchor, so
            // older than Zignal itself, or no real height at all): it can't carry a message
            // and its time can't be checked, so its memos are never read. Nothing is
            // recorded about it; it is passed over again on every pass.
            if let mined = tx.minedHeight, HeightClock.time(at: mined) == nil { continue }
            let outputs = await sync.getTransactionOutputs(for: tx).map(Self.reduce)
            guard let received = IncomingMemos.withValues(from: outputs) else { continue }
            // The block's time, checked against its height (`HeightClock`): a time more than a
            // day off is replaced by the height's, so a server can't move the time a message
            // is read at (the core also clears its replay records by it). Not in a block yet:
            // the chain's time, checked the same way. Without a time the clock can check, it
            // comes back later.
            let claimed = tx.blockTime.map { UInt64(max(0, $0)) } ?? chainNow
            let height = tx.minedHeight ?? (tx.blockTime == nil ? scanned?.height : nil)
            guard claimed != nil || tx.minedHeight != nil,
                  let reading = HeightClock.reading(claimed: claimed, height: height) else { continue }
            if reading.mismatch { snapshot.timesMismatch = true }
            snapshot.incoming.append((tx.rawID, reading.time, received))
        }
        return snapshot
    }

    /// The protocol clock, in Unix seconds: the header time of the newest block this wallet has
    /// scanned, once that block is close to the chain tip the server reports (`ChainClock`),
    /// checked against its height (`HeightClock`): more than a day off, the height's time is
    /// used. Nil before that. Message tags, prekeys and retries use it, never the phone's date.
    func chainTime() async -> UInt64? {
        await chainReading()?.time
    }

    /// `chainTime`, and whether the server's block time matched its height (`ChainClock.Reading`).
    func chainReading() async -> ChainClock.Reading? {
        guard let sync = synchronizer, let block = try? await sync.latestScannedBlock() else { return nil }
        let serverTime = ChainClock.time(scannedHeight: block.height, scannedTime: block.time,
                                         tipHeight: sync.latestState.latestBlockHeight)
        #if DEBUG
        // Debug builds only, to preview the warning: with the launch argument
        // `-ZignalDebugServerTimesOff YES` (Xcode > Product > Scheme > Edit Scheme > Run >
        // Arguments), the server's time is taken as 30 days ahead. Not in Release builds.
        let time = UserDefaults.standard.bool(forKey: "ZignalDebugServerTimesOff")
            ? serverTime.map { $0 + 30 * 86_400 } : serverTime
        #else
        let time = serverTime
        #endif
        return ChainClock.reading(chain: time, height: block.height)
    }

    /// Works out `networkPaused`. Costs one read of the wallet's own database unless the newest
    /// scanned block is 30 minutes old by the phone's date; only then is the server asked for
    /// its newest block, at most once a minute, and over Tor when Tor is on. Called after each
    /// sync, and once a minute by the wallet row while it is on screen.
    func checkNetworkPause() async {
        guard let sync = synchronizer, !pauseChecking else { return }
        pauseChecking = true
        defer { pauseChecking = false }
        switch phase {
        case .ready:
            break
        case .syncing:
            // In the middle of a sync: what is shown stays until it ends.
            return
        case .starting, .stopped, .failed:
            if networkPaused { networkPaused = false }
            if poolPaused { poolPaused = false }
            return
        }
        await checkPoolPause(sync)
        guard synchronizer === sync else { return }
        let now = UInt64(max(0, Date().timeIntervalSince1970))
        let scanned = try? await sync.latestScannedBlock()
        guard synchronizer === sync else { return }
        #if DEBUG
        // Debug builds only, to preview the message: with the launch argument
        // `-ZignalDebugNetworkPaused YES` (Xcode > Product > Scheme > Edit Scheme > Run >
        // Arguments), the newest block is taken as old and the server as having nothing newer,
        // once the server has answered. Not in Release builds.
        let preview = UserDefaults.standard.bool(forKey: "ZignalDebugNetworkPaused")
        #else
        let preview = false
        #endif
        guard let block = scanned,
              preview || NetworkPause.blockIsOld(blockTime: block.time, now: now) else {
            if networkPaused { networkPaused = false }
            return
        }
        // The server is asked at most once a minute. In between, what is shown stays.
        if let last = lastPauseAsk, last.duration(to: ContinuousClock.now) < .seconds(60) { return }
        lastPauseAsk = ContinuousClock.now
        // A server that doesn't answer counts as 0, which says nothing (`NetworkPause.paused`);
        // the wallet's own error says what is wrong then.
        let tip = (try? await sync.latestHeight()) ?? 0
        guard synchronizer === sync else { return }
        let paused = (preview && tip > 0)
            || NetworkPause.paused(scannedHeight: block.height, scannedTime: block.time,
                                   serverTip: tip, now: now)
        if networkPaused != paused { networkPaused = paused }
    }

    /// Works out `poolPaused` from the blocks this wallet has scanned. One read of its own
    /// database; nothing is asked of the server.
    private func checkPoolPause(_ sync: SDKSynchronizer) async {
        // A wallet that is catching up may have a gap below its newest block: what is shown stays.
        guard isCaughtUp else { return }
        let recent = try? await sync.recentIronwoodActions(blocks: PoolPause.blocks)
        guard synchronizer === sync else { return }
        #if DEBUG
        // Debug builds only, to preview the message: with the launch argument
        // `-ZignalDebugPoolPaused YES`, the pool is taken as frozen. Not in Release builds.
        let preview = UserDefaults.standard.bool(forKey: "ZignalDebugPoolPaused")
        #else
        let preview = false
        #endif
        var paused = preview
        if let recent, PoolPause.looksFrozen(blocks: recent.blocks, actions: recent.actions) { paused = true }
        if poolPaused != paused { poolPaused = paused }
    }

    /// Our own transactions that are mined or still waiting to be mined (expired ones are left
    /// out), with the 512-byte memos they carried to other wallets. Transactions in `known` are
    /// skipped. Finds a message whose send was cut short by a lock but whose transaction the
    /// wallet made anyway (see `InterruptedSends`).
    func sentMemos(except known: Set<Data>) async throws -> [SentTransaction] {
        guard let sync = synchronizer, let account else { return [] }
        var found: [SentTransaction] = []
        let fullyScanned = sync.latestState.fullyScannedHeight
        for tx in try await sync.allTransactions()
        where tx.accountUUID == account.id && tx.isSentTransaction && !known.contains(tx.rawID)
            && !TransactionExpiry.hasExpired(minedHeight: tx.minedHeight, expiryHeight: tx.expiryHeight,
                                             fullyScanned: fullyScanned) {
            let outputs = await sync.getTransactionOutputs(for: tx).map(Self.reduce)
            if let memos = SentMemos.extract(from: outputs), !memos.isEmpty {
                found.append(SentTransaction(txid: tx.rawID, memos: memos, mined: tx.minedHeight != nil))
            }
        }
        return found
    }

    /// A new shielded-only (Orchard) address. Each contact and each invite gets its own, so
    /// contacts can't link you across chats.
    func newAddress() async throws -> String {
        guard let sync = synchronizer, let account else { throw ZignalError.walletNotReady }
        return try await sync.getCustomUnifiedAddress(accountUUID: account.id, receivers: [.orchard]).stringEncoded
    }

    // MARK: - Sending

    /// Sends the memos as one shielded transaction to `address`: one zero-value output per
    /// memo. Returns the transaction id.
    ///
    /// `postage`: zatoshis for each memo's output, for a chat's first message with postage; nil
    /// for every other message. The cap and the first-message rule are checked here, whatever
    /// the caller checked: this is the only way a message can carry ZEC (`Postage.isAllowed`).
    func send(memos: [Data], to address: String, postage: [Int64]? = nil) async throws -> Data {
        guard ContactAddress.isValid(address) else { throw ZignalError.invalidAddress }
        guard (1...15).contains(memos.count), memos.allSatisfy({ $0.count == 512 }) else {
            throw ZignalError.messageTooLong
        }
        guard let postage else { return try await submit(PaymentRequest.memos(memos, to: address)) }
        guard Postage.isAllowed(postage, for: memos) else { throw ZignalError.postageRefused }
        return try await submit(PaymentRequest.memos(memos, amounts: postage, to: address))
    }

    /// Sends one of our own transactions again, unchanged: same transaction, no new fee. For a
    /// message whose first try was refused, lost on the network or cut short by a lock. The
    /// wallet keeps that transaction until it expires and the SDK resends it every few minutes
    /// on its own, so building a new one could pay twice (see `ProfileSession.retry`).
    /// Goes through the SDK's broadcaster, which uses Tor when Tor is on.
    func resend(txid: Data) async throws {
        guard let sync = synchronizer else { throw ZignalError.walletNotReady }
        guard let tx = try await sync.allTransactions().first(where: { $0.rawID == txid }),
              let raw = tx.raw else {
            throw ZignalError.sendRejected("The transaction is no longer in the wallet.")
        }
        guard tx.minedHeight == nil else { return }
        let created = CreatedTransaction(txId: tx.rawID, raw: raw, expiryHeight: tx.expiryHeight)
        let server = settings.servers.first ?? WalletSettings.defaultServers[0]
        switch await sync.broadcaster.submit(transaction: created, to: [Self.endpoint(server)]) {
        case .accepted, .timedOut, .cancelled:
            // Accepted, or possibly on its way: the SDK keeps resending it until it's mined.
            return
        case .rejected(_, let message):
            // Refused because the server has it already (from the first try or the SDK's own
            // resend)? Servers word that differently, so it is asked for the transaction by ID.
            let known = try? await sync.serverHasTransaction(txid)
            if ServerText.hasItAlready(message, serverHasIt: known) { return }
            throw ZignalError.serverRefused(message)
        case .unreachable, .notAttempted:
            throw ZignalError.sendRejected("The server couldn't be reached. It will be tried again.")
        }
    }

    /// Splits the spendable balance into `count` notes by paying ourselves, so several
    /// messages can go out back to back. Each send locks its note until the change has 3
    /// confirmations; with one note, that's one message every few minutes.
    /// Returns the transaction id and the value of each new note.
    func prepareForChatting(notes count: Int = ChatReadiness.target) async throws -> (txid: Data, noteValue: Int64) {
        let minimum = PrepareSplit.minimum(count: count)
        guard count >= 2, spendable >= minimum else {
            throw ZignalError.notEnoughToPrepare(minimum: minimum)
        }
        let address = try await newAddress()
        // First guess: one note pays for it all. When the wallet has to combine several notes,
        // the fee grows with them; the proposal says what it really is, so ask once more with it.
        var fee = PrepareSplit.fee(spends: 1, outputs: count)
        var each = PrepareSplit.noteValue(spendable: spendable, count: count, fee: fee)
        var proposal = try await propose(PaymentRequest.payments(Array(repeating: each, count: count - 1), to: address))
        let required = proposal.totalFeeRequired().amount
        if required > fee {
            fee = required
            each = PrepareSplit.noteValue(spendable: spendable, count: count, fee: fee)
            guard each >= PrepareSplit.minimumNote else {
                throw ZignalError.notEnoughToPrepare(minimum: PrepareSplit.minimumNote * Int64(count) + fee)
            }
            proposal = try await propose(PaymentRequest.payments(Array(repeating: each, count: count - 1), to: address))
        }
        return (try await submit(proposal), each)
    }

    private func propose(_ uri: String) async throws -> Proposal {
        guard let sync = synchronizer, let account else { throw ZignalError.walletNotReady }
        do {
            return try await sync.proposefulfillingPaymentURI(uri, accountUUID: account.id)
        } catch ZcashError.rustProposeTransferFromURI(let reason)
                    where reason.localizedCaseInsensitiveContains("insufficient") {
            throw ZignalError.notEnoughFunds
        }
    }

    private func submit(_ uri: String) async throws -> Data {
        try await submit(try await propose(uri))
    }

    private func submit(_ proposal: Proposal) async throws -> Data {
        guard let sync = synchronizer, let account else { throw ZignalError.walletNotReady }
        let key = try DerivationTool(networkType: networkType)
            .deriveUnifiedSpendingKey(seed: seed, accountIndex: account.hdAccountIndex ?? Zip32AccountIndex(0))
        var sent: Data?
        for try await result in try await sync.createProposedTransactions(proposal: proposal, spendingKey: key) {
            switch result {
            case .success(let txid):
                sent = txid
            case .grpcFailure(_, let error):
                throw error
            case .submitFailure(_, _, let description):
                throw ZignalError.serverRefused(description)
            case .notAttempted:
                throw ZignalError.sendRejected("The transaction was not sent.")
            }
        }
        guard let sent else { throw ZignalError.sendRejected("No transaction was created.") }
        return sent
    }

    // MARK: - Updates from the SDK

    private func observe(_ sync: SDKSynchronizer) {
        sync.stateStream
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in MainActor.assumeIsolated { self?.apply(state) } }
            .store(in: &subscriptions)
        sync.eventStream
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in MainActor.assumeIsolated { self?.handle(event) } }
            .store(in: &subscriptions)
    }

    private func apply(_ state: SynchronizerState) {
        let wasReady = phase == .ready
        var trouble: String?
        switch state.syncStatus {
        case .unprepared:
            phase = .starting
        case let .syncing(progress, _):
            phase = .syncing(Int((progress * 100).rounded()))
        case .upToDate:
            phase = .ready
        case .stopped:
            phase = .stopped
        case let .error(error):
            // A server that can't be reached, or that answers with an error, is said in plain
            // words (`ServerTrouble`): a few in the wallet row, the rest in small print under
            // it. The SDK tries again by itself, with no limit.
            if ServerTrouble.isServer(error) {
                phase = .failed(ServerTrouble.status(for: error))
                trouble = ServerTrouble.detail(for: error)
            } else if let rules = RulesTrouble.of(error) {
                // The server follows other network rules than this app (`RulesTrouble`).
                phase = .failed(rules.status)
                trouble = rules.smallPrint
            } else {
                phase = .failed(AppModel.describe(error))
            }
        }
        #if DEBUG
        // Debug builds only, to preview the message: with the launch argument
        // `-ZignalDebugUpdateNeeded YES`, a finished sync counts as one that met new network
        // rules. Not in Release builds.
        if phase == .ready, UserDefaults.standard.bool(forKey: "ZignalDebugUpdateNeeded") {
            phase = .failed(RulesTrouble.appIsOld.status)
        }
        #endif
        if serverTrouble != trouble { serverTrouble = trouble }
        if let id = account?.id, let balance = state.accountsBalances[id] {
            let pools = [balance.saplingBalance, balance.orchardBalance, balance.ironwoodBalance]
            spendable = pools.reduce(0) { $0 + $1.spendableValue.amount }
            pending = pools.reduce(0) {
                $0 + $1.changePendingConfirmation.amount + $1.valuePendingSpendability.amount
            }
        }
        if phase == .ready && !wasReady { changed() }
        // Has the network stopped? (`NetworkPause`) Asked after each sync; a wallet that isn't
        // running doesn't say so.
        switch phase {
        case .ready:
            Task { [weak self] in await self?.checkNetworkPause() }
        case .syncing(let percent):
            // Blocks are coming in again. (The end of every sync reports 100 for a moment.)
            if percent < 100, networkPaused { networkPaused = false }
        case .starting, .stopped, .failed:
            if networkPaused { networkPaused = false }
            if poolPaused { poolPaused = false }
        }
    }

    private func handle(_ event: SynchronizerEvent) {
        switch event {
        case .foundTransactions, .minedTransaction:
            changed()
        default:
            break
        }
    }

    private func changed() {
        guard let onChange else { return }
        Task { await onChange() }
    }

    // MARK: - Helpers

    private static func endpoint(_ server: WalletSettings.Server) -> LightWalletEndpoint {
        LightWalletEndpoint(address: server.host, port: server.port, secure: true)
    }

    private static func reduce(_ output: ZcashTransaction.Output) -> WalletOutput {
        let memo: WalletOutput.Memo
        switch output.memo {
        case .arbitrary(let bytes)?: memo = .binary(bytes)
        case nil: memo = .notFetched
        default: memo = .other
        }
        return WalletOutput(fromUs: output.fromAccount != nil, isChange: output.isChange,
                            isShielded: output.pool != .transaparent, memo: memo,
                            value: output.value.amount)
    }
}

/// Where one profile's wallet keeps its files. Both profiles share one folder, and the SDK
/// prefixes every file with the profile's alias ("c_<alias>_data.db" and so on). The alias is
/// derived from that profile's key and says nothing about which profile is which.
struct WalletFiles {
    let root: URL
    let alias: String

    static var standardRoot: URL {
        URL.applicationSupportDirectory.appending(path: "zkw-wallet", directoryHint: .isDirectory)
    }

    /// Creates the folder with complete data protection, excluded from device backups.
    init(alias: String, root: URL = WalletFiles.standardRoot) throws {
        self.alias = alias
        self.root = root
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var url = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        try linkSaplingParams()
    }

    var fsBlockDbRoot: URL { root.appending(path: ZcashSDK.defaultFsCacheName, directoryHint: .isDirectory) }
    var generalStorage: URL { root.appending(path: "general", directoryHint: .isDirectory) }
    var dataDb: URL { root.appending(path: ZcashSDK.defaultDataDbName, directoryHint: .notDirectory) }
    var torDir: URL { root.appending(path: ZcashSDK.defaultTorDirName, directoryHint: .isDirectory) }
    var spendParams: URL { root.appending(path: ZcashSDK.spendParamFilename, directoryHint: .notDirectory) }
    var outputParams: URL { root.appending(path: ZcashSDK.outputParamFilename, directoryHint: .notDirectory) }

    /// The SDK refuses to build any transaction without the Sapling parameters, and reads them
    /// from "c_<alias>_sapling-*.params". When the app ships them (scripts/fetch-sapling-params.sh
    /// puts them in Zignal/SaplingParams), those names link to the copies inside the app, so
    /// both profiles share one copy and nothing is downloaded. Relinked on every start because
    /// the app's path changes with each install or update. Without them in the app, the SDK
    /// downloads them on the first send (not over Tor).
    private func linkSaplingParams() throws {
        for name in [ZcashSDK.spendParamFilename, ZcashSDK.outputParamFilename] {
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            guard let bundled = Bundle.main.url(forResource: base, withExtension: ext)
                    ?? Bundle.main.url(forResource: base, withExtension: ext, subdirectory: "SaplingParams")
            else { continue }
            let link = root.appending(path: "c_\(alias)_\(name)", directoryHint: .notDirectory)
            try? FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: bundled)
        }
    }

    /// The Zcash SDK also keeps a setting per wallet in the app's preferences, named after the
    /// wallet's file prefix (for example "ud_fixWitnessesLastVersionCall_c_<alias>"). Removes
    /// every such setting except the kept wallet's. Called after a silent wipe, with
    /// `removeWallets(except:)`.
    static func removeSDKDefaults(except keepAlias: String, defaults: UserDefaults = .standard) {
        let keep = "c_\(keepAlias)"
        for key in defaults.dictionaryRepresentation().keys
        where key.range(of: #"(^|_)c_[0-9a-f]{16}($|_)"#, options: .regularExpression) != nil
            && !key.contains(keep) {
            defaults.removeObject(forKey: key)
        }
    }

    /// Removes every per-wallet setting the SDK kept in the app's preferences. Called at launch:
    /// older versions wrote one there for each wallet, and the preferences file goes into
    /// device backups. The SDK now keeps that setting in each wallet's own folder.
    static func removeAllSDKDefaults(defaults: UserDefaults = .standard) {
        for key in defaults.dictionaryRepresentation().keys
        where key.range(of: #"(^|_)c_[0-9a-f]{16}($|_)"#, options: .regularExpression) != nil {
            defaults.removeObject(forKey: key)
        }
    }

    /// True when the wallet folder holds nothing but the files of the profile with `keepAlias`.
    /// Checked before a silent wipe counts as finished.
    static func holdsOnly(_ keepAlias: String, root: URL = WalletFiles.standardRoot) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else {
            return !FileManager.default.fileExists(atPath: root.path)
        }
        // Hidden names (".something") are system bookkeeping, never wallet files.
        return names.allSatisfy { $0.hasPrefix("c_\(keepAlias)_") || $0.hasPrefix(".") }
    }

    /// Deletes every wallet file except those of the profile with `keepAlias`. Called after a
    /// silent wipe: the wiped profile's wallet database (addresses, transactions, memos) would
    /// otherwise stay on the phone. Its alias can't be known any more, but everything that isn't
    /// the open profile's is the wiped profile's. Deleting a file on iOS also destroys its
    /// per-file encryption key.
    static func removeWallets(except keepAlias: String, root: URL = WalletFiles.standardRoot) {
        let keep = "c_\(keepAlias)_"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        for name in names where !name.hasPrefix(keep) {
            try? FileManager.default.removeItem(at: root.appending(path: name))
        }
    }

    /// Complete data protection on everything the SDK has created so far. New files inherit
    /// it from the folder; this covers files made before that setting existed. Links to the
    /// parameters inside the app are skipped: the app's own files are read-only.
    func protectContents() {
        guard let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey]) else {
            return
        }
        for case let url as URL in items {
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { continue }
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete],
                                                   ofItemAtPath: url.path)
        }
    }
}

/// Wallets that were stopped on lock and may still be finishing the step they were on.
///
/// The Zcash SDK stops at the end of its current step (a block batch, a transaction fetch).
/// Until then it can still write the wallet's files. A silent wipe waits here before deleting
/// anything, so a wallet that is still winding down can't write the wiped profile's files again.
@MainActor
enum WalletShutdown {
    private static var pending: Set<UUID> = []

    /// Runs `stop` and keeps track of it until it returns.
    static func begin(_ stop: @escaping @MainActor () async -> Void) {
        let id = UUID()
        pending.insert(id)
        Task {
            await stop()
            pending.remove(id)
        }
    }

    /// Runs `work` and keeps track of it until it returns or throws, like a wallet winding down.
    static func track(_ work: @MainActor () async throws -> Void) async rethrows {
        let id = UUID()
        pending.insert(id)
        defer { pending.remove(id) }
        try await work()
    }

    /// True while a stopped wallet is still winding down.
    static var isBusy: Bool { !pending.isEmpty }

    /// Waits until every stopped wallet has finished, or `timeout` passes. Returns false on
    /// timeout.
    @discardableResult
    static func waitForAll(timeout: Duration = .seconds(15)) async -> Bool {
        // Polled rather than awaiting the tasks: awaiting a task's value can't be cut short.
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !pending.isEmpty {
            if clock.now >= deadline || Task.isCancelled { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }
}

/// Whether an error from the SDK means that a request made over Tor didn't get through: Tor
/// couldn't start or build a connection, or the server couldn't be reached through it. With
/// Tor on, the SDK raises these and never makes the request directly instead, so the app says
/// so in plain words (`ZignalError.torCantConnect`) and the user tries again later.
enum TorTrouble {
    static func isTor(_ error: Error) -> Bool {
        // A send arrives wrapped, with the Tor error inside: a server that refuses the Tor exit,
        // for one.
        if case .genericError(let inner)? = error as? LightWalletServiceError { return isTor(inner) }
        guard let error = error as? ZcashError else { return false }
        switch error {
        case .rustTorClientInit, .rustTorClientGet, .rustTorIsolatedClient,
             .rustTorConnectToLightwalletd, .rustTorLwdFetchTransaction, .rustTorLwdSubmit,
             .rustTorLwdGetInfo, .rustTorLwdLatestBlockHeight, .rustTorLwdGetTreeState,
             .rustTorHttpRequest, .torClientUnavailable:
            return true
        case .unknown(let inner), .serviceUnknownError(let inner):
            return isTor(inner)
        case .serviceSubmitFailed(let inner):
            return isTor(inner)
        default:
            return false
        }
    }

    #if DEBUG
    /// For the tests, which can't name the SDK's own error types. Not in Release builds.
    static var sample: Error { ZcashError.rustTorLwdSubmit("") }
    /// The same as a send brings it, in its two forms, and a refused send that isn't about Tor.
    static var wrappedSamples: [Error] {
        [LightWalletServiceError.genericError(error: sample),
         ZcashError.serviceSubmitFailed(.genericError(error: sample))]
    }
    static var directSample: Error { ZcashError.serviceSubmitFailed(.timeOut) }
    #endif
}

/// Whether an error from the SDK means that the light server couldn't be reached, or answered
/// with an error (the SDK's service errors, whose codes start with ZSRVC). Not one over Tor,
/// which has its own words (`TorTrouble`). While the wallet syncs, the SDK tries again by itself
/// without limit, so the wallet row says what is going on in a few words (`status`) and small
/// print under it says what that means and what to do (`note`), in place of "Something went
/// wrong". A server whose own node has stopped answers this way, and so does a phone that is
/// offline.
enum ServerTrouble {
    static func isServer(_ error: Error) -> Bool {
        guard let error = error as? ZcashError, !TorTrouble.isTor(error) else { return false }
        return error.code.rawValue.hasPrefix("ZSRVC")
    }

    /// The wallet row's words while a sync fails this way. Short, so the row stays a line or two
    /// beside the balance.
    static let status = "Can't reach the server"

    /// What that means and what to do, in small print under the wallet row.
    static let note = "Your chats and your ZEC are safe, and Zignal keeps trying. If your connection is fine and this lasts, choose another server under Network."

    /// The same for a server that answers but doesn't have the newest block yet. The SDK waits a
    /// little for it first (`ZcashError.serverIsBehind`), so this shows only when it takes longer.
    static let behindStatus = "The server is behind"
    static let behindNote = "This server doesn't have the newest block yet. Your chats and your ZEC are safe, and Zignal keeps trying. If this lasts, choose another server under Network."

    static func isBehind(_ error: Error) -> Bool {
        (error as? ZcashError)?.serverIsBehind ?? false
    }

    static func status(for error: Error) -> String {
        isBehind(error) ? behindStatus : status
    }

    /// Whether the wallet row shows one of the two, so the small print belongs under it.
    static func isStatus(_ phase: WalletEngine.Phase) -> Bool {
        phase == .failed(status) || phase == .failed(behindStatus)
    }

    /// `note` or `behindNote`; a debug build adds the error itself after it. Not in Release builds.
    static func detail(for error: Error) -> String {
        let note = isBehind(error) ? behindNote : Self.note
        #if DEBUG
        return "\(note) (\(error))"
        #else
        return note
        #endif
    }

    #if DEBUG
    /// For the tests, which can't name the SDK's own error types. Not in Release builds.
    static var sample: Error { ZcashError.serviceLatestBlockFailed(.timeOut) }
    static var behindSample: Error { ZcashError.sampleServerIsBehind }
    /// The last block the SDK asks a server for (`BlockStreamEnd`), for the tests.
    static func lastBlockAsked(from: Int, wanted: Int, newest: Int) -> Int {
        BlockStreamEnd.height(from: from, downloadTo: wanted, span: 300, lastBlock: newest)
    }
    #endif
}

/// Each Zcash upgrade gives the network's rules a new number (the consensus branch ID). The SDK
/// asks the light server for it before every sync and stops when it isn't the one this version
/// expects at that height. That has two causes, told apart by whether this version knows the
/// server's number: the network has moved on and Zignal needs an update, or the server's own
/// node missed the last upgrade. It is the server's word, so the update text names another
/// server too. Nothing is deleted or changed because of it.
enum RulesTrouble {
    case appIsOld, serverIsOld

    /// Every number up to NU8, from the wallet library's `consensus.rs`. NU9's is added with the
    /// library update that supports it.
    static let known: Set<UInt32> = [
        0, 0x5ba8_1b19, 0x76b8_09bb, 0x2bb4_0e60, 0xf5b9_230b, 0xe9ff_75a6, 0xc2d6_d0b4,
        0xc8e7_1055, 0x4dec_4df0, 0x5437_f330, 0x37a5_165b, 0x7719_0ad9, 0x42e1_3092,
    ]

    /// Nil for any other error.
    static func of(_ error: Error) -> RulesTrouble? {
        guard let error = error as? ZcashError,
              case .compactBlockProcessorWrongConsensusBranchId(_, let found) = error else { return nil }
        return known.contains(UInt32(bitPattern: found)) ? .serverIsOld : .appIsOld
    }

    /// The wallet row's words.
    var status: String {
        switch self {
        case .appIsOld: "Update Zignal"
        case .serverIsOld: "The server is out of date"
        }
    }

    /// Small print under the wallet row. None for an app that needs an update: the chat list
    /// says that at the top (`title`, `note`).
    var smallPrint: String? {
        switch self {
        case .appIsOld: nil
        case .serverIsOld: "This server missed Zcash's last upgrade. Your chats and your ZEC are safe. Choose another server under Network."
        }
    }

    /// The chat list's heading when Zignal needs an update, and the words under it.
    static let title = "Update Zignal to keep chatting"
    static let note = "The Zcash network has new rules that this version doesn't know, so it can't send or read messages. Your chats are safe on this phone and your ZEC stays where it is. Get the newest Zignal from where you installed it. If you have it already, choose another server under Network."
    /// Under a chat's message field.
    static let chatHint = "Zignal needs an update before it can send. See the chat list."

    static func isStatus(_ phase: WalletEngine.Phase) -> Bool {
        phase == .failed(appIsOld.status) || phase == .failed(serverIsOld.status)
    }

    #if DEBUG
    /// For the tests, which can't name the SDK's own error types. Not in Release builds.
    static func sample(found: UInt32) -> Error {
        ZcashError.compactBlockProcessorWrongConsensusBranchId(0x42e1_3092, Int32(bitPattern: found))
    }
    #endif
}

/// The full check of a contact's address, made when a chat starts from an invite and before
/// every send (a contact who opens the chat sends their address with their first message).
/// `PaymentRequest.isShieldedAddress` looks only at the characters; this also has the SDK decode
/// the address: a mainnet Unified Address with the right checksum and an Orchard receiver, as
/// every Zignal invite's address has. A damaged address is refused at once, instead of failing
/// at the first send after the contact was saved.
enum ContactAddress {
    static func isValid(_ address: String) -> Bool {
        guard PaymentRequest.isShieldedAddress(address),
              let unified = try? UnifiedAddress(encoding: address, network: .mainnet),
              let receivers = try? unified.availableReceiverTypecodes()
        else { return false }
        return receivers.contains(.orchard)
    }
}
