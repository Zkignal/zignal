# Changes made by Zignal to zcash-swift-wallet-sdk 3.0.0

This folder is ZcashLightClientKit as released at tag `3.0.0` of
https://github.com/zcash/zcash-swift-wallet-sdk (MIT License, see `LICENSE`), exported with
`git archive 3.0.0 Package.swift LICENSE README.md Sources`, plus the SDK's Rust layer
(`Cargo.toml`, `rust/`) and three files from `BuildSupport/` of the same tag. Zignal builds
`libzcashlc` from that Rust source instead of linking the prebuilt upstream binary.

Only the changes below differ from upstream. Everything else is byte-for-byte the release.

## NU7: `libzcashlc` built from source on the NU7 crates

**Problem.** The NU7 network upgrade activates at mainnet block 3,543,405 (testnet 4,465,026).
The prebuilt `libzcashlc` of SDK 3.0.0 is built on a librustzcash revision of August 7, 2026,
which has no NU7 mainnet height. After activation it computes the wrong consensus branch ID: the
SDK's server check (`ValidateServerAction`) then stops syncing, and transactions would carry the
wrong branch ID. ECC's SDK has reached end of life and gets no NU7 release; librustzcash's NU7
releases came out on October 21-22, 2026.

**Changes.**
- `Cargo.toml`, `Cargo.lock`, `rust/`: the Rust layer of tag 3.0.0 (version `3.0.0-zignal.1`),
  moved to librustzcash's NU7 releases from crates.io: zcash_protocol 0.11, zcash_address 0.14,
  zcash_primitives and zcash_proofs 0.31, zcash_keys 0.17, zcash_client_backend 0.25,
  zcash_client_sqlite 0.23, pczt 0.10, orchard 0.16, sapling-crypto 0.9, rand 0.10. No git
  dependencies at that point; since the Tor update (below) the 14 librustzcash crates come
  from one librustzcash commit.
  - Source updates for the new crate APIs: the system random number generator is now passed as
    `UnwrapErr<SysRng>` (rand 0.10), transaction building takes a clock, unified addresses
    carry a revision, the encoded unified spending key comes back wrapped as a secret, and the
    Sapling key prefixes come from `zcash_keys::constants`. What the library does is unchanged
    apart from NU7 itself.
  - TLS and HTTP/2: `rustls-webpki` 0.103.16, `webpki-roots` 1.0.11, `rustls` 0.23.46 or later
    (RUSTSEC-2026-0285, -0346, -0348, -0349) and `h2` 0.4.16 or later (RUSTSEC-2026-0258).
  - Patch releases with security fixes: `tokio` 1.53.3 (RUSTSEC-2026-0386), and, used by arti,
    the Tor client, `zstd` 0.13.4, `zstd-safe` 7.4.0, `zstd-sys` 2.1.2 (RUSTSEC-2026-0391,
    -0398, -0403, -0410) and `event-listener` 5.4.2 (RUSTSEC-2026-0221).
  - RustSec advisories left in `Cargo.lock` (December 24, 2026; the README's Security notes
    also list the crates marked unmaintained): through arti, the Tor client (on for new
    profiles), with no compatible fix: `rsa` (RUSTSEC-2023-0071; the Marvin attack targets
    private-key decryption, and a Tor client only verifies signatures) and `crypto-bigint`
    (RUSTSEC-2026-0387; SSH key parsing for onion services, which Zignal doesn't use). They
    clear when arti moves to newer versions.
- EIP-681 parsing and the Orchard-to-Ironwood pool migration are left out; Zignal doesn't use
    them. `rust/src/eip681.rs` and `rust/src/migration.rs` are stubs that
    `Scripts/gen_stubs.py` generates from the upstream files of the same name: same C
    declarations, and each call reports "not supported in this build". About 13,000 lines of
    upstream code are left out.
- The C header that `rust/build.rs` generates (`zcashlc.h`) declares exactly what the 3.0.0
  release's header declares, so the Swift code is unchanged.
- `Package.swift`: links `libzcashlc` from `LocalPackages/` only. There is no fallback to the
  upstream binary, because that one stops working at NU7.
- `Scripts/build-ios-ffi.sh` builds the iPhone and Simulator slices and installs them in
  `LocalPackages/` (git-ignored). It builds for iOS 17.0 and later, the app's minimum, and stops
  if any part of the library needs a newer iOS. It removes the build machine's file paths from
  the library (upstream's release binary contains its builder's home folder path) and stops if
  any remain.
  `BuildSupport/` holds upstream's `module.modulemap`, `platform-Info.plist` and
  `LocalPackages-Package.swift`, unchanged.

**Build** (macOS with Xcode, Rust 1.97 or newer), from this folder:

    rustup target add aarch64-apple-ios aarch64-apple-ios-sim
    ./Scripts/build-ios-ffi.sh

## Change: the Tor client moves to arti 0.44 (after the Zecathon submission)

**Problem.** With arti 0.43, Tor could fail to build a circuit when the Tor network's
consensus lacked its `bandwidth-weights` line (note 3 of
[`docs/NOTES-FOR-ZCASH-DEVELOPERS.md`](../../docs/NOTES-FOR-ZCASH-DEVELOPERS.md)); Zignal then
couldn't send or fetch with Tor on. `zcash_client_backend` 0.25.0 from crates.io needs arti
0.43.

**Change** (`Cargo.toml` and `Cargo.lock` only; no source file):
- `[patch.crates-io]` takes the 14 librustzcash crates in the lock from librustzcash commit
  `9a3ffd33a8cd05be03d3fddceeeb571cb3208b61` instead of crates.io: equihash, f4jumble, pczt,
  zcash_address, zcash_client_backend, zcash_client_sqlite, zcash_encoding, zcash_keys,
  zcash_pool_migration, zcash_primitives, zcash_proofs, zcash_protocol, zcash_transparent and
  zip321. That commit is the `zcash_client_backend` 0.25.0 release plus one commit, which
  raises arti-client and tor-rtcompat from 0.43 to 0.44, fs-mistrust from 0.14 to 0.15 and
  the minimum Rust from 1.89 to 1.91. It changes no source file.
- This crate's own `tor-rtcompat` and `fs-mistrust` move to 0.44 and 0.15.
- Checked on the build machine, file by file: each pinned crate against the released crate
  of the same version. They are the same except `zcash_client_backend`'s `CHANGELOG.md` (the
  Arti note), `zcash_encoding`'s `CHANGELOG.md` (three lines) and one test-only line in
  `f4jumble`'s `src/lib.rs`. `equihash` is pinned at 0.3.0 where crates.io has 0.3.1, which
  stops `is_valid_solution` from panicking on odd parameters; `zcash_primitives` only
  re-exports the crate and nothing in this library calls it.
