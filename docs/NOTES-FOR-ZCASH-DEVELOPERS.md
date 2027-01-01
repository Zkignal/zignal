# Notes for Zcash developers

What building Zignal (a messenger on shielded memos, iOS, Zcash Swift SDK 3.0.0) showed us
about the light-wallet stack. Written for people who build wallets and apps on Zcash. Each
note says what we saw, where the code is, and what we don't know. Updated January 1, 2027:
note 11 is new: what an app that sends memos can do before NU9. Notes 9 and 10 are from
December 30 (note 10 has one addition), notes 3 and 7 from December 28, notes 6 and 8 from
December 23.

Corrections are welcome: open an issue, or see [SECURITY.md](../SECURITY.md) for anything
sensitive. The text of these notes may be reused freely; the code they point to keeps its own
licence (see [LICENSE](../LICENSE) and `vendor/`).

1. [How crowded shielded blocks are](#1-how-crowded-shielded-blocks-are-measured-on-mainnet)
2. [The light server sets your clock](#2-the-light-server-sets-your-clock)
3. [What Tor covers in the Swift SDK](#3-what-tor-covers-in-the-swift-sdk-and-what-it-doesnt)
4. [Swift SDK 3.0.0 after NU7](#4-swift-sdk-300-after-nu7)
5. [Binary data in memos](#5-binary-data-in-memos)
6. [Network-wide ceilings](#6-network-wide-ceilings)
7. [Getting ready for a network upgrade](#7-getting-ready-for-a-network-upgrade-what-nu8-took)
8. [Fuzzing a memo protocol](#8-fuzzing-a-memo-protocol)
9. [What a message transaction shows](#9-what-a-message-transaction-shows-measured)
10. [Light servers other than lightwalletd](#10-light-servers-other-than-lightwalletd)
11. [Before NU9: what an app that sends memos can do now](#11-before-nu9-what-an-app-that-sends-memos-can-do-now)

## 1. How crowded shielded blocks are (measured on mainnet)

**Why it matters.** To read a memo, a light wallet asks its server for the whole transaction
by ID (`GetTransaction`), so the server learns which transactions a wallet cares about. Every
fix for that (decoy fetches, fetching in fixed rounds, private retrieval) depends on how many
other transactions there are to hide among. We couldn't find the numbers, so we measured.

**How.** A Debug-only counter in our copy of the SDK counts, for each batch of blocks the
wallet syncs, the transactions and their Ironwood action counts, from the compact blocks the
wallet downloads anyway. No transaction IDs, addresses or heights; nothing is stored or sent.
See "Measurement" in
[`ZIGNAL-PATCHES.md`](../vendor/zcash-swift-wallet-sdk/ZIGNAL-PATCHES.md).

**One sync on November 25, 2026: 5,411 blocks (about 1.6 days at 25 seconds a block).**

| Per 100 blocks (53 full batches) | Median | Lowest | Highest |
|---|---|---|---|
| Transactions in the compact blocks | 68 | 16 | 173 |
| Of those, with Ironwood actions | 62 | 15 | 166 |

| Ironwood actions in a transaction (3,793 transactions) | Share |
|---|---|
| 1 | 13.9% |
| 2 | 65.8% |
| 3 or 4 | 15.6% |
| 5 to 8 | 4.4% |
| 9 to 16 | 0.3% |
| 17 or more | 0.1% |

- That is about 0.6 Ironwood transactions per block. ZecHub's count for November 15 to 22
  (13,358 Ironwood transfers, in its
  [digest of November 22](https://zechub.substack.com/p/zcash-ecosystem-digest-november-22nd))
  works out to about 0.55 per block, so the two agree.
- Two full transactions fetched during the sync were 9,166 and 12,322 bytes.
- In a 100-block batch, transactions with 3 or more actions: median 13, lowest 1. With 5 or
  more: median 2, lowest 0.

**What we take from it.**
- A single block is no crowd: many blocks hold no shielded transaction at all. Decoys have to
  come from a batch of blocks, or several.
- Two-action transactions are the crowd. A transaction with many actions (for us, a long
  message split over several memos) has almost nothing that looks like it, so decoys must be
  matched by action count, in ranges, or it stands out anyway.
- A fixed number of fetches after every sync, real ones first and decoys to fill, also hides
  whether anything arrived. The idea is from
  [Blindfetch](https://github.com/YASASWIP012/blindfetch), a Zecathon entry; it needs no
  server change.

**Limits.** One wallet, one window of 1.6 days, three weeks after NU7. Two batches were
counted twice (a re-scan), which doesn't move the medians. Treat it as an order of
magnitude and measure again before relying on it.

## 2. The light server sets your clock

**What we saw.** A light wallet takes two things from its server unchecked that an app can
easily mistake for facts:
- **Block times.** A compact block carries a height, its hash, the previous hash and a time.
  The wallet checks that each block points at the one before it. Nothing in there lets a
  phone check proof of work, and nothing checks the time.
- **Where a new wallet starts.** For a new wallet the SDK asks the server for the chain tip
  and starts a little below it (`Initializer.swift`). A server can start a new wallet at any
  height it likes.

**Why it matters.** Anything an app times by block time can be moved by the server: expiry,
key lifetimes, replay windows, "sent on" dates. In Zignal a message carries a tag for its
day, prekeys live 21 days and replay records 30. A server that dated one block weeks ahead
could end every invite a user had handed out and empty the replay records.

**What we tried first, and why it wasn't enough.** Comparing with the phone's clock: phones
with a wrong date are common, they then stop working, and a phone wrong the same way as the
server hides it.

**What Zignal does now: a clock from block height.** `HeightClock` in
[`WalletSupport.swift`](../ios/Zignal/Zignal/Core/WalletSupport.swift), tests in
`HeightClockTests`:
- Anchors: the (height, time) pairs of checkpoints the SDK ships. Never anything a server
  said.
- Spacing: 75 seconds a block, 25 from NU7 (block 3,543,405, ZIP 218). Between two anchors
  the difference between that and the real time is spread evenly (plain spacing was 16 to 19
  hours off over five months).
- Measured: 6 minutes off, 13 days after the newest anchor.
- A block time more than a day from its height's time is replaced by the height's and the
  user is told. Steps that can't be undone wait until the two match.
- A block the clock can't date (below its oldest anchor, without a height, or with a height
  no chain has) gives no time at all.
- A test fails when an SDK update ships a newer checkpoint, so the anchors move with it.

**What it doesn't solve.**
- A server that serves a whole fake chain, with heights to match, isn't caught.
- A network upgrade that changes the block spacing needs a new row in the table.
- A server off by less than a day goes unnoticed.

**What would be better.** A way for a wallet to check a server's word about the chain.
[Zaino 0.11.0-rc1](https://forum.zcashcommunity.com/t/zaino-0-11-0-rc1-a-new-home-at-umbriel-systems-and-a-big-step-forward/59544)
adds experimental calls for block headers and for a proof that a block is in the chain
(`GetHistoryProof`). We haven't used them yet. Asking a second server for its
tip is a cheaper partial check.

## 3. What Tor covers in the Swift SDK, and what it doesn't

Read from the source of SDK 3.0.0 as Zignal builds it. With Tor turned on:

| Request | Goes over Tor? |
|---|---|
| Sending a transaction | Yes |
| Fetching a transaction by ID (memos, status) | Yes, one circuit per transaction ID |
| Server check (`GetLightdInfo`), chain tip | Yes |
| Tree state when a wallet is created | Yes |
| Downloading compact blocks | **No, direct** |
| Subtree roots, the scanner's tree state | **No, direct** |
| The mempool stream (new transactions, live) | **No, direct**, open while the wallet runs |
| Transparent address history and UTXOs | **No, direct** (Zignal no longer asks, see below) |

- Upstream knows: [zodl-inc/zodl-swift-wallet-sdk#14](https://github.com/zodl-inc/zodl-swift-wallet-sdk/pull/14)
  says block download, subtree roots and the mempool stream stay direct because the Rust
  connection they use has no Tor path. It was closed in October 2026 in favour of another
  implementation. Zodl's wallet and its newer SDK send requests through Oblivious HTTP relays;
  our README's [Network privacy](../README.md#network-privacy-tor-a-vpn-or-your-own-server)
  section says why Zignal uses Tor instead.
- So with Tor on, a server still sees the phone's IP address when it syncs and for as long
  as the app is open. It doesn't see the IP address on the fetches, but it can often link
  them by timing: the wallet fetches a transaction right after it downloaded, directly, the
  block that holds it.
- **A wallet identifier to look for in your own app:** until we removed it, every sync sent
  all of the wallet's transparent addresses in one direct request. That lets a server
  recognise the same wallet across IP addresses, VPNs and Tor. Zignal uses shielded
  addresses only and no longer asks ("no transparent-address queries" in
  [`ZIGNAL-PATCHES.md`](../vendor/zcash-swift-wallet-sdk/ZIGNAL-PATCHES.md)).
- If your app has a Tor switch, say next to it what it doesn't cover. Ours is in the
  README's Network privacy section, in [PRIVACY.md](../PRIVACY.md) and on the Network screen.
- **A Tor library version to check.** Zodl reports
  ([zodl-inc/slipstream#37](https://github.com/zodl-inc/slipstream/pull/37)) that since
  November 15, 2026 the Tor network's consensus sometimes lacks its `bandwidth-weights` line,
  and that Arti 0.43 then gives every guard a weight of zero and can't build a circuit; Arti
  0.44 picks one at random instead. We haven't confirmed the cause ourselves. Our build of
  the SDK's Rust layer moved to 0.44 in December 2026, by taking the librustzcash crates
  from librustzcash commit `9a3ffd33`: the `zcash_client_backend` 0.25.0 release plus the one
  commit that raises Arti. If yours is on 0.43, look at it too.
  Zignal is on 0.49 now (next point).
- **Move past Arti 0.44 if you can.** Arti 0.44 is Arti 2.5.0 of June 30, 2026, and it is what
  `zcash_client_backend` 0.26.0 builds with. Arti 2.7.0 (October 1, 2026; arti 0.47) fixed an
  issue the Tor Project rates high in how half-closed streams are handled (TROVE-2026-047:
  memory use and a "dropped cells" side channel) and five it rates medium, four of them in how
  a client downloads and reads the directory (TROVE-2026-028, -029, -046, -048). Arti 2.8.0
  and 2.9.0 added low-severity fixes, dependency updates and a changed list of directory
  authorities. The details are in
  [Arti's changelog](https://gitlab.torproject.org/tpo/core/arti/-/blob/main/CHANGELOG.md).
- **How we did it.** Arti and librustzcash's SQLite have to move together, because both link the
  same C library ([zcash/librustzcash#3246](https://github.com/zcash/librustzcash/issues/3246)).
  Upstream merged both updates into `main` on December 24, 2026; as of December 27 no release
  had them. We put those commits, unchanged, on top of the 0.26 release:
  [Zkignal/librustzcash, branch
  `zignal/arti-049-on-zcb-0.26.0`](https://github.com/Zkignal/librustzcash/tree/zignal/arti-049-on-zcb-0.26.0).
- **A trap on iOS:** `sysinfo` 0.38.4, which Arti uses, calls `proc_pidinfo`, and `libc` offers
  that on macOS only from 0.2.190 on. The build works on Linux and macOS and fails for iPhone.
  Holding `libc` at 0.2.189 fixes it.

## 4. Swift SDK 3.0.0 after NU7

**Start somewhere else if you start today.** SDK 3.0.0 belongs to the old
`zcash-swift-wallet-sdk` line. Its
[final release](https://github.com/zcash/zcash-swift-wallet-sdk/releases/tag/4.0.0) (October
2026) says support ends when NU7 activates and development continues in
[Zodl's Swift Wallet SDK](https://github.com/zodl-inc/zodl-swift-wallet-sdk) (8.2.0 on
November 30, 2026), licensed AGPL-3.0 with a separate commercial licence since August 2026.
Check its licence against how you distribute your app. Zignal is still on
its own patched copy of 3.0.0; this note is about that copy.

The prebuilt Rust library of SDK 3.0.0 doesn't know NU7's mainnet height: past block
3,543,405 it computes the wrong consensus branch, syncing stops and transactions would be
built wrong. Zignal builds that library from source on librustzcash's NU7 releases instead.
Everything is in [`ZIGNAL-PATCHES.md`](../vendor/zcash-swift-wallet-sdk/ZIGNAL-PATCHES.md)
and under `vendor/` (MIT, as upstream):
- **The NU7 build:** the crate versions, the source changes the new crate APIs needed, and a
  build script that keeps the build machine's file paths out of the library.
- **`stop()` could be undone by the SDK itself**, and stopped wallets kept old mempool
  watchers running. Both matter for any app that locks: a "stopped" wallet kept syncing and
  could write its files again. Reported upstream as
  [zcash/zcash-swift-wallet-sdk#2012](https://github.com/zcash/zcash-swift-wallet-sdk/issues/2012).
- **A record the SDK keeps per wallet in the app's preferences** (which go into device
  backups) moved into the wallet's own folder. Worth a look if your app holds more than one
  wallet, or promises that deleting one leaves nothing behind.
- **RustSec advisories in the SDK's lock file**, each with why it does or doesn't matter for
  a wallet, and which ones a compatible update clears.

## 5. Binary data in memos

- **Start a binary memo with `0xFF`.** ZIP 302 reads a memo whose first byte is `0xF4` or
  below as UTF-8 text. Our first format began with two ASCII letters, so wallets and the SDK
  took it for text, found it wasn't valid, and rejected it. With `0xFF` in front (arbitrary
  data) the SDK hands the other 511 bytes back untouched.
- **Several memos in one transaction** work through a ZIP 321 payment request with one
  zero-value output per memo (or with an amount: our postage puts a little ZEC on the first
  five memos of a chat's first message, with no output added). The fee follows the number of
  actions (ZIP 317), so it shows roughly how many memos a transaction carries.
- **Pad every memo to the full 512 bytes with random bytes**, so a short one doesn't look
  different inside the note encryption.
- **Give each contact its own address.** The SDK makes Orchard-only unified addresses on
  request, so contacts can't compare notes and link you.
- Our envelope is in [`zkw-core/src/envelope.rs`](../zkw-core/src/envelope.rs), with a Python
  reference and test vectors in [`zkw-ref/`](../zkw-ref).

## 6. Network-wide ceilings

**What we found.** Since NU7, ZIP 218 caps each block at 330 shielded units across all pools
together: one per Ironwood or Orchard action, one per Sapling spend or output. A transaction
that exceeds it alone can never be mined. With 25-second blocks that is the whole network's
shielded budget: 13.2 units a second.

**What it means for memo apps.** A message in one memo costs two actions, so the network
could carry at most 165 such messages per block (about 6.6 a second, 570,240 a day) if
nothing else were on chain. A chat's first message in Zignal takes 6 actions (55 per block):
five memos and the change; a message spread over 15 memos takes 16 (20 per block). Today's
use is far below that (note 1: a median of 62 Ironwood transactions per 100 blocks), but
every app shares the same budget. We keep messages to as few memos as we can.

**ZIP 223 (20-second blocks).** Planned for a later upgrade, NU7.1, which was reported to
have rough consensus on December 1, 2026. We found no activation date as of December 23, and
it is not among the ZIPs that NU8 deployed (ZIP 280), so blocks stay 25 seconds apart for
now. ZIP 223 lowers the budget to 264 units per block, so the per-second ceiling stays the
same. It also says wallets should raise the default expiry from 120 to 150 blocks for a
transaction whose target height is at or after activation, which keeps it at 50 minutes.
Count expiry in blocks, and check the delta your library uses after activation: one still at
120 blocks gives 40 minutes. (A version of this note published on December 3, 2026 said ZIP
223 doesn't set the default expiry. It does.) Anything that turns heights into times needs
the new spacing from the activation height on; in Zignal that is `HeightClock` in
[`WalletSupport.swift`](../ios/Zignal/Zignal/Core/WalletSupport.swift).

**Telling that a transaction has expired.** A wallet that scans the newest blocks first can
see a mined transaction as expired after a long pause: the chain tip is past its expiry
height, but the block that mined it hasn't been scanned yet. Count a transaction as expired
only once the wallet's fully scanned height has passed its expiry height. Anything that
offers to send again on "expired" can otherwise pay twice. Ours is `TransactionExpiry` in
[`WalletSupport.swift`](../ios/Zignal/Zignal/Core/WalletSupport.swift).

**The fee is visible.** ZIP 2009 lowered the conventional fee from 5,000 to 1,000 zatoshis
per action from block 3,590,000 (November 19, 2026). Wallets move to it at different times,
and the fee is public, so until most have moved, the fee shows which rule a wallet follows.
Zignal moved on December 22, 2026: a one-memo message costs 2,000 zatoshis, measured on an
iPhone. Upstream released the change in `zcash_client_backend` 0.26.0, which Zignal uses
since December 25. Before that we took three commits of it back to 0.25.0, in
[Zkignal/librustzcash, branch
`zignal/fee-on-zcb-0.25.0`](https://github.com/Zkignal/librustzcash/tree/zignal/fee-on-zcb-0.25.0).
If your app works out a fee itself (ours did, to split a balance into notes), change it in
the same step: a fixed 5,000 in the app is easy to miss.

## 7. Getting ready for a network upgrade: what NU8 took

**Where it stands.** NU8 (ZIP 280) activated on mainnet at block 3,685,000 on December 17,
2026, after testnet (block 4,726,000, December 11). Its consensus branch ID is `0x42E13092`.
The mainnet height was set on December 13, less than four days before activation. 20-second
blocks (ZIP 223) are not part of it (note 6). The rest of this note was written before
activation.

**How it went for us.** With the backport below, an iPhone synced past the activation
through a light server running NU8-ready software, and Zignal's version 6 transactions
were mined after it, messages both ways included. We haven't tested receiving ZEC sent in
a version 7 transaction.

**What an app on a light wallet needs before activation.**
- **A Zcash library that knows the upgrade.** A new upgrade means a new consensus branch ID.
  A library that doesn't know it builds transactions that are invalid after activation, and
  syncing stops: what happened to SDK 3.0.0's prebuilt library at NU7 (note 4).
- **Check where the upgrade lands in your library's history.** NU8 was added to
  librustzcash's `main` branch only. On December 14 its maintenance branches for the NU7
  releases (`maint/zcash_primitives-0.31.x`, for example) had no NU8. A wallet pinned to
  those releases has to move to `main`, with every API change since, or carry the upgrade
  itself. We backported three small commits (the upgrade and its two activation heights)
  onto the commit we build from, and published the result:
  [Zkignal/librustzcash, branch `zignal/nu8-on-zcb-0.25.0`](https://github.com/Zkignal/librustzcash/tree/zignal/nu8-on-zcb-0.25.0).
  It doesn't read version 7 transactions, NU8's new format; versions 5 and 6 stay valid
  after NU8. `zcash_client_backend` 0.26.0 (December 16) has NU8 and version 7, and replaced
  our backport on December 25.
- **Don't tie a check to one upgrade's branch ID.** Swift SDK 3.0.0 refuses a light server
  that serves no Ironwood data, but only while the server's consensus branch ID is NU6.3's
  own (`ValidateServerAction`). So the check stopped running at NU7, and nobody had turned
  it off. Compare heights instead: at or after the activation. Our build runs it again from
  the NU6.3 height on (`ZIGNAL-PATCHES.md` in `vendor/zcash-swift-wallet-sdk/`).
- **Anything that turns heights into times** needs the new spacing from the activation
  height on, when an upgrade changes it. NU8 doesn't. A clock that keeps assuming 25 seconds
  after a move to 20 runs 5 seconds per block fast: more than a day off after about 17,280
  blocks, four days. In Zignal that would be one new row in `HeightClock`'s spacing table.
- **Limits on heights a user types** (a restore height, say) should count at the fastest
  spacing that may apply, so a real height is never refused. Ours, `WalletStart.likelyTip`
  in [`WalletSupport.swift`](../ios/Zignal/Zignal/Core/WalletSupport.swift), counts 20
  seconds already.
- **Expiry** in blocks, not minutes (note 6).
- **Your light server** must run software that knows the upgrade, or syncing stops until it
  does. Its answer to `GetLightdInfo` names the next upgrade and its height (`upgradeName`,
  `upgradeHeight`); Swift SDK 3.0.0 doesn't use them.

## 8. Fuzzing a memo protocol

**Why it matters.** Anyone who knows one of your addresses can put any 512 bytes into your
wallet for the price of a fee, so every memo is untrusted input. In an app whose Rust core
sits behind a Swift binding that keeps it under a lock (ours does), a panic poisons the lock:
every later call fails until the app restarts, and the same memo fails it again after the
restart, because the wallet reads it again. One crafted memo could end messaging for that
profile. Check what your binding does on a panic.

**What we run.**
- A Python reference of the protocol with byte-exact test vectors
  ([`zkw-ref/`](../zkw-ref)), fed millions of mutated real memos and random bytes. The app's
  Swift parsers are ported to Python with Swift's out-of-range trap, so a slice that would
  crash the app fails the run.
- A Rust test in the core with no extra crates,
  [`zkw-core/tests/fuzz_receive.rs`](../zkw-core/tests/fuzz_receive.rs): mutated memos,
  random bytes behind real headers, memos with only their body changed (so they reach
  decryption and the handshake), and mutated invites. A fixed seed makes any failure
  repeatable, and a panic prints the input. 200,000 rounds take seconds in a release build.
- The same for the build 8 protocol,
  [`zkw-core/tests/fuzz_v04.rs`](../zkw-core/tests/fuzz_v04.rs): changed and random memos,
  invites and saved chats.

**What it found.** No crash. One mismatch: the app read part of a memo's header itself (to
name a contact from the invite a chat answers), and it read the first matching part where
the core kept the last. A sender holding two of your invites could make the two disagree. If
your app reads anything the core also reads, read it the way the core did, or give no
answer when they could differ.

**Limits.** Not coverage-guided (no cargo-fuzz in our build), and the SDK's own parsers
aren't fuzzed.

## 9. What a message transaction shows, measured

**The question** came from a reader on the Zcash forum: do two messages of different lengths
look the same on chain?

**What we did.** [`tools/tx-shape`](../tools/tx-shape/tests/shape.rs) makes real memos with the
messaging core, writes the payment request the way the app does, and lets the app's wallet
library (librustzcash 0.26) build and prove the whole transaction in a test wallet, on a test
chain with NU8 active. It then compares everything anyone can read: transaction version, pools,
number of actions, fee, size, proof size, flags, value balance, lock time and expiry height.
Run on December 28, 2026.

| Message | Actions | Fee (ZEC) | Transaction size |
|---|---|---|---|
| 1, 100 or 362 bytes of text | 2 | 0.00002 | 9,166 bytes |
| 363 or 849 bytes | 3 | 0.00003 | 12,322 bytes |
| 4,000 bytes, the longest | 10 | 0.0001 | 34,414 bytes |
| A chat's first message, 1 or 318 bytes | 6 | 0.00006 | 21,790 bytes |
| The same with 0.0002 or 0.001 ZEC of postage | 6 | 0.00006 | 21,790 bytes |

Within each row, every field was the same. So a short text doesn't show its length, a long one
shows it in steps of 487 bytes, and postage doesn't show. The first two sizes are also what we
saw on mainnet: the two transactions fetched for note 1 were 9,166 and 12,322 bytes.

**What we found: the balance can show.** The same 1-byte message, from wallets that hold
different notes:

| The wallet holds | Actions | Fee (ZEC) |
|---|---|---|
| One note of 0.2 ZEC or less | 2 | 0.00002 |
| One of 0.25 | 3 | 0.00003 |
| Two of 0.125 (one of 0.25 after its first message) | 2 | 0.00002 |
| One of 0.35 | 4 | 0.00004 |
| One of 0.5, or one of 5 | 5 | 0.00005 |
| Four of 0.2 | 2 | 0.00002 |
| Five of 0.002 (after "Prepare") | 2 | 0.00002 |
| Ten of 0.000012 | 5 | 0.00005 |

The cause is the change strategy the Swift SDK gives the wallet library (`zip317_helper` in
`rust/src/lib.rs`): aim for four notes of at least 0.1 ZEC and split change to get there. That
is useful in a wallet, because several payments can then go out in a row. In a messenger it
makes some messages stand out, and it says that the sender has at least 0.2 ZEC. It lasts until
the balance is split, normally one message. We had assumed that one short message is always two
actions; only the test on whole transactions showed otherwise. If your app sends memos
through this SDK, check the same. The Android SDK's source has the same setting (read on
December 28, 2026; we haven't tested it). Build 11 still does this.

**What we changed (build 12).** `zip317_helper` now asks for one change note
(`SplitPolicy::single_output()`). With that, the same short message is 2 actions from every
wallet in the table except the last: ten notes of 0.000012 ZEC still take 5, because they have
to be combined. A chat's first message from one note of 0.5 ZEC is 6, like any other. The
price: a wallet with one note can send one message, and the next waits until the change has
confirmed. Zignal's "Prepare" splits the balance into several notes once, when the user asks,
and that transaction looks like what it is.

**Limits.** One library version and a test chain, not mainnet. The test compares what can be
read, not timing: when messages are sent, how often, and what the light server sees are outside
it. The random and encrypted fields (nullifiers, commitments, ciphertexts, proofs) aren't tested
for being indistinguishable; that rests on Zcash's own design.

## 10. Light servers other than lightwalletd

**Why now.** A proposal on the Zcash forum would end lightwalletd's support with NU9
([thread](https://forum.zcashcommunity.com/t/proposal-lightwalletd-end-of-support-on-nu9/60576)).
On December 28, 2026 all six of Zignal's default servers ran lightwalletd 0.7.0, so we looked at
what the Swift SDK expects of its server, and then ran build 12 against a public ztreamer server
and a public Zinder server. We found two faults in the SDK and fixed both in our copy.

- **Every sync ended with a request for blocks that don't exist yet.** `BlockDownloaderImpl`
  opens a stream of up to 300 blocks and reads only as far as it needs, but the end of the
  stream was `max(downloadToHeight, range.lowerBound + 300)`, without a look at the last block
  of the sync range. lightwalletd sends block after block and answers `OUT_OF_RANGE` at the
  first missing one (`GetBlockRange` in `common/common.go`), which the SDK never reads.
  ztreamer checks the range first and refuses it as a whole ("range exceeds compact tip",
  `admit_range` in `crates/service/src/compact/blocks/mod.rs`), and the Zinder server answered
  with the same code. So with these two the sync never finished: near the tip the request is
  always too long, however long one waits. ECC's final 4.0.0 has the same line, and so do 9.2.0
  and `main` of the ZODL SDK that continues it (read on December 30, 2026), so other apps on
  either should see it too. Our fix ends the stream at the last block of the sync range:
  `min(max(downloadToHeight, range.lowerBound + 300), syncRange.upperBound)`. With it, both
  servers sync to the tip. The ZODL SDK tracks it as
  [issue 132](https://github.com/zodl-inc/zodl-swift-wallet-sdk/issues/132) (open on December
  31). By our reading of its `main`, the fault is on `SDKSynchronizer`'s path only: the newer
  `SlipstreamSynchronizer` doesn't sync through `BlockDownloader`.
- **"Transaction not found" over Tor went by the server's words.** For a transaction the server
  doesn't know, the SDK's direct path goes by the gRPC code (`NOT_FOUND`). Its Tor path
  (`TorClient.fetchTransaction`) sees only a text and looks for the phrases lightwalletd and
  its nodes use, with their capital letters. In that thread, a tester found that six public
  servers agree on the code and differ in the words (posts 12 and 13). Our copy now goes by the
  code (`LwdConn::get_transaction` in `rust/src/tor.rs`).
- **A server that really is a block behind.** The SDK asks for the newest height and for the
  blocks in separate requests, and with Tor on the first goes over Tor while the blocks come
  directly (note 3), so one name can be answered by two machines. A strict server then refuses
  the range for a moment, and the SDK's three retries are over at once. Our copy waits 5 seconds
  before each when the code is `OUT_OF_RANGE` (`ZcashError.serverIsBehind`). By reading; we
  haven't seen this case.
- **Whether the server accepts Tor.** The ztreamer server did, both ways. The Zinder server did
  not: a send came back as HTTP 403 with a page instead of a gRPC answer ("received message with
  invalid compression flag: 10" in tonic), and messages arrived only with Tor off. That looks
  like the network in front of the server and not Zinder itself; we can't tell from outside. For
  a wallet that relies on Tor, it decides whether a server can be a default.
- **Read, not tested:** a server that returns a refused send as a gRPC error instead of inside
  `SendResponse` (reported in the same thread for zaino-state 0.6.0). After a refused resend,
  Zignal now asks the server for the transaction by ID instead of reading the refusal.

**A shared test.** [lwp-conformance](https://github.com/OyeyipoEmmanuel/lwp-conformance), by
Emmanuel Oyeyipo, sends the same requests to light servers and compares how they fail. Since
December 30 it has a case for a range that starts below the newest block and ends above it. In
its published results lightwalletd sends the blocks it has and then the error, and every Zinder
and ztreamer server refuses the whole request. We haven't run it ourselves.

**What we don't know.** How Zaino answers a range that ends above its newest block: we haven't
tested it. If you run one and want a wallet pointed at it, tell us.

## 11. Before NU9: what an app that sends memos can do now

**Where it stands.** On January 1, 2027 NU9 had no activation height, for testnet or mainnet
([deployment draft](https://github.com/zcash/zips/pull/1629)); its developers aim for January
2027. It is planned to replace the shielded pool's proofs with post-quantum ones (Hinoki).
librustzcash's `main` didn't name NU9 that day (`0e9b034`). A prototype lives in
[zakura-core/common](https://github.com/zakura-core/common) and
[zakura-core/wallet-libraries](https://github.com/zakura-core/wallet-libraries). Everything
below is read from drafts and prototype code that change daily. We have run none of it, and
none of the numbers is decided.

**1. Say "update the app" instead of "something went wrong".**
- **What happens at an upgrade the library doesn't know.** Before every sync the Swift SDK asks
  its server for `GetLightdInfo` and compares the server's consensus branch ID with the one its
  own library works out for the server's height (`ValidateServerAction`). When they differ it
  throws `compactBlockProcessorWrongConsensusBranchId(expected, found)` and the sync stops.
  Every wallet on the SDK that hasn't been updated lands there at activation. An app that shows
  the SDK's error then tells people nothing they can act on.
- **The number that came back tells two causes apart.** A branch ID the app's library has never
  heard of means that the network has moved on and the app is too old. One it knows, from an
  earlier upgrade, means that the server's node missed an upgrade. Build 13 says "Update Zignal
  to keep chatting" for the first and "The server is out of date" for the second (`RulesTrouble`
  in [`WalletEngine.swift`](../ios/Zignal/Zignal/Core/WalletEngine.swift)).
- **Limits.** It is the server's word: a faulty or dishonest server can send any number. So the
  update message also names another server as something to try, and the app deletes and
  changes nothing because of it. The list of known IDs is a copy of the library's (`BranchId`
  in `zcash_protocol`'s `consensus.rs`) and needs the new ID with every library update.
  Otherwise a later build would take a server that is one upgrade behind for a newer network.
- **Not built: a warning ahead of time.** `GetLightdInfo` also has `upgradeName` and
  `upgradeHeight` (note 7). Once a height is announced, an app could say days earlier that it
  will need an update. On December 31 none of our six default servers named an upgrade.

**2. What a message would cost.**
- **The draft.** Every JoinSplit output carries exactly 1,690 bytes of opaque payload, used or
  not, change and padding outputs included
  ([zcash/zips#1605](https://github.com/zcash/zips/pull/1605), read at `c7b9c86`). For that it
  adds 4 logical actions per output to the ZIP 317 fee, so 8 for the smallest payment (2
  inputs, 2 outputs). The JoinSplit's own cost is not in that draft.
- **The prototype.** `fees.rs` (in `crates/zcash_primitives/src/transaction/v7/pq_shielded/` of
  zakura-core/common, read at `2b8f971`) calls its numbers "Regtest relay estimates": 160
  logical actions for a 2×2 payment, 200 for a 5×5, and 120 plus 180 per JoinSplit for the
  one-time move of a wallet's notes to its new key (a key switch), quoted at 400 zatoshis per
  action. Its comment gives the reason: 500 bytes per action, with proofs measured at about
  71 kB (2×2) and 78 kB (5×5). So the proof is most of the fee, and the payloads are 8 of the
  160 actions.

  | | Today | Prototype's quote (400 per action) | If the rate stays 1,000 per action |
  |---|---|---|---|
  | A short Zignal message | 2 actions, 2,000 zatoshis | 160 actions, 64,000 | 160,000 |
  | Messages from 0.01 ZEC | 500 | about 15 | about 6 |

- **What follows for a memo protocol.** The fee counts JoinSplits, not memos or bytes: text that
  fits in one payment costs the same whether it is short or long. In the prototype wallet a
  payment gives the recipient one note per JoinSplit, with the memo on it (`pay` in
  `librustzcash/zcash_client_backend/src/pq_shielded.rs` of zakura-core/wallet-libraries, read
  at `59192a8`). A message that takes several memos today (a chat's first message in Zignal
  takes five, note 6) has no second output to put the next memo on, short of another JoinSplit
  at 160 each.
- **The payloads are not spare room.** A 2×2 carries 3,380 payload bytes, and consensus leaves
  their content to wallets ("Wallet protocols determine its meaning"); nodes may set no
  condition on it. But the draft's own example fills each payload: a compact ML-KEM-1024
  ciphertext in 1,658 bytes, for post-quantum encryption of that output's note, and a 32-byte
  tag that helps the recipient find the payment. An output that carries those has no byte left
  for message data, and one that carried message data instead would go without them. So for an
  app like ours the choice is between Zcash's own post-quantum protection of the memo and a
  cheaper long message, unless a wallet standard finds room for both. We haven't chosen. The
  prototype wallet has this since its 0.3.0-alpha.1 of December 31, as an experiment: notes to
  a "hybrid" address are encrypted under both an ECDH and an ML-KEM-1024 secret, memo included
  (`docs/hybrid-delivery.md` there). In
  [issue 757](https://github.com/zakura-core/wallet-libraries/issues/757) we asked whether an
  app can set the payload at all.

**3. A message that carries no ZEC.** Zignal sends a message as a payment of zero with a memo
(`PaymentRequest.memos` in
[`WalletSupport.swift`](../ios/Zignal/Zignal/Core/WalletSupport.swift)). The prototype wallet
refuses a payment that isn't more than zero (`paid <= least` in `pay`), and its own zero-value
outputs are filler, sent to an address nobody has the keys of. If that stays, every message
has to carry 1 zatoshi, which leaves the recipient a note per message. That is the other
question in issue 757.

**4. Retiring an old version of a memo protocol, without a server.** Zignal's chats from before
build 8 use X25519 with ML-KEM-768; newer ones use P-521 with ML-KEM-1024, and the two can't
read each other. Build 13 gives the old ones a last day (`OlderChats` in `WalletSupport.swift`):
- **One date, on the chain's time.** The date is a constant in the app, compared with the block
  time (checked against the block's height, note 2) and not with the phone's clock. So both
  sides of a chat stop on the same day. Once it has passed, the app keeps that, so it also
  holds before the next sync.
- **It is the sending app's rule, not the protocol's.** A build from before 13 doesn't know the
  date, so a contact who hasn't updated can still write, and build 13 still shows what arrives.
  A hard stop would mean dropping those messages. We chose a message that is read under the
  older protection over one that is lost.
- **Nothing is encrypted again.** Past messages keep the protection they were sent with; a new
  invite starts a new chat, and linking the two only marks the old one read-only.

**5. An address that asks for this protection is 1,613 bytes.** In that experiment a hybrid
address carries its ML-KEM-1024 key inline (1,568 bytes), so its receiver is 1,613 bytes, against
43 for an Ironwood address today. For an app that shows an address in a QR code, that is the
number to plan for. A Zignal invite is 1,870 bytes; with such an address it would pass what one
QR code can hold (2,953 bytes). The document calls the format experimental and the address type
provisional, so we build nothing on it yet. Zignal's message text has its own ML-KEM-1024 layer
inside the memo either way (README, "Protocol at a glance").

**What we don't know.** The final fee, and whether the JoinSplit's base cost will be in a ZIP.
Whether a payment of zero will be possible. What a wallet standard will put in the payloads,
and whether an app can set them. How long
a proof takes on an iPhone, and how much memory it needs. What scanning with two kinds of keys
costs. Whether librustzcash has NU9 before activation. (Zakura's announcement of December 29 is
reported to give 529 ms for a payment proof on an iPhone 16e; we haven't measured it.) If you know any of these, tell us.