- 51 other packages changed in `Cargo.lock`, almost all of them arti's own crates. Every new
  version is the one in librustzcash's lock file at that commit, except `pin-project-lite`
  0.2.19: every 0.2.x version from 0.2.7 to 0.2.18 has been yanked. `ipnet`, new with this
  update, is held at 2.12.2, the version upstream built with, not the 2.12.3 released a few
  days before. Nothing else was moved; the compatible updates of `url`, `rustix` and
  `serde_json` came with the 0.26 update below.
- arti 0.44 is Arti 2.5.0 of June 30, 2026. Three Arti releases since then fixed security
  issues; the README's Security notes ("Tor library version") say which. (The update to
  Arti 0.49 below has them.)

## NU8: the librustzcash crates come from Zignal's public copy

**Problem.** The NU8 network upgrade activates at mainnet block 3,685,000 (testnet 4,726,000),
expected on December 17, 2026. librustzcash commit `9a3ffd33` knows no NU8: from that block on
it computes the NU7 consensus branch ID, the SDK's server check (`ValidateServerAction`) stops
syncing, and transactions would carry the wrong branch ID. Upstream added NU8 to its `main`
branch only, which has moved on from `zcash_client_backend` 0.25; its maintenance branches for
the versions used here have no NU8.

**Change.**
- `Cargo.toml` and `Cargo.lock`: the same 14 crates now come from commit
  `3ac18fdb130cc86ee57b670d55ee57d7dcb0f46f` of https://github.com/Zkignal/librustzcash (branch
  `zignal/nu8-on-zcb-0.25.0`). That is commit `9a3ffd33` plus four commits: three backports
  from upstream `main` and a notice file.
  - `bf512ee5b`: the NU8 upgrade and its consensus branch ID, 0x42E13092. NU8 is treated like
    NU7 wherever this revision branches on the upgrade. Lines of upstream's change that sit in
    code this revision doesn't have were not taken, and one line was added by hand (the default
    expiry for the NU8 branch in the transaction builder).
  - `ec8192916`: the Testnet height. `e9a721412`: the Mainnet height.
  - No crate version changes, and no other package in `Cargo.lock` changes.
- `rust/src/lib.rs`: the custom-network parameters name NU8 (never active on one), as they do
  NU7.
- Not in it: version 7 transactions (the library builds version 6 and reads versions 5 and 6,
  which ZIP 280 keeps valid after NU8) and the NU8 rule that refuses new Sapling deposits.
  Zignal sends and receives on Orchard addresses only.
- Checked: librustzcash's own tests for `zcash_protocol` (58) and `zcash_primitives` (67) with
  the three changes; the 14 crates compiled with this library's features and lock file (523
  units, no warnings); the library built for the iPhone and the Simulator; the app's tests;
  and sending, receiving and syncing on an iPhone before the upgrade. On December 17, 2026 it
  synced past NU8's activation on mainnet (block 3,685,000), and sending and receiving
  worked after it.

## Fee: 1,000 zatoshis per action (after the Zecathon submission)

**Problem.** Since Mainnet block 3,590,000 (November 19, 2026) the standard fee is 1,000
zatoshis per logical action instead of 5,000 (ZIP 2009, a revision of ZIP 317). The pinned
crates still charged 5,000: five times the fee, and an amount that sets a wallet's
transactions apart from those of wallets that follow the new fee. Upstream made the change on
`main` (pull request 3283, released in `zcash_client_backend` 0.26.0), not on the 0.25.0
line.

**Change.** The 14 librustzcash crates come from commit
`2dd93ebf73a9eed0869db568d226bd4496483c68`, branch `zignal/fee-on-zcb-0.25.0` of
https://github.com/Zkignal/librustzcash: the NU8 commit above plus three backports
(`9435e486`, `f2b0cb1c`, `46de660d`) and the notice file. The standard fee rule follows the
ZIP 2009 schedule; change and dust handling follow it; the wallet database counts a note as
too small to spend by the fee at the height it would be spent at. Each commit message there
says what was taken and what was left out. Not taken: the pool-migration part of that pull
request (this build leaves that crate out) and upstream's new wallet tests.

Files: `Cargo.toml`, `Cargo.lock` and this file. No Swift or Rust source of the SDK changes.
Not on the `nu7` branch. (The 0.26 update below replaces these pins.)

## librustzcash 0.26

**Problem.** The NU8 and fee changes above were backports onto the 0.25.0 line, which upstream
no longer develops. `zcash_client_backend` 0.26.0 (December 16, 2026) has the Arti 0.44 move,
NU8 and the ZIP 2009 fee itself.

**Change.**
- `Cargo.toml`, `Cargo.lock`: the NU8 and fee pins are gone; the released versions have both. (The
  pins to Zignal's copy that are there now are for the Tor update, next section.) zcash_protocol 0.12.1, zcash_address 0.15.1, zcash_transparent 0.13.1,
  zcash_primitives 0.32.1, zcash_proofs 0.32.0, zcash_keys 0.18.1, zcash_script 0.7.1,
  zcash_client_backend 0.26.0, zcash_client_sqlite 0.24.0, pczt 0.11.0, orchard 0.17.0 and the
  crates they need. `sapling-crypto` is held at 0.10.0, the version upstream's release was
  built with; 0.10.1 came out on December 23, 2026.
- Compatible updates that fix advisories: `serde_json` 1.0.157 (RUSTSEC-2026-0649, -0650,
  -0659), `url` 2.5.9 with `form_urlencoded` 1.2.3 (RUSTSEC-2026-0592) and `rustix` 1.1.6
  (RUSTSEC-2026-0486); and `serde` 1.0.230, because 1.0.229 was withdrawn (yanked).
- `rust/src/lib.rs`, `rust/src/derivation.rs`, `rust/src/migration_turnstile.rs`: the calls
  follow the new crate APIs. The C header is byte for byte the one before.
  - Transactions are bounded at 320,000 bytes, the relay limit of ZIP 273 (the crates' default).
  - Requests about post-quantum transparent receivers are left out of
    `zcashlc_transaction_data_requests`: the C interface can't carry them, and this build
    creates none.
  - `zcashlc_set_custom_network` refuses heights that go down from one upgrade to the next.
  - An upstream unit test that didn't compile since NU7 was added does again.
- `Model/ScanRange.swift`: the new scan priority 55 (`ScanPriority::Anchor`). The wallet database
  returns it after every update of the chain tip, and the SDK stops the app at a priority it
  doesn't know.
- `Block/Actions/ScanAction.swift`: two more scan errors that a rewind solves
  (`ScanError::BlockHashMismatch`, `ScanError::CommitmentTreeConflict`).

**What changes for a wallet.** Its database is upgraded once, at the first start, without the
seed; an older version can't open it afterwards. While a wallet is three or more blocks behind,
its ZEC counts as pending instead of spendable, until it has caught up. Unchanged: transaction
version 6, an expiry of 120 blocks after the target height, and the fee. The crates also know
post-quantum transparent addresses (ZIP 333). Holding ZEC at one needs a feature that isn't
turned on here, and Zignal gives out and pays shielded (Orchard) addresses only.

**Checked.** The 22 crates that changed with 0.26 (21 of them against their public source, file
by file), and the seven updates the same way. Upstream's own tests for 13 crates (2,669). 399
wallet files written by the previous version, upgraded: the same accounts, notes, memos,
transactions and balances. This layer's C calls on 60 of them.

Files: `Cargo.toml`, `Cargo.lock`, the three Rust and two Swift files named above, and this
file. Not on the `nu7` branch.

## The Tor client moves to arti 0.49, and SQLite to 3.54.1

**Problem.** Arti 2.6 to 2.9 (arti-client 0.45 to 0.49) fixed security issues, one of them rated
high by the Tor Project (TROVE-2026-047), and the bundled SQLite had RUSTSEC-2026-0459.
librustzcash 0.26 is built on arti 0.44 and `rusqlite` 0.37, and the two have to move together
(https://github.com/zcash/librustzcash/issues/3246). Upstream merged both updates into `main` on
December 24, 2026; no release has them yet.

**Change.**
- `Cargo.toml`, `Cargo.lock`: the 14 librustzcash crates come from commit
  `43fdac0a65a3fb913d5e66e3c54caea046b7824e`, branch `zignal/arti-049-on-zcb-0.26.0` of
  https://github.com/Zkignal/librustzcash. That is commit
  `799b3a02eff51936c81f1f67a1c9ac5934b609c0` (the `zcash_client_sqlite` 0.24.0 release) plus three
  commits from upstream's `main`, unchanged: `e7bcc6e25` (Rust 1.92 or newer), `f659ba50d`
  (arti 0.49) and `5a244cc48` (`rusqlite` 0.42), and a notice file. Zignal goes back to crates.io
  when a release has them.
- This crate's own `rusqlite`, `schemerz-rusqlite`, `fs-mistrust` and `tor-rtcompat` move with
  them. `xz2` is replaced by `liblzma`, which arti uses now; as before, it is listed only so that
  the C library is built in instead of looked for on the phone.
- No Rust or Swift source of this SDK changes, and the C header is byte for byte the one before.
- `curve25519-dalek` 4.1.3 (RUSTSEC-2026-0620) leaves the lock file with this update, and
  `libsqlite3-sys` 0.40 has the fix for RUSTSEC-2026-0459.
- Versions: mostly those of upstream's lock file; the five `toml` crates are slightly newer. Where
  the newest release was only days old, the one before it was taken (`tokio` 1.54.2, `zstd`
  0.14.5 and others). `libc` stays at 0.2.189 (with `mio` 1.2.2): from 0.2.190 on, `libc` offers
  `proc_pidinfo` on macOS only, and `sysinfo` 0.38.4, which arti uses, needs it on iOS too.
  `schemerz-rusqlite` 0.420.0, of December 24, is the only version for `rusqlite` 0.42.

**Checked.** All 125 new package versions: the fingerprint against the registry, build scripts
and text; 77 of them file by file against their public source. The other 48 (arti's own crates
and three more, whose repositories the build machine couldn't reach) have the fingerprints in
upstream's lock file. Upstream's own tests for 13 crates
(2,670) and the 399 wallet files of the 0.26 check, with `libc` 0.2.191 and `mio`
1.2.5. With the versions in the lock file: the C calls on 60 of those wallets, and a compile
check of every crate for the iPhone and the Simulator.

Files: `Cargo.toml`, `Cargo.lock` and this file. Not on the `nu7` branch.

## Change: a message's transaction doesn't show the balance (build 12)

**Problem.** `zip317_helper` asked the wallet library to split change into up to four notes of at
least 0.1 ZEC. Each note is an action, and anyone can count actions, so a short message sent from
a wallet with more than 0.2 ZEC in one or a few notes had 3 to 5 actions instead of 2, and a
chat's first message up to 9 instead of 6. Found with `tools/tx-shape` (note 9 of
`docs/NOTES-FOR-ZCASH-DEVELOPERS.md`).

**Change.** `zip317_helper` uses `SplitPolicy::single_output()`: change is always one note. It
applies to every transaction this SDK builds. The cost: a wallet with one large note sends one
message at a time, until its change has confirmed. Zignal's "Prepare for chatting" makes several
notes when the user asks for it; it pays them to the wallet itself and doesn't use this setting.

Files: `rust/src/lib.rs` and this file. The changed spot is marked `Zignal patch`.

## Change: "transaction not found" over Tor doesn't depend on the server's words (build 12)

**Problem.** For a transaction the server doesn't know, a direct fetch goes by the gRPC code
(`NOT_FOUND`). Over Tor the Swift side (`TorClient.fetchTransaction`) only sees an error text and
looks for three phrases that lightwalletd and its nodes use. A server that answers with the right
code and other words made the fetch fail instead. Support for lightwalletd ends with NU9.

**Change.** `LwdConn::get_transaction` looks at the code and, for `NOT_FOUND`, puts "Transaction
not found" in front of the server's words. Texts from servers that send another code are still
recognised as before.

Files: `rust/src/tor.rs` and this file. The changed spot is marked `Zignal patch`.

## Change: two lookups for the app (build 12)

- `SDKSynchronizer.recentIronwoodActions(blocks:)`: how many Ironwood actions the newest scanned
  blocks hold, from the wallet database's `blocks` table. Nothing is sent. Zignal says "Zcash's
  private payments look paused" when an hour of blocks holds none.
- `SDKSynchronizer.serverHasTransaction(_:)`: whether the server knows a transaction, asked by ID
  (one request, over Tor when it is on). Zignal asks after a server refuses a transaction it is
  sent again, to tell "it has it already" from a real refusal without reading the server's words.

Files: `Sources/ZcashLightClientKit/Synchronizer/SDKSynchronizer.swift`,
`Sources/ZcashLightClientKit/DAO/BlockDao.swift`,
`Sources/ZcashLightClientKit/DAO/TransactionDao.swift` and this file. Every changed spot is marked
`Zignal patch`.

## Fix: blocks above the newest one were asked for at the end of every sync (build 12)

**Problem.** `BlockDownloaderImpl` opens a stream of up to 300 blocks and reads only as far as it
needs. The end of the stream was `max(downloadToHeight, start + 300)`, without a look at the last
block of the sync range, so the last stream of every sync asked for up to 300 blocks that don't
exist yet. lightwalletd sends block after block and fails only at the first missing one, which the
SDK never reads. ztreamer and Zinder refuse the whole range at once (`OUT_OF_RANGE`), so with them
the sync could never finish (seen in December 2026 with a public server of each). Upstream's 4.0.0
and `main` have the same line (read on December 30, 2026).

**Change.** The stream ends at the last block of the sync range at the latest
(`BlockStreamEnd.height`). The blocks fetched are the same; a sync of more than 100 blocks opens
one or two more streams at its end.

Files: `Sources/ZcashLightClientKit/Block/Download/BlockDownloader.swift` and this file.

## Change: a server that is a block behind gets a few seconds (build 12)

**Problem.** The height of the newest block and the blocks themselves are asked for separately, with
Tor on even over different routes, so one name can stand for two machines. If the one that serves
the blocks doesn't have the newest one yet, a strict server refuses the range (`OUT_OF_RANGE`). The
SDK's three quick retries are over at once, and the sync fails as if the server couldn't be reached.
By reading, not seen: the refusals we did see came from the fault above.

**Change.** `ZcashError.serverIsBehind` tells this refusal by its gRPC code, not by the server's
words. Each of the three retries then waits 5 seconds first (`ZcashSDK.serverBehindWait`); a stop
ends the wait. If the server is still behind, the sync fails as before and the SDK tries again by
itself every 10 to 30 seconds; Zignal then says that the server is behind.

Files: `Sources/ZcashLightClientKit/Modules/Service/GRPC/LightWalletGRPCService.swift`,
`Sources/ZcashLightClientKit/Block/CompactBlockProcessor.swift`,
`Sources/ZcashLightClientKit/Constants/ZcashSDK.swift` and this file. Every changed spot is marked
`Zignal patch`.

## Fix: `stop()` could be undone by the SDK itself

**Problem.** If `SDKSynchronizer.stop()` lands while a sync is running, cancelling the running
action usually surfaces as a transport error. `CompactBlockProcessor.run()` checks for service
errors before it checks for cancellation, so it resets the context and loops. At the top of the
loop it re-arms the repeating poll timer that `stop()` had just invalidated. That timer later
calls `start()`, and with `ZcashSDK.defaultRetries = Int.max` it keeps doing so. The processor
then syncs (network traffic, database writes) until the process exits, even though the host
app stopped it and released the synchronizer. If the app deleted the wallet's files in the
meantime, the next attempt recreates an empty `data.db` at the same path.

Also, `SDKSynchronizer.stop()` skipped stopping the processor when the status was `.stopped`
or `.disconnected`, which can be true while the poll timer is still armed.

**Changes.**
- `CompactBlockProcessor`:
  - `stopRequested`, set by `stop()` and cleared only by an explicit `start(retry:)`.
  - The poll timer calls a private `startSync(retry:)`, which never clears `stopRequested` and
    re-checks it right before creating the sync task.
  - `setTimer()` does nothing after a stop, and the timer callback returns early after a stop.
  - In `run()`, cancellation (or a requested stop) is handled before the service-error retry.
  - New `stopAndWait()`: stops, then waits for the running sync loop (and, see below, the
    mempool watcher) to exit.
- `SDKSynchronizer`:
  - `stop()` always stops the processor (stopping is idempotent).
  - New public `stopAndWait()`, which Zignal calls when a profile is locked.
- `Package.swift`: test targets removed (the tests are not vendored).

## Fix: stopped wallets kept old mempool watchers running

**Problem.** Every sync start (the poll timer starts one every 10 to 30 seconds) started a new
mempool watcher (`mempoolDetectionTask = Task { await watchMempool() }`) without cancelling
the previous one, and `stop()` cancelled only the newest. The older watchers ran until the
process exited, each with its own open mempool stream to the server. Every mempool
transaction they received went through `resolveMempools`, which opens the wallet database;
if the app had deleted the wallet's files, that recreated an empty `data.db` at the same path.
While a wallet runs, the watchers also pile up: after N sync starts there are N open streams
and every mempool transaction is decrypted N times.

**Changes** (`CompactBlockProcessor` only):
- A sync start creates a watcher only when none is running; `stop()` cancels it and clears it.
- The watcher loop also ends once `stopRequested` is set, and a transaction that arrives after
  a stop is dropped before it reaches the database.
- `stopAndWait()` closes the server connection once the sync loop has exited (which ends the
  open mempool stream), then waits for the watcher to exit. The service reconnects on its next
  call if the processor is started again, as it already does after its own retry path.

Files: `Sources/ZcashLightClientKit/Block/CompactBlockProcessor.swift`,
`Sources/ZcashLightClientKit/Synchronizer/SDKSynchronizer.swift`, `Package.swift`,
and this file. Every changed spot is marked `Zignal patch`.

Both fixes are reported upstream: https://github.com/zcash/zcash-swift-wallet-sdk/issues/2012
(the stop issue, and the mempool watchers in a follow-up comment).

## Change: the witness-repair record moves out of the app's preferences (after the Zecathon submission)

**Problem.** Once per app version and wallet, `SDKSynchronizer.prepare` runs a witness repair
and records the version it ran for in `UserDefaults.standard`, under
`ud_fixWitnessesLastVersionCall_<alias>`. Zignal names each wallet with an alias derived from
its profile (`c_<16 hex>`) and keeps the wallet files out of device backups, but the app's
preferences file is in every backup. One key per wallet showed how many wallets had been
opened, and each recorded version showed which app version that wallet last ran under. A
backup taken before a panic wipe and the phone after it showed that a wallet was removed.

**Change.** `WitnessesFixGate` keeps the record in a file, `witnesses_fix_version`, inside the
alias's own general storage folder (`Initializer.generalStorageURL`, which the SDK already
prefixes with the alias, for example `c_<alias>_general/`). That folder sits with the wallet's
other files, out of backups, and goes when the wallet's files are deleted. The decision rules
are unchanged. Zignal removes the old keys from its preferences at launch, so each wallet runs
the repair once more after the update (the repair is idempotent).

Files: `Sources/ZcashLightClientKit/Utils/WitnessesFixGate.swift`,
`Sources/ZcashLightClientKit/Synchronizer/SDKSynchronizer.swift`, and this file. Every changed
spot is marked `Zignal patch`. Not on the `nu7` branch.

## Change: a server switch doesn't restart a stopped synchronizer (after the Zecathon submission)

**Problem.** `SDKSynchronizer.switchTo(endpoint:)` validates the new server (a network call
that can take seconds), rebuilds the services, and then calls `start(retry: true)` whenever
the synchronizer is prepared. If the app stopped the synchronizer meanwhile (Zignal stops it
when the profile locks), the switch started it again. A wallet the app had stopped could keep
syncing and writing its files, including after a silent wipe had deleted them.

**Change.** `SDKFlags` gets `stoppedByClient`, set by `stop()` and `stopAndWait()` (through
`sdkStopped()`) and cleared by the client's next `start(retry:)` (through `sdkStarted()`).
`switchTo` restarts only while it's false. The app also stops the wallet again if it was
locked while settings were being applied, and counts that work as a wallet winding down.

Files: `Sources/ZcashLightClientKit/Utils/SDKFlags.swift`,
`Sources/ZcashLightClientKit/Synchronizer/SDKSynchronizer.swift`, and this file. Every changed
spot is marked `Zignal patch`. Not on the `nu7` branch.

## Change: no transparent-address queries (after the Zecathon submission)

**Problem.** On every sync, `FetchUTXOsAction` asked the light server for the unspent outputs of
every transparent address of the wallet (`UTXOFetcher`, `listTransparentReceivers`), and
`BlockEnhancer` answered librustzcash's `transactionsInvolvingAddress` requests with
`getTaddressTransactions`. Both use `ServiceMode.direct`, so they leave from the phone's own
IP address even with Tor on. The server received the same list of the wallet's transparent
addresses on each sync: a stable identifier that follows the wallet across IP addresses, VPN
exits and Tor. Zignal uses shielded (Orchard) addresses only and never shows a transparent one.

**Change.** `FetchUTXOsAction.run` skips the fetch and goes straight to the next step.
`BlockEnhancer` drops `transactionsInvolvingAddress` requests before its loop. Transaction
fetches for the wallet's own transactions (`.enhancement`, over Tor when it's on) are unchanged.
Side effect: ZEC sent to one of the wallet's transparent addresses isn't seen by Zignal (the app
never gives one out; restore the words in a full wallet to recover such funds).

Files: `Sources/ZcashLightClientKit/Block/Actions/FetchUTXOsAction.swift`,
`Sources/ZcashLightClientKit/Block/Enhance/BlockEnhancer.swift`, and this file. Every changed
spot is marked `Zignal patch`. Not on the `nu7` branch.

## Change: a recent mainnet checkpoint (after the Zecathon submission)

**Problem.** The newest bundled mainnet checkpoint was block 3,390,000 (June 2026), before NU6.3
and NU7. The SDK uses bundled checkpoints in two places: a wallet restored from its recovery
phrase starts scanning at the newest checkpoint before the date the user gives
(`BundleCheckpointSource.estimateBirthdayHeight`), and a new wallet that can't reach the server
while it's created starts at the newest checkpoint. A new wallet created online already starts
near the chain tip (it asks the server for a recent tree state).

**Change.** `Sources/ZcashLightClientKit/Resources/checkpoints/mainnet/3565000.json` (block
3,565,000, November 12, 2026, after NU7), in the same format as the others plus the Ironwood
tree (`ironwoodTree`, which `Checkpoint` already reads). It was fetched with the SDK's own
`getTreeState` from two separate operators (zec.rocks and Stardust); every field matched. The
app starts a restore at the beginning of the day before the date picked (`RestoreStart` in the
app), so a checkpoint later on the picked day is never used. A restore picked on November 14,
2026 or later now scans from block 3,565,000 instead of 3,390,000 (in any time zone); dates up
to November 12 still start at 3,390,000 (safe, slower).

Files: `Sources/ZcashLightClientKit/Resources/checkpoints/mainnet/3565000.json` (new, sha256
`a988108af7bf2d9ae92a26ed41755f35ee4d08d7e6418b7896635f79510d68be`) and this file. No Swift or
Rust change in the SDK. Not on the `nu7` branch.

## Change: the newest scanned block's time (after the Zecathon submission)

**Problem.** Zignal's protocol picks each message's daily conversation tag and stamps its
prekeys with a time, and the contact checks both against block times. The app took that time
from the phone's clock, so a phone with the wrong date sent messages its contacts couldn't read.
The SDK had no public way to read a block's time.

**Change.** `SDKSynchronizer.latestScannedBlock()` returns the height and header time of the
highest scanned block (`maxScannedHeight` and the wallet database's `blocks` table, through the
existing `TransactionSQLDAO.blockForHeight`). It reads the wallet database only; nothing is
sent to the server.

Files: `Sources/ZcashLightClientKit/Synchronizer/SDKSynchronizer.swift` and this file. The
changed spot is marked `Zignal patch`. Not on the `nu7` branch.

## Measurement: how crowded the synced blocks are (Debug builds only, after the Zecathon submission)

**Why.** To read a message, the wallet fetches its transaction from the light server by ID, so
the server learns which transactions carry the wallet's messages (the app's PRIVACY.md says
so). The planned fix fetches other shielded transactions from the synced blocks along with the
real one (cover fetches). How many to fetch, and which, depends on how many shielded
transactions a batch of blocks holds and how many actions they carry.

**Change.** Debug builds only (`#if DEBUG`): for each batch of compact blocks written to the
cache, the SDK prints to Xcode's console the number of blocks and transactions, how many carry
Ironwood, Orchard or Sapling parts, and how many Ironwood actions those transactions have
(grouped 1, 2, 3-4, 5-8, 9-16, 17+). For each transaction the wallet fetches by ID, it prints
the size in bytes. It prints no transaction ID, address or block height, stores nothing and
sends nothing. Release builds, including TestFlight, contain none of this code.

Files: `Sources/ZcashLightClientKit/Utils/ZignalCrowdMeter.swift` (new),
`Sources/ZcashLightClientKit/Block/Download/BlockDownloader.swift`,
`Sources/ZcashLightClientKit/Block/Enhance/BlockEnhancer.swift` and this file. The changed
spots are marked `Zignal patch`. Not on the `nu7` branch.

## Change: the Ironwood data check runs again (after the Zecathon submission)

**Problem.** Past the NU6.3 ("Ironwood") activation, compact-block scanning is what finds the
wallet's shielded transactions, so the SDK refuses a server that serves no Ironwood data: it
asks for the tree state at the server's tip and needs a non-empty Ironwood tree. Without the
check, such a server lets the wallet sync and silently find nothing. The check ran only while
the server's consensus branch ID was NU6.3's own, so it stopped when NU7 activated on
November 6, 2026.

**Change.** `ValidateServerAction` runs the check whenever the server's tip is at or past the
NU6.3 activation height (mainnet 3,428,143, testnet 4,134,000; never on a custom network). The
heights are written in the Swift file, because this build's
`zcashlc_ironwood_activation_height` is a stub. Cost: one more small request (`GetTreeState`
for the tip) at the start of each sync, over Tor when Tor is on.

Files: `Sources/ZcashLightClientKit/Block/Actions/ValidateServerAction.swift` and this file.
The changed spots are marked `Zignal patch`. Not on the `nu7` branch.
