# Changelog

Every change since the Zecathon submission, newest first. Since build 8, a docs commit adds
the entries for each release; before that, each fix added its entry in its own commit. For a
shorter list in plain words, see [docs/WHATS-NEW.md](docs/WHATS-NEW.md).

- The tag `zecathon-final` (October 28, 2026) is the submission, exactly as submitted.
- `nu7` (tag `zecathon-nu7`) is the submission plus only the SDK update for NU7.
- Work happens on `dev`. `main` holds releases: tested versions of `dev`, each with a tag.
  The first, `private-testing-1`, starts private testing: Zignal is no longer part of the
  Zecathon.
- There are no version numbers yet, so each entry names its commits. Dates are the commit
  dates as git records them.

## 2027-01-01

### Docs, after build 13
- **Release:** the tag `private-testing-13` is on `d9f6553` (TestFlight build 13).
- **Notes for Zcash developers, note 11 (new):** what an app that sends memos can do before NU9.
  How to tell "the app is too old" from "the server is too old" when the SDK stops a sync over
  the consensus branch ID; what the drafts and the prototype's fee code would make a message
  cost, and why; what the 1,690 payload bytes of every output are for, and what an address
  that uses them would do to an invite; that the prototype wallet refuses a payment of zero; and how build 13 retires an old version of a memo protocol
  without a server.
- **Note 10:** the ZODL SDK's issue for the request above the newest block, and which of its two
  synchronizers has it.
- **Review of build 13:** an outside review of `d9f6553` found nothing rated above low and
  confirmed both fixes of `ccec564`. Its one item is the two advisories in the SDK's Tor
  library, which have no compatible fix yet. The README says so, and adds what the review left
  out: a server that serves a whole fake chain could bring the older chats' last day forward.
- **README:** NU9 as of January 1, 2027 (the cost at the prototype's numbers, the open questions and
  where we asked them); "Dates to know"; the review fix in "What's new".

## 2026-12-31

### Added
- **Chats from before build 8 have a last day: February 8, 2027.** They use X25519 with
  ML-KEM-768; every chat since build 8 uses P-521 with ML-KEM-1024. The chat list and the
  suggestion above the message field name the date. After it (midnight UTC, on the chain's time
  checked against the block's height, not the phone's clock) the message field gives way to an
  offer of a new invite. What arrives is still shown, and the chat can still be linked to a
  new one or deleted, with or without telling the contact. Messages that weren't sent can't be
  sent again in it. (`2680a3a`)
- **"Update Zignal to keep chatting".** The SDK stops a sync when the server's number for the
  network's rules (the consensus branch ID) isn't the one it expects, and the app said only
  "Something went wrong". Now a number this version doesn't know means that Zignal needs an
  update, and the chat list, the wallet row and each chat say so. A number it does know means
  that the server missed the last upgrade; the wallet row says that and to choose another.
  Nothing is deleted or changed because of it. (`2680a3a`)
- **A notice below iOS 26:** the keys Zignal keeps on the phone are sealed by P-256 alone there,
  and Zignal will need iOS 26 or later before the end of 2027. "Not now" puts it off for 30
  days. iOS 17 and later still work. (`2680a3a`)

### Fixed, from an outside review of build 12
- **A message sent again never counts as sent because of a server's words.** When a server
  refuses it, Zignal asks for the transaction by ID. If that question failed too, the word
  "already" in the refusal was enough to show the message as sent, though it can also mean a
  spent note. Now only the server's answer counts; otherwise the message shows as not sent, and
  sending it again uses the same transaction and the same fee. (`ccec564`)
- **`curve25519-dalek` 4.1.4** in the core, the Swift bindings and `tools/tx-shape`, for
  RUSTSEC-2026-0620. The fault is in code that only x86-64 processors run, so iPhones never had
  it. Every change from 4.1.3 was read; outside that code only tests, comments and compiler
  settings differ. (`ccec564`)

### Checked
- 221 app tests and 2 UI tests. On an iPhone, with debug-only launch arguments: the update
  message, the older chats before and after their last day, and the iOS notice; all gone
  without them.

## 2026-12-30

### Docs, after build 12
- **Notes for Zcash developers, note 10:** the ZODL SDK (9.2.0 and `main`) also asks for blocks
  above the newest one, not only ECC's 4.0.0; a link to a shared test for light servers that now
  has this case.
- **README:** what is known about NU9; the advisory check of December 30, against all four lock
  files, with the same findings; the Tor fixes are in build 11 and later.

### Changed
- **Blocks are never asked for above the newest one.** The SDK copy asks for blocks in streams
  of up to 300 and did not end the last one at the newest block, so every sync ended with a
  request for up to 300 blocks that don't exist yet. lightwalletd sends what it has and fails
  after it, which the SDK never reads. ztreamer and Zinder refuse the whole range (gRPC code
  `OUT_OF_RANGE`), so with them the sync never finished. The stream now ends at the last block
  of the range (`BlockStreamEnd` in `BlockDownloader.swift`). (`b9e6119`)
- **A server that is a block behind gets a few seconds.** A strict server also refuses the
  range when it really doesn't have the newest block yet. Each of the SDK's three retries now
  waits 5 seconds first, and if that isn't enough the wallet row says "The server is behind"
  instead of "Can't reach the server". It goes by the code, not by the server's words. (`b9e6119`)
- **A send that a server refuses over Tor says so.** The error arrives wrapped in others, so the
  app said only "Something went wrong". It now says that the server couldn't be reached over
  Tor and that nothing was sent another way. (The commit before these docs.)
- **Swift packages:** 14 of the 21 pinned packages move to their newest version: swift-nio
  2.106.1, swift-nio-ssl 2.39.1, swift-nio-http2 1.47.0, swift-nio-extras 1.35.6,
  swift-nio-transport-services 1.28.1, swift-crypto 5.4.0, swift-certificates 1.23.1,
  swift-asn1 1.8.1, swift-collections 1.7.8, swift-http-types 1.9.0,
  swift-http-structured-headers 1.7.1, swift-log 1.18.0, swift-protobuf 1.44.0 and swift-system
  1.9.1. None is added. No published advisory asked for it. Each new version was read for what
  it changes in the manifest and scanned for text aimed at AI tools and for hidden characters.
  SQLite.swift stays at 0.16.0, and grpc-swift on 1.x, which the SDK is written for. (`d86686a`)

### Added
- **The app says when Zcash's private payments look paused.** In an emergency freeze of the
  shielded pool, blocks keep coming, so "Network paused" would not show. When an hour of
  scanned blocks (144) holds no Ironwood action, the wallet row says "Private pool paused", and
  the chat list and each chat say what that means. It reads the wallet's own database; nothing
  is asked of the server. (`dec7c29`)
- **A chat from before build 8 suggests a new invite,** above the message field, for the
  encryption new chats have. "Not now" puts it off for 7 days. The chat keeps working either
  way. (`dec7c29`)
- **Notes for Zcash developers:** note 9 has the change-splitting fix and its price; note 10 is
  new, on light servers other than lightwalletd.

### Checked
- 216 app tests and 2 UI tests; the 5 tests of `tools/tx-shape` with the changed setting.
- On an iPhone: messages both ways with Tor off and on, sent through one default server and
  received through another. The same with a public ztreamer server. With a public Zinder
  server, both ways with Tor off; with Tor on, that server refused the connection. Neither
  finished a sync before the change above. The frozen-pool message and the suggestion of a new
  invite, previewed with debug-only launch arguments, and gone without them.
- The advisory list against all four lock files on December 30, and on December 29 that no
  version in them was withdrawn.

## 2026-12-29

### Changed
- **A message's transaction no longer shows a large balance.** The SDK copy asked the wallet
  library to split change into up to four notes of 0.1 ZEC or more, so a message from a wallet
  with more than 0.2 ZEC in one or a few notes had up to three extra actions. Change is now
  always one note (`SplitPolicy::single_output()` in `zip317_helper`). `tools/tx-shape` checks
  it on whole transactions: the same short message is 2 actions from one note of 0.2, 0.25,
  0.35, 0.5 or 5 ZEC; ten notes of 0.000012 ZEC still take 5, because they have to be combined.
  The price: after a message paid from a single note, the next waits until the change has
  confirmed. Prepare still makes several notes, on request. (`b49bfab`)
- **"Transaction not found" over Tor goes by the server's code.** The SDK's Tor path knew a
  missing transaction only by the words lightwalletd uses. It now goes by the gRPC code
  (`NOT_FOUND`), as the direct path does. (`b49bfab`)
- **A message sent again counts as sent only if the server has it.** After a refusal, Zignal
  asks the server for the transaction by ID, instead of looking for the word "already" in the
  refusal. (`dec7c29`)

## 2026-12-28

### Added
- **The app says when the Zcash network looks paused.** A wallet that had read every block said
  "Up to date" even when no block had come for hours, and then looked broken. When the newest
  scanned block is 30 minutes old by the phone's date and the server, asked again, has nothing
  newer, the wallet row says "Network paused", the chat list says what that means and what to
  do, and each chat says that a message sent now waits. Nothing is held back because of it. The
  server is asked only when the newest block is old, at most once a minute, and over Tor when
  Tor is on. (`7d7cd64`)
- **A server that can't be reached is said in plain words,** in place of "Something went wrong.
  Please try again.": the wallet row says "Can't reach the server", and small print under it
  says that chats and ZEC are safe, that Zignal keeps trying, and what to do if it lasts. Tor's
  own words stay. (`7d7cd64` `5bf2710`)
- **A test on whole message transactions,** `tools/tx-shape`: it builds and proves them with the
  app's wallet library and compares what anyone can read. Texts up to 362 bytes make the same
  transaction, and postage doesn't show. It also found a gap: with more than 0.2 ZEC in one or a
  few notes, the library splits the change, so a message has up to 3 more actions (not changed
  in build 11). See note 9 of the notes for Zcash developers. The app itself doesn't use this
  code.

### Changed
- **README:** a table of who can see what at each step; what's new shows the newest eight, and
  the whole list moved to `docs/WHATS-NEW.md`; the wallet and Tor library versions; the
  advisories left, checked again on December 27 and now naming the core's; NU9; what was
  tested. The notes for Zcash developers: the current Arti and how to build with it. The core's
  README says "no independent audit" instead of "no outside review", which had stopped being
  true. The Python reference no longer speaks of the hackathon.

### Checked
- 208 app tests and 2 UI tests. On an iPhone: the network-paused message, previewed with a
  debug-only launch argument, and a message sent while it showed; Airplane Mode on and off,
  after which the wallet caught up by itself.
- The advisory list against all three lock files, and that no version in them was withdrawn.

## 2026-12-25

### Changed
- **The wallet library moves to librustzcash 0.26 and Tor to arti 0.49.** `zcash_client_backend`
  0.26.0 has the NU8 and fee changes that Zignal carried as backports. The librustzcash crates
  still come from Zignal's public copy, now for upstream's own updates to Arti 0.49 and SQLite,
  which are merged there but in no release yet
  ([zcash/librustzcash#3246](https://github.com/zcash/librustzcash/issues/3246)). They fix the
  Tor advisories the README listed, one of them rated high (TROVE-2026-047), and
  RUSTSEC-2026-0459 in SQLite. `serde_json`, `url`, `form_urlencoded` and `rustix` get their
  security fixes. (`9d23ee7`)
- **What you may notice:** each wallet's database is upgraded once, at the first start, and an
  older build can't open it afterwards. While a wallet is three or more blocks behind, its ZEC
  shows as confirming until it has caught up. (`9d23ee7`)

### Fixed
From an outside review of `851cd17` (build 10), all in `50de063`:
- **Postage received counts only notes that each pay for a message of their own.** Many tiny
  notes could show as several messages when none could be sent.
- **Sending a failed first message again checks its postage.** If the wallet can't cover it any
  more and still keep about 10 messages' worth, the app asks whether to send it without.
- A wallet that holds nothing but postage counts as ready to chat, because postage arrives
  split already.

### Checked
- Every new package version: its fingerprint against the registry, its build scripts and its
  text; most of them file by file against their public source (`ZIGNAL-PATCHES.md` has the
  numbers). Upstream's own tests for 13 crates (2,670), and 399 wallet files written by the
  version before, upgraded with the same balances, notes and memos.
- 204 app tests and 2 UI tests. On an iPhone, installed over build 10: the same balances and
  chats in both profiles; messages both ways with one profile on Tor and the other not; Delete
  and inform contact, a new invite and postage.

## 2026-12-23

### Added
- **Postage for a new contact.** Whoever scans or pastes an invite can add a little ZEC to the
  chat's first message, so the new contact can answer without buying any first: about 10, 25
  or 50 messages' worth (0.0002, 0.0005 or 0.001 ZEC). It is off until turned on, names the
  amount and asks once more, and is offered only for someone who isn't a contact yet; never
  when a chat is started over or linked, and never for the demo contact. With it on, 25 is
  picked if your wallet keeps at least 25 messages' worth for itself, otherwise 10; a wallet
  that can't keep 10 isn't offered it. The ZEC sits on the first message's own five memo
  outputs in equal parts, so the fee and the number of actions normally don't change.
  The wallet layer checks again: only a first message, at most 0.01 ZEC, refused rather than
  trimmed. The contact's chat shows "Postage from" the name they gave you, counted from what
  arrived and not from anything the message says. No message can ask for postage. (`0519392`)
- **A code that asks for ZEC is refused with a warning.** A payment request, or an invite with
  anything added to it, scanned or pasted on the Add contact screen: "This code asks for ZEC.
  A Zignal invite never asks for ZEC." (`0519392`)

### Fixed
- **A chat's first message isn't sent again once its invite has ended.** The contact's phone
  has erased the invite's keys by then, so the fee, and any postage, would have paid for a
  message nobody can read. (`0519392`)
- Two texts still showed the earlier fee: a first message's fee, and what a few hundred
  messages cost. (`0519392`)
- **Every question before something that can't be undone shows a Cancel button.** iOS 26
  and later left it out of the boxes that ask before sending postage, starting a chat over,
  deleting a chat and linking an older one; only a tap outside the box cancelled. They are
  alerts now, with the same words. (`851cd17`)

### Changed
- **README and PRIVACY:** the new fee, postage and who can see it, what the wallet databases
  can show in a copy taken before the panic PIN is used, what was tested, and the development
  log. (`8573942`)
- **Out-of-date docs corrected after the release** (`private-testing-10`, `851cd17`). README:
  the number of app tests; memo outputs carry no ZEC except postage; how much text one memo
  holds in build 8; the librustzcash branch in use; what old screenshots show that has since
  changed; 20-second blocks; build 7 in the development log. Notes for Zcash developers: the
  current fee and how Zignal moved to it, a first message's 6 actions, 20-second blocks, the
  second robustness test, which the `zkw-core` README now lists too.

### Checked
- 201 app tests and 2 UI tests. On an iPhone: postage for 10 messages sent over Tor to
  a profile with Tor off, which answered; no postage offered for another invite from
  the same contact; a code that asks for ZEC refused.
- Against the wallet library in use: the fee is the same with and without postage, and the
  five amounts pay for exactly 10, 25 or 50 one-memo messages.

## 2026-12-22

### Changed
- **The standard fee: 1,000 zatoshis per action (ZIP 2009).** It has been the network's
  standard since mainnet block 3,590,000 (November 19); Zignal still paid 5,000, which also
  set its transactions apart from updated wallets. A one-memo message now costs 0.00002 ZEC
  and a new chat's first message about 0.00006. The vendored SDK's 14 librustzcash crates
  move to commit `2dd93ebf` of Zignal's public copy: the NU8 commit plus three fee changes
  backported from upstream (see `ZIGNAL-PATCHES.md`). (`1bfafe5`)

### Fixed
From an outside review of `e9ca2cd` (build 9), all in `19f0e28`:
- **A contact could make its own chat stop working.** In a build 8 chat, made-up answers to
  the post-quantum renewal could pile up until later messages in that chat could no longer be
  read, and the saved chat grew. It took a contact with an open chat and a paid transaction
  per try, and exposed no message, key or ZEC. An answer now counts only once the whole
  renewal key has left this phone, and at most 16 renewal secrets wait on each side. A chat
  that already collected more still opens. Compatible with builds 8 and 9.
- **A chat's first message must be a text.** Any other kind is refused.
- **The post-quantum seal recovers from a leftover copy.** A post-quantum copy that nothing
  can open no longer keeps the phone on the P-256 seal. It is removed only after the older
  copy has opened.
- The reader of an invite's name skips memos the core can't read, and "Tap to send again"
  checks the contact's address before anything else.

### Added
- A robustness test for the build 8 protocol (`zkw-core/tests/fuzz_v04.rs`): changed and
  random memos, invites and saved chats, 200,000 rounds without a panic. (`19f0e28`)

### Checked
- 93 core tests, 8 bridge tests, and the Python model with the same rules. 191 app tests and
  2 UI tests. On an iPhone: a one-memo message lowered the balance by 0.00002 ZEC, and
  messages went both ways between two profiles.

## 2026-12-20

### Added
- **Post-quantum seal on the phone (iOS 26 and later).** The PIN vault and the device key are
  sealed by two Secure Enclave keys, P-256 and ML-KEM-1024 (CryptoKit's
  `SecureEnclave.MLKEM1024`), with the same access rule as before (only while the phone is
  unlocked, this device only, no Face ID prompt). Format 2: an ephemeral P-256 key and an
  ML-KEM-1024 ciphertext per write; both shared secrets go through HKDF-SHA512 into one
  AES-GCM key, so breaking either key alone opens nothing. New Keychain items
  (`pqSealKey`, `pqSealedVault`, `pqSealedFileKey`). (`de7e5b1`)
- **Network > This phone** shows the seal in use: post-quantum, or P-256 with the reason.
  (`de7e5b1`)

### Changed
- **Phones that already have Zignal move at the next unlock** on iOS 26 and later. Each item
  is written under the new seal, read back and opened before the older copy is deleted; the
  P-256-only key is deleted once nothing is sealed under it. If the new seal can't be made,
  the phone keeps the P-256 seal and tries again at the next read. iOS 17 to 25 keep the
  P-256 seal. (`de7e5b1`)
- **Invite screens:** they now say only one of you needs to scan, and that if both do, the
  unused chat is erased after 7 days. The old text said both scanning breaks the chat, which
  build 8 fixed. (`de7e5b1`)
- **README:** what was tested for build 9, the development log through `de7e5b1`, and a note
  on the `p521` and `ecdsa` advisories below.

### Checked
- 188 app tests and 2 UI tests. On the Simulator and on an iPhone with iOS 26 or later,
  installed over build 8: both profiles moved to the post-quantum seal and opened, also after
  a restart of the phone; a wrong PIN was refused; messages went both ways. Unlocking took
  about 0.07 seconds from PIN to open profile.
- All six default light servers on NU8 (branch `42e13092`) at height 3,697,189.
- RUSTSEC-2026-0662 (`p521` 0.14.0) and RUSTSEC-2026-0675 (`ecdsa` 0.17.0), signing that
  can leak private keys: not affected. Zignal's own code pins `p521` 0.14.1, the fixed
  version, with only its `ecdh` feature. The Tor library in the vendored SDK lists `p521`
  0.13.3 and `ecdsa` 0.16.9, both older than the affected versions.

## 2026-12-17

### Added
- **Build 8 protocol (v0.4) for every new chat.** P-521 with ML-KEM-1024 (FIPS 203's largest
  size), HKDF and HMAC with SHA-512, memo version 3. The invite carries the inviter's P-521
  identity key, a P-521 key and an ML-KEM-1024 key made for that invite only, 32 random bytes
  and its expiry; the keys are erased once the invite is used or its 7 days end. The first
  message's keys come from three P-521 exchanges, the ML-KEM-1024 secret and the invite's
  random bytes, salted with a SHA-512 hash of the whole invite and first message, so a
  changed invite or first message can't start a chat. No signatures. After the first
  message, a P-521 Double Ratchet with header encryption, plus a post-quantum renewal: new
  ML-KEM-1024 keys and answers travel in pieces in the memos' spare space, both ways, and
  each completed exchange is mixed into the ratchet. Keys for skipped messages are erased
  after 14 days of chain time. The safety number is computed over the whole handshake, so
  each chat has its own. A build 8 invite is 1,870 bytes (about 2,500 characters as text);
  a chat's first message takes 5 memos. Built in `zkw-core/src/v04/` against a new Python
  model, `zkw-ref/zkw/v04.py`, with shared test vectors, end-to-end, saved-state and
  mutation tests (88 core tests in all). Not reviewed by anyone outside the project yet; the
  `p521` and `ml-kem` libraries say they have never been independently audited.
  (`7166f67`)
- **One profile holds chats of both protocols** (`zkw-core/src/both.rs`). Chats made before
  build 8 keep working on v0.3; memos are routed by their version byte. Saved state moves to
  version 2 and reads version 1, so every chat comes through the update (checked on state
  saved by the build 7 core). v0.3 now uses `ml-kem` 0.3.8 too, because two versions of the
  library can't be in one build; its bytes on the wire don't change. (`7166f67`)
- **Delete chat.** Contact info > Delete chat offers Delete (erases the chat and its keys from
  this phone and sends nothing) and Delete and inform contact (first sends one memo that
  ends the chat on the contact's phone, which then shows "ended by contact" and offers only
  Delete). If that memo doesn't go out, the chat is still deleted here and the app says the
  contact wasn't told. The demo contact can be deleted and started again. (`2215a93`)
- **Linking an old chat.** Once a build 8 chat with the same person exists, Contact info >
  Same person as an older chat links the old one to it. The old chat becomes read-only, with
  a link to the newer chat, and the new chat takes the old name. (`2215a93`)

### Changed
- **The app speaks v0.4.** Every new invite is a build 8 invite, valid for 7 days of the
  chain's time; a phone stops accepting one an hour before it runs out. An invite made by a
  version before build 8 is recognised and refused with a message to ask for a new one;
  invites you made before updating still start chats. If both people scan each other's
  invite, both chats work and the unused one is erased after 7 days (before, this broke
  the chat on both phones). The bridge (`zkw-ffi`) gains calls for deleting, ending, linking
  and reading chats and invites; the cold-contact, receipt and reaction calls, which the app
  never used, are gone. Swift bindings regenerated. Version text `zkw v0.4`. (`2215a93`)
- **"Verified in person"** replaces the plain verified mark, and is kept per chat: a new chat
  with the same person starts unverified, because it has its own safety number. (`2215a93`)
- **Hourly clean-up on the chain's time:** expired build 8 invites, unused second chats and
  old skipped-message keys are erased while the app is open and the chain's time is
  trusted. (`2215a93`)
- **NU8 is live.** It activated at mainnet block 3,685,000 on December 17, 2026. Tested
  after activation on an iPhone: syncing, and messages sent and received. The README, the
  notes for Zcash developers and `ZIGNAL-PATCHES.md` say so.

### Checked
- 88 core tests, 8 bridge tests (network cut), 176 app tests and 2 UI tests. On one iPhone
  after NU8: a build 8 chat started by pasting an invite and by scanning its QR code from
  another phone's screen, 5 memos for the first message and 1 for a reply, linking an old
  chat, Delete, and Delete and inform contact.
- ML-KEM-1024 rejects a ciphertext changed in any one of its 1,568 bytes (the class of bug
  in CVE-2026-10097, where one library compared only 1,536 of them).

## 2026-12-15

### Fixed
- **A light server without the current shielded pool's data is refused again.** Past NU6.3
  the wallet finds its payments by scanning Ironwood data, and the SDK refuses a server that
  serves none, because such a server would let the wallet sync and silently find nothing.
  The check ran only while the chain was on NU6.3's own branch ID, so it had been off since
  NU7 (November 6). It now runs from the NU6.3 activation height on
  (`ValidateServerAction`). It costs one small request at the start of each sync, over Tor
  when Tor is on. (`cb38171`)
- **"Tap to send again" on a later day writes the message again.** A message's memos carry
  a tag made from the UTC day they were written on, and the contact's phone reads a message
  only if it is mined the day before, on, or the day after that day. Sent again later than
  that, the saved memos were paid for, shown as delivered here, and never read there (known
  since the November reviews, and in the README's known limits until now). When no copy of
  a message can be mined any more and the UTC day is no longer the one its memos were made
  on, the text is now encrypted again as a new message with the new day's tag before it goes
  out. The day comes from the chain's time, as for every message
  (`SendAgain.needsNewMessage`, `ChatMessage.taggedAt`, `ProfileSession.retry`). On the same
  day the saved memos go out again and the chat's keys don't move. A chat's first message
  has no day in its tag and always goes out as it is. Nothing changes in the protocol, the
  Rust core or what a memo looks like: the contact's phone sees a later message and keeps
  the unused key of the first try, as it does for any message that never arrives. The
  wallet still sends its own unexpired transaction again first, so a message is paid for
  once. 2 new app tests and 1 new reference test, with two real inboxes: the saved memos
  aren't read two days on, the text encrypted again is, and the chat carries on. (`81f7654`)

### Changed
- **Ready for the NU8 network upgrade.** NU8 activates at mainnet block 3,685,000 (expected
  on December 17, 2026; on testnet since December 11). The wallet library at librustzcash
  commit `9a3ffd33` knows no NU8: from that block on, the SDK's server check would stop
  syncing and transactions would carry the wrong branch ID. Upstream added NU8 to
  librustzcash's `main` branch only, so the 14 librustzcash crates now come from commit
  `3ac18fdb` of Zignal's public copy, https://github.com/Zkignal/librustzcash (branch
  `zignal/nu8-on-zcb-0.25.0`): commit `9a3ffd33` plus three backports from upstream (the
  upgrade with branch ID 0x42E13092, the Testnet height and the Mainnet height) and a notice
  file. In the SDK copy only `Cargo.toml`, `Cargo.lock` and one line of `rust/src/lib.rs`
  change for this; no crate version and no other package changes. Not in it: version 7
  transactions (the library builds version 6, which NU8 keeps valid) and the rule that
  refuses new Sapling deposits. Checked: librustzcash's own tests for `zcash_protocol` (58)
  and `zcash_primitives` (67), the 14 crates compiled with this library's features, the
  library built for the iPhone and the Simulator, 169 app tests and 2 UI tests, and sending,
  receiving and syncing on an iPhone before the upgrade. It has not yet synced past a live
  NU8 activation. Details in `vendor/zcash-swift-wallet-sdk/ZIGNAL-PATCHES.md`. (`cb38171`)
- **Every message shows its date, how many memos it took and its status.** The line under a
  message gives the time for today, the day and time for an earlier day and the full date
  for an earlier year; the memo count, now for received messages too (read from the memo's
  header; messages received before this change show none); and the status: sending, sent,
  delivered, "sent, waiting for a first reply" or received. A message that wasn't sent, or
  is being checked, shows its date and memo count above "Not sent. Tap to send again."
  (`MessageCaption`, `ZkwMemo.parts`). 4 new tests (169 app tests). (`81f7654`)
- **A name typed for an invite is saved as it is typed,** not only when the keyboard or the
  screen closes: an invite can be answered while its screen is still open, and the chat
  then opens under the name on screen. (`81f7654`)

### Documentation
- **Docs brought up to date for the release.** README: the release tags (`private-testing-1`
  to `-7`), a row for the Tor library and the commits of the newest rows in "What's new",
  the development log, and 20-second blocks (ZIP 223), which are still a draft and not part
  of NU8: the known limits and the roadmap no longer call them NU7.1. Notes for Zcash
  developers: note 7 is rewritten as "Getting ready for a network upgrade: what NU8 took"
  (where the upgrade landed in librustzcash, Zignal's public backport, and a server check in
  the Swift SDK that was tied to one upgrade's branch ID and so stopped at the next one),
  and note 6 says where ZIP 223 stands. The entries of December 15 now name their commits.

## 2026-12-09

### Changed
- **The Tor library moves from arti 0.43 to 0.44.** With 0.43, Tor could fail to build a
  circuit when the Tor network's consensus lacked one line, and Zignal then said it couldn't
  reach the server over Tor (developer note 3). Only `Cargo.toml` and `Cargo.lock` of the SDK
  copy change: the 14 librustzcash crates come from librustzcash commit `9a3ffd33`, which is
  the `zcash_client_backend` 0.25.0 release plus the one commit that raises Arti. `equihash`
  goes back from 0.3.1 to 0.3.0 with that pin; nothing in the library calls the function
  0.3.1 fixed. `pin-project-lite` moves to 0.2.19, since every 0.2.x version from 0.2.7 to
  0.2.18 has been yanked. Checked: the lock file against librustzcash's, package by package;
  the pinned crates' files against the released crates; 163 app tests and 2 UI tests; and on
  an iPhone with Tor on: sending, receiving, syncing after a lock, and Tor switched off and
  on again. Details in `vendor/zcash-swift-wallet-sdk/ZIGNAL-PATCHES.md`. (`aca4ec2`)

### Security
- **arti 0.44 is not the current Tor.** It is Arti 2.5.0 (June 30, 2026), the newest
  librustzcash builds with. Arti 2.7.0, 2.8.0 and 2.9.0 fixed security issues since, one of
  them rated high by the Tor Project. Zignal gets those fixes when librustzcash moves. The
  README's Security notes ("Tor library version") say what they are and what they mean with
  Tor on. (`aca4ec2`)
- **RustSec advisories checked again (December 9, 2026).** New on the list: three in
  `serde_json` 1.0.151, published December 6; Zignal doesn't use the calls that parse JSON
  from outside. `pin-project-lite` is off the list. (`aca4ec2`)

### Documentation
- Developer note 3 says our build is on arti 0.44 now, and has a new point on how far that
  is behind current Arti. README: "When Tor can't connect", "Tor library version", the
  advisory list and the roadmap. (`aca4ec2`)

## 2026-12-05

### Documentation
- **Correction to developer note 6: NU7.1's default expiry.** ZIP 223 says wallets should
  raise the default expiry from 120 to 150 blocks once 20-second blocks activate, which keeps
  it at 50 minutes. The note said so at first (`1c75271`); the next change (`c92af5c`) wrongly
  replaced that with "ZIP 223 doesn't set the default expiry". The note gives the ZIP's rule
  again and says it was wrong for a time. Nothing in the app changes: it reads each
  transaction's own expiry height. (`f8ee3d7`)

## 2026-12-03

### Changed
- **A typed block height is checked against 20-second blocks.** When a wallet is restored
  from a block height, a height the chain can't have reached yet is refused. That bound now
  counts blocks at 20 seconds, the spacing NU7.1 (ZIP 223, voted on December 1) brings, so a
  real height is never refused once blocks come faster (`WalletStart.likelyTip`). 1 new test
  (163 app tests). (`1c75271`)

### Fixed
- **"Tap to send again" can't pay twice after a long pause.** A sent message now counts as
  expired only once the wallet has scanned past the block its transaction expires at
  (`TransactionExpiry`), not by the network's newest block. After the app had been closed
  for about 50 minutes or more, the newest block was past the expiry before the wallet had
  read the block the message was mined in: it showed as not sent, and sending it again paid
  for it twice. "Tap to send again" also sends nothing while the wallet holds a copy that
  may still be mined and hasn't caught up with the network, when a copy is mined already, or
  when the wallet can't be read; it says it is checking whether the message already went out
  (`SendAgain`). Nothing runs in the background: the checks happen while the app is open. 2
  new tests. (`1c75271`)

### Added
- **Name a contact as the chat starts.** On the Add contact screen an optional Name field
  sits above the first message. On the invite screen, "Who is this invite for?" keeps a name
  for that invite: when its first message arrives, the chat opens under that name instead of
  "New contact". The phone finds the invite from the message itself: a chat's first message
  has always started with its invite's ID (`ZkwMemo.inviteID`, `InviteCode.inviteID`), so
  nothing in an invite or a message changes, and an older version on the other phone works
  as before. Names stay in the profile's encrypted file and are never sent. One typed for an
  invite that nobody answers is dropped after 21 days of chain time, the longest an invite
  can work, and at most 20 wait at a time (`InviteNames`). A transaction with two first
  parts for one message, which only someone holding two of your invites could make, names
  nobody: the chat opens as "New contact". 6 new tests. (`1c75271`)
- **A robustness test for the Rust core.** `zkw-core/tests/fuzz_receive.rs` feeds mutated
  and random memos and invites into the core and fails if anything panics, printing what
  went in. A panic in the app's bridge would leave the core unusable until the app restarts,
  and the same memo would stop it again after the restart. Until now only the Python
  reference had been fuzzed. No extra crates; `cargo test` runs 10,000 rounds,
  `ZKW_FUZZ_ROUNDS=200000 cargo test --release --test fuzz_receive` a longer run. The core
  robustness test also changes only a few bytes in a real memo's body in a fifth of its
  rounds, so they reach decryption and the handshake. (`1c75271`)

### Documentation
- **Notes for Zcash developers, note 6: network-wide ceilings.** The shielded budget per
  block (ZIP 218, and ZIP 223 once it activates), what it allows for memo messages, the
  default expiry and how to tell a transaction has expired, and what the fee shows while
  wallets move to ZIP 2009's fee. (`1c75271`)
- **A shorter, plainer README, and notes 7 and 8 for Zcash developers.** The README leads
  with what Zignal is (a messaging app, not a wallet), lists recent changes in a short table
  and leaves the full list to this file, and has a new roadmap: post-quantum protection for
  every message comes next, and asking another project for its relay is gone (Zignal relies
  on Tor, not on relays run by others). Security notes add NU7.1, `curve25519-dalek` and the
  yanked `pin-project-lite`; the test device model is no longer named. The developer notes
  add getting ready for NU7.1 and fuzzing a memo protocol. Note 6's sentence on NU7.1's
  default expiry was replaced with a wrong one, corrected in a later entry. (`c92af5c`)

## 2026-11-26

### Security
- **The phone's date no longer decides anything.** Making an invite, rotating prekeys (which
  drops old ones) and giving up on a transaction that couldn't be read used to wait until
  the phone's clock agreed with the server's block time. They now wait only while that block
  time is more than a day away from what its height says (`ChainClock.reading`,
  `HeightClock`), and sending uses the height-checked time too. A phone with a wrong date no
  longer pauses invites, and a phone wrong the same way as the server no longer hides a
  lying server. The chat list's two warnings become one; Debug builds can show it with the
  launch argument `-ZignalDebugServerTimesOff YES`. (`b650f2d`)
- **A block the height clock can't date gives no time.** Below its oldest anchor (June 2026,
  older than Zignal) the clock had nothing to compare with and took the light server's block
  time as it came, counted as matching; so did a time without a height. A server could set
  the clock unchecked there, and a new wallet starts at the height its first server reports.
  There is now no time at all for such a block (`HeightClock.reading`): sending and making
  an invite wait as they do while the wallet catches up, and a transaction mined there is
  never read. Heights above 32 bits, which no chain has, are refused before any arithmetic
  (`HeightClock.maxHeight`). From two outside reviews. (`b650f2d`)
- **The light server's words are shown short, plain and as its own.** When the server
  refuses a transaction, its message was shown as it came. It is now one line of plain
  ASCII, at most 120 characters, in quotation marks after "The light server didn't accept
  the message. Its answer:" (`ServerText`). (`b650f2d`)
- **A contact's address is fully checked before every send.** The address a contact sends
  with their first message was checked by its characters only; an invite's has been fully
  checked since `72ba91f`. `ContactAddress` now checks it before a message's keys move and
  again where the transaction is made. From an outside review. (`b650f2d`)
- **New profiles don't stamp their first prekeys with the phone's date.** They are stamped 0
  and replaced at the first chain time that matches its height, before any invite is made
  from them. (`b650f2d`)
- **A lost first-launch setting no longer deletes the profiles.** The clean-up of what an
  earlier install left in the Keychain ran whenever one setting read as unset, and removed
  the vault and both profile files. It now runs only when there is no profile file
  (`ProfileStore.hasProfileFiles`). 2 tests rewritten and 4 new (153 app tests). (`b650f2d`)

### Fixed
- **A request that can't get through Tor says so.** With Tor on, the SDK never makes a
  failed request directly instead; it raises an error, which the app showed as "Something
  went wrong. Please try again." It now says "Zignal couldn't reach the server over Tor.
  Nothing was sent or fetched another way. Try again in a few minutes, or choose another
  server under Network.", on a failed send and on the wallet's status line (`TorTrouble`).
  One known cause is reported in the Tor library this SDK copy uses (Arti 0.43; note 3 of
  `docs/NOTES-FOR-ZCASH-DEVELOPERS.md`). (`6853f15`)
- **Save on the Reminder screen runs once and changes nothing without permission.** Save
  could be tapped again while the first save was still running, and with notifications
  turned off for Zignal it cleared the daily reminder before saying so. Save is now off
  while a save runs, and whatever needs permission is set before anything is cleared. From
  an outside review. 1 new test (154 app tests). (`6853f15`)

### Documentation
- **Notes for Zcash developers** (`docs/NOTES-FOR-ZCASH-DEVELOPERS.md`): what building
  Zignal showed about the light-wallet stack. How crowded shielded blocks are, measured on
  mainnet (for cover fetches); how a light server sets block times and where a new wallet
  starts, and the height clock that checks it; what Tor covers in the Swift SDK and what it
  doesn't, and a Tor library version to check; SDK 3.0.0 after NU7, and where upstream work
  continues; binary data in memos. The README's repository table lists `docs/`. (`615f969`)
- **The Logging note counts the crowd meter's lines.** The README said Debug builds print
  two kinds of lines to Xcode's console; with the crowd meter there are three. From an
  outside review. (`b650f2d`)

## 2026-11-25

### Security
- **A light server can no longer move the time messages are read at.** Block times come from
  the light server, and the core reads each message, and clears its 30-day replay records,
  by that time. Zignal now checks every block time against a clock worked out from block
  height alone (`HeightClock`: checkpoints the SDK ships and the block spacing each network
  upgrade sets; no phone clock, no network). A time more than a day off is replaced by the
  height's, the message is read as usual, and the chat list says the server's times don't
  match the chain. A test fails when an SDK update ships a newer checkpoint, so the clock's
  anchor moves with it. From an outside review. (`72ba91f`)
- **An invite's address is fully checked before a chat starts.** Besides its characters, the
  SDK now decodes it: a mainnet Unified Address with the right checksum and an Orchard
  receiver (`ContactAddress`). A damaged address is refused on the Add contact screen
  instead of failing at the first send after the contact was saved. (`72ba91f`)

### Fixed
- **Starting the demo chat puts its keys back when the save fails** (a full disk), as
  sending and accepting an invite already did. (`72ba91f`)

### Added
- **Network settings before "Find my funds".** A profile whose saved data wasn't on the
  phone can choose its server and the Tor setting before its wallet's first sync. 5 new
  tests (149 app tests). (`72ba91f`)
- **"Remind me in": a reminder after a length of time you pick.** The Reminder screen has a
  second part next to the daily reminder: a countdown set with two wheels (hours and
  minutes, from 1 minute to 23 hours 59 minutes) that fires once, or again every time that
  much time passes until it's turned off. Same words ("Zignal: Open to check"), silent, no
  badge; kept only by iOS, the same for both profiles. A running countdown keeps going when
  the screen is saved unchanged. PRIVACY.md says so (effective date moved). 4 new tests (144
  app tests). (`d7e1793`)
- **New-message marks and an optional daily reminder.** A message that arrives while its
  chat isn't on screen is marked new on the chat list (a dot; VoiceOver reads the count)
  until the chat is opened; the mark is saved with the profile. A daily reminder can be
  turned on from the chat list: a notification the iPhone makes at the time you pick, always
  "Zignal: Open to check", silent, never saying whether anything arrived. No push service
  and no server; Zignal still checks nothing while it's locked. The time is kept only by
  iOS, not in Zignal's files, and is the same for both profiles; unlocking clears a shown
  reminder. PRIVACY.md lists the notification permission, and its effective date moves to
  this day. 6 new tests (140 app tests). (`6c01d4d`)
- **A crowd meter for cover fetches (Debug builds only).** The SDK prints to Xcode's
  console, for each batch of synced blocks, how many transactions carry Ironwood, Orchard
  or Sapling parts and how many Ironwood actions they have, and the size of each
  transaction the wallet fetches: no transaction IDs, addresses or block heights; nothing
  stored or sent. Release and TestFlight builds don't contain it. Its numbers size the
  planned cover fetches (roadmap). The SDK change is in
  `vendor/zcash-swift-wallet-sdk/ZIGNAL-PATCHES.md`. (`faac4b8`)

### Documentation
- **The wallet's live feed of new transactions is named.** PRIVACY.md (effective date
  moved), the README, SECURITY.md and the Network screen say that this feed (the mempool
  stream, the same for every wallet) connects directly even with Tor on and stays open while
  the app is unlocked. It lets a message show up within seconds; routing it over Tor comes
  with syncing over Tor. (`72ba91f`)
- **Advisories brought up to date:** `url` 2.5.8 (RUSTSEC-2026-0592) in the SDK's lock and
  `paste` 1.0.15 in `zkw-ffi`'s are listed; ZIGNAL-PATCHES.md no longer says Tor is off by
  default. `zkw-ffi/build-ios.sh` builds with `--locked`, for iOS 17.0, and checks the
  library's minimum iOS, as the SDK's build script does. (`72ba91f`)

## 2026-11-23

### Fixed
- **The camera turns off as soon as an invite is read.** On the Add contact screen, an invite
  that is scanned or pasted now stops the camera and takes the scanner out there and then,
  before the first message is typed; it stayed on, with its green dot, until the screen
  closed. A wrong or used invite leaves the camera on to scan again. 1 new test. (`147335f`)

### Documentation
- **What the light server learns, said plainly.** PRIVACY.md and the README now say that the
  server learns which transactions the wallet reads, because the wallet fetches each one by
  its ID, with Tor on or off; what Tor, a VPN and your own server change; and that hiding it
  is on the roadmap. The privacy policy's effective date moves to this day. (`51c8a45`)

## 2026-11-22

### Documentation
- README, CHANGELOG and SECURITY.md: Zignal is no longer part of the Zecathon (its
  submission stays at the tag `zecathon-final`) and is in private testing on TestFlight, with
  internal testers invited by the developer. `main` holds the first release, tagged
  `private-testing-1`. (`e94d312`)
- PRIVACY.md, the privacy policy: what the app, the demo website and TestFlight collect, and
  what they don't. Linked from the README; the demo website has the same text. Tagged
  `private-testing-2` on `main`. (`b6b3f73`)

## 2026-11-21

### Security
- **Tor is on for new profiles.** New setups and restores, a profile whose saved data isn't
  on the phone, and Restore defaults in the network settings now start with Tor on: the
  server sees a Tor exit instead of the phone's IP address when messages are sent and
  fetched. Blocks, tree states and subtree roots still download directly. Tor was off by
  default before, and a profile saved nothing about it until its settings were changed, so a
  profile made before keeps the setting it had (Tor off unless it was turned on); it can be
  turned on under Network. New profiles now save their network settings. 2 new tests, 2
  changed. (`c1ef831`)
- **Clean-up that can't be undone waits until the chain's time and the phone's clock
  agree.** Since November 19 the app's clock is the time in the newest block the wallet has
  scanned, and block times come from the light server. A server reporting times 22 or more
  days ahead (wrong, or lying) made the weekly prekey rotation drop every prekey already
  handed out, which ends all unused invites, and made the app give up at once on a
  transaction it couldn't read yet. Both steps now run only while the chain's time and the
  phone's clock are within a day of each other, and so does making an invite, which rotates
  prekeys first. When they aren't, nothing is dropped, a new invite says why it can't be
  made, and the chat list says that the phone's date and the network's time don't match.
  Messages still go out on the chain's time, so the notice says they may not arrive. If both
  clocks are wrong the same way, clean-up runs as before. Found by a November 20 review.
  2 new tests. (`331e76a`)
- **Zignal's copy is cleared at the next unlock after a trip to the Home Screen.** In an
  iPhone test on November 19, an invite copied in one profile could still be pasted in the
  other after going to the Home Screen and unlocking with the other PIN. An iPhone test on
  November 21 found why: while Zignal is in the background, the iPhone changes the
  pasteboard's change count by itself (up by 2 on every trip), and the unlock took that for
  something copied since and left Zignal's copy. The Lock button and the next unlock now
  clear the pasteboard whenever Zignal's last copy may still be there, within its 60
  seconds, whatever the count says. So something copied elsewhere within those seconds is
  cleared too. Going to the background still keeps the copy, so it can be pasted into
  another app. 2 tests changed. (`331e76a`)
- **Every unlock takes at least 0.75 seconds from the accepted PIN to the profile showing.**
  Opening a profile takes longer the more it holds, and a panic unlock saves the profile
  files once more, so the time an unlock took could hint at which profile opened or that a
  wipe ran. The minimum covers both as long as opening stays under it. That hasn't been
  measured on an iPhone with a large profile yet; Debug builds print the time. From a
  November 18 review. (`331e76a`)

### Fixed
- **A chat's first messages say "sent, waiting for a first reply", not "delivered".**
  "Delivered" means the transaction is in a block. While nothing from the contact has been
  read in a chat, that doesn't show their phone could read it: an invite that was used
  before, both people scanning each other's invite, and an invite from a profile restored
  since all look the same from this phone. After the first reply, messages say "delivered"
  as before. From a November 18 review. 1 new test. (`331e76a`)
- **A profile whose file isn't on the phone asks when its wallet was created.** A profile's
  file holds its wallet's date, and phone backups never hold that file, so after a backup was
  restored a profile opened empty and its wallet started at the chain tip: its funds looked
  gone. The profile still opens empty (chats can't come back), and above the wallet it asks
  for the wallet's block height or the date it was created; the wallet starts once one is
  given (or neither: October 1, 2026) and looks for its funds from there. Found by a
  November 18 review. 2 new tests. (`4679be2`)
- **A restore with nothing entered starts at October 1, 2026, not today.** A restore that kept
  the screen's date scanned from the day before and didn't show funds received earlier. No
  wallet made in Zignal is older than October 2026; an earlier date can still be picked.
  1 new test. (`4679be2`)
- **A message or a chat start that couldn't be saved leaves the chat as it was.** The chat's
  keys moved on before the save, so when saving failed (a full disk, say) the next message
  went out on keys the contact didn't expect, or, after "Start over", on a chat the contact
  never got, until the app locked. The chat is now put back the way it was. Found by two
  November 18 reviews. 1 new test. (`4679be2`)

### Added
- **A profile that came back without its chats says how to reach contacts again.** A
  recovery phrase brings back the wallet and the identity, not chats, and contacts' phones
  keep sending on the old chats: their messages show "delivered" there and can't be read
  here. Until the profile has a contact, its chat list now says that one of the two has to
  scan a new invite from the other (a contact who scans is asked to start the chat over).
  From a restore test on November 20. (`331e76a`)
- **Restore from a block height or a date.** The restore screen and the question above take a
  block height, a date picked on a wheel, or both; with both, scanning starts from the earlier
  one. A height must be a whole number from 419,200 (Sapling) up and not past the chain's
  end; the wallet starts one block before it, so funds in that very block are found. The
  restore screen says in red that restoring isn't advised: Zignal is meant to start with new
  profiles, and the panic PIN can't erase a copy of the words kept in another app. Both
  screens say in red that only funds from that point on show. 2 new tests. (`4679be2`)
- **Restore the real profile, the decoy, or both.** The restore screen asks which messenger
  profile to bring back: PIN 1 (the unlock PIN, the real profile), PIN 2 (the duress PIN, the
  decoy), or both, each from its own 24 words. A profile that isn't restored starts new; the
  same phrase for both is refused. Before, a phrase always became the real profile and the
  decoy always started new. Chats don't come back. 2 new tests. (`4679be2`)

### Repository
- **License: AGPL-3.0-only from this commit.** Zignal's own code (everything except
  `vendor/`) was under the MIT license or the Apache License 2.0. `LICENSE` now holds the GNU
  Affero General Public License, version 3; `LICENSE-MIT` and `LICENSE-APACHE` are removed,
  and the two Rust crates' `license` fields say `AGPL-3.0-only`. Whoever shares Zignal's
  code, changed or not, must pass on their source under the same license. Versions already
  published (the tags `zecathon-final` and `zecathon-nu7`, the `nu7` branch, and all commits
  up to `1341797`) stay under MIT or Apache-2.0. The SDK in `vendor/` keeps its MIT license.
  No code changes. (`5bb6e53`)

### Documentation
- README: screenshots of the restore screen (which profile comes back, a block height or a
  date), of a restored profile's notice on its chat list, and of the warning before a chat
  starts over, as the contact sees it. Only their pixels: no EXIF, colour profile or other
  hidden data, and no status bar. (`605c99a`)
- README, CHANGELOG, SECURITY.md and the SDK's `ZIGNAL-PATCHES.md` no longer depend on the
  branch they are read on: the Zecathon submission is named by its tag (`zecathon-final`),
  `main` is described as holding tagged releases of `dev`, the README's "This branch
  (`dev`)" section is now "Since the Zecathon submission", and the SDK's five later changes
  are headed "after the Zecathon submission" instead of "`dev` only". The License section,
  the license entry and its row in the README name earlier versions by tag and commit. Also
  in the README: the light server as the source of the chain's time; a contact who restored
  their profile; the SDK's five changes since the submission, not four (the fifth reads the
  newest scanned block's time); tests through November 20; `basic-toml` and `bincode` 1.3.3
  in `zkw-ffi` marked unmaintained; what Debug builds print; the camera staying on after a
  scan until the Add contact screen closes, and turning off camera access when not scanning;
  and the commits of the license change and the restore changes. (`331e76a`)
- README, from the November 18 reviews: what a restored phone backup brings back; an edited
  copy of a used invite isn't recognized as used; a server may link a wallet's syncs by where
  each one resumes; about 106 guesses a day with the wrong-PIN wait, not 100; the primitives'
  crates are no longer all called audited; the tests need an iOS 27 Simulator or iPhone;
  `bincode` and `paste` in the SDK are marked unmaintained; the test list. A comment in the
  privacy manifest no longer names a script that isn't in the repository. (`4679be2`)

## 2026-11-19

### Security
- **Copies expire after 60 seconds, the next unlock can find Zignal's copy after the app
  was ended, and invites and addresses can be shared without the pasteboard.** Copies expired
  after 5 minutes. The mark that tells the next unlock which pasteboard item is Zignal's own
  lived only in memory, so if the app was ended in the background (by iOS or by swiping it
  away) the next unlock, with any PIN, left the copy there for the other profile to paste.
  The mark is now also kept in the Keychain (this device only): the pasteboard's change count
  and the expiry time, never the text, removed at the next unlock or lock. **Known gap:** in
  an iPhone test on November 19, the next unlock still left the copy after a trip to the Home
  Screen (the cause isn't known yet); the Lock button removes it, and iOS removes it after 60
  seconds. Share invite and Share address send an invite or an address straight to the app
  picked, without the pasteboard; the share sheet has no Copy. Found by two November 18
  reviews. 3 new tests. (`1341797`)

### Fixed
- **Messages and invites run on the chain's clock, not the phone's date.** The sending
  phone picked each message's daily conversation tag from its own clock, while the contact
  reads it at its block time, so a phone whose date was 2 or more days off sent messages
  nobody could read, shown as delivered; prekeys (and so invites) were stamped with the
  phone's date too, so one open with the date weeks ahead could stop every invite already
  handed out. Messages, invites, prekey rotation and retries now use the time of the newest
  block the wallet has scanned; until the wallet has nearly caught up with the network,
  sending and making an invite wait ("still catching up"). A prekey stamped more than a day
  ahead is replaced. The Zcash SDK gets `latestScannedBlock()` to read that time from the
  wallet database. Found by a November 18 review. 3 new app tests, 1 new core test. (`319bc3e`)

### Documentation
- README: `dev`'s tests through November 18, the day of the fee change at block
  3,590,000 (November 19), the dependency advisories as of November 17 (`chrono` and
  `humantime` unmaintained), and the app icon's commit. (`64880e5`)

## 2026-11-18

### Added
- **An app icon:** two hands forming a Z around a globe, white on black, 1024 x 1024
  with only its pixels (no EXIF, colour profile or other hidden data). TestFlight and
  the App Store need one. (`e40bd43`)

### Documentation
- README: TestFlight under Try it (private testing by invitation first); post-quantum
  protection for every message moved up the roadmap. (`e40bd43`)

## 2026-11-17

### Security
- **Unlocking no longer earns wrong-PIN tries back.** Every successful unlock, with any of
  the three PINs, reset the wrong-PIN count, so someone who knew the duress PIN could keep
  guessing, unlocking the decoy between tries, and never reach the wait. Every PIN is still
  counted before it's checked; one that opens a profile now takes back only its own count.
  The count starts over after 2 hours with no wrong PIN, on the boot clock (a restart starts
  the 2 hours over); the lock screen says so under the countdown. 5 wrong PINs are free, then
  the wait doubles from 30 seconds to 1 hour as before. A counter that can't be read counts as
  no free tries left, instead of starting over with all of them.
  Found by Zignal's own pressure test (round 4). 4 new tests. (`e62efe0`)
- **What Zignal copied leaves the pasteboard at lock and unlock.** Copied message text,
  invites and addresses stayed on the pasteboard after the app locked, until they expired
  after five minutes, so they could be pasted into the other profile or read by any app; the
  decoy even showed "Invite found" for an invite copied in the real profile. The Lock
  button and every unlock now remove Zignal's copy, unless something else was copied since.
  Going to the background keeps it, so an invite can still be pasted into another app.
  Found by a November 15 review. 1 new test. (`3f731ac`)

### Fixed
- **A send check that's taking long says so.** After a lock, an interrupted send shows
  "Checking whether it went out…" until the wallet has caught up with the network; with no
  server reachable, that never ended and looked stuck. After a minute it now says that the
  wallet hasn't caught up yet and that Zignal keeps trying. Found by the same review. 1 new
  test. (`3f731ac`)
- **The first message's fee text** says about 0.00025 ZEC (its four memos and the change
  make five actions), not 0.0002. (`3f731ac`)

### Documentation
- README: the wrong-PIN tries, the test list and the roadmap. (`e62efe0`)
- README: three screenshots of the invite screens: only one of you scans, an invite works
  once, and a used invite refused. (`8a8fac4`)
- README: the browser demo under Try it. (`3f731ac`)
- README: the network fee change at block 3,590,000; what the pasteboard keeps; that a server
  may link Tor fetches to a sync by timing; Zebra's built-in wallet server; what a chat's
  first message shows to a viewing key; that an unused invite's ID doesn't expire; a message
  sent again days later; the test list and the roadmap. A code comment on where the profile
  key comes from. (`3f731ac`)
- README: a screenshot of the warning before a chat starts over. (`96bc7ea`)

## 2026-11-15

### Security
- **The recovery phrase screen treats the panic PIN as a wrong PIN.** The panic PIN opens the
  decoy too, so on that screen it showed the decoy's recovery phrase without wiping anything:
  someone holding the duress PIN could find the panic PIN there, safely, and then avoid it on
  the lock screen. Found by Zignal's own pressure test. 1 new test. (`e7bd418`)

### Fixed
- **A restore starts scanning at the beginning of the day before the date picked.** The date
  kept the time of day the restore screen was opened at, and the SDK starts from the newest
  checkpoint before that moment, so a checkpoint made later on the picked day could have
  skipped the wallet's first transactions. It matters now that the SDK has a recent
  checkpoint. At most a day more to scan. 2 new tests. (`5e795ee`)
- **An invite used before is refused.** An invite works only once: the inviter's phone
  refuses a second start from it. Accepting it again replaced the chat on this phone with one
  the contact never got, so neither side could read the other any more, and neither phone
  showed it. It happened in testing. Each accepted invite's fingerprint (SHA-256) is kept in
  the profile's sealed data. (`e7bd418`)
- **A new invite from an existing contact asks first** ("Start over") and says what it does.
  If the contact's first message has already arrived, scanning their invite asks first too.
  5 new tests. (`e7bd418`)

### Changed
- **Default servers from three operators:** zec.rocks (`zec.rocks`, `na.zec.rocks`,
  `eu.zec.rocks`), Stardust (`us.zec.stardust.rest`, `eu.zec.stardust.rest`) and Cake Wallet
  (`zec-node.cakewallet.com`). `lwd1` and `lwd2.zcash-infra.com` no longer exist and are
  gone from the list. Only the first server is used, and it's still `zec.rocks`, so nothing
  changes for a profile that keeps the defaults; Restore defaults brings the new list. 1 new
  test. (`5e795ee`)
- **The invite screens say that only one person scans.** If both people scan each other's
  invite before either phone has read the other's first message, the chat breaks on both
  phones; a fix needs the next invite format. (`e7bd418`)

### Added
- **A recent mainnet checkpoint** in the SDK: block 3,565,000 (November 12, 2026, after NU7),
  with the Ironwood tree, fetched from two separate operators and matched field by field. A
  wallet restored with a date of November 14, 2026 or later scans from it instead of from
  block 3,390,000. 1 new test checks the app ships it. (`5e795ee`)

### Documentation
- README, from an outside review of `775e08d`: what a leaked viewing key still shows (each
  memo's short header: that Zignal is in use, a day's messages grouped by chat, how long each
  one is, when a chat started), and choosing the three PINs several digits apart. (`5e795ee`)
- README, brought in line with the code: a successful unlock resets the wrong-PIN count; a
  panic unlock saves the profile files once more than other unlocks before the decoy shows
  (the 2026-11-12 entry said it takes as long as any other); files written back after a wipe
  are deleted at a later unlock; an older install keeps using its unsealed vault, with no
  notice, while the Secure Enclave seal can't be made. (`5e795ee`)
- README and `ZIGNAL-PATCHES.md`: the RustSec advisories published after November 4
  (`libsqlite3-sys`, RUSTSEC-2026-0459; `rustix`, RUSTSEC-2026-0486). README: the tests up
  to November 14, and build commands that each run in their own folder. This changelog says
  that its dates are the commit dates as git records them. (`5e795ee`)
- README: the default servers, the SDK's four changes on `dev`, the test list, and the roadmap
  entry for faster restores. (`5e795ee`)
- README: starting a chat (only one person scans), the panic PIN on the recovery phrase
  screen, the test list. (`e7bd418`)

## 2026-11-14

### Security
- **The Rust core's build keeps the build machine out of the library.** Rust records source
  paths for error messages, and on a Mac they include the builder's account name, which would
  end up in the app. `zkw-ffi/build-ios.sh` now removes them and stops if the library still
  contains the home folder or account name, as the SDK's build already did. (`f8b3881`)

### Added
- **A privacy manifest** (`PrivacyInfo.xcprivacy`), which Apple requires before an upload: the
  app tracks no one, collects no data, and uses its own settings (`UserDefaults`), the
  dates of its own files, and the free storage space (`statfs`, used by libraries linked
  into the app).
  1 new test checks the app ships it. (`f8b3881`)

### Documentation
- README: TestFlight isn't public yet; private testing comes first, then a public link. (`f8b3881`)

## 2026-11-12

### Security
- **A panic unlock takes as long as any other.** Finishing a silent wipe (waiting up to 15
  seconds for a wallet that is still stopping, then deleting the wiped profile's files) ran
  before the decoy appeared, so a panic unlock, or a duress unlock that finished an
  interrupted wipe, could be told apart by its delay. The clean-up now runs once the decoy is
  on screen, holding only the decoy's wallet alias and file name. Found by an outside review. (`775e08d`)
- **Finishing a wipe renames nothing.** The wiped profile's file was replaced by filler under
  a new name, which two listings of the app's files could show. It's now overwritten under its
  own name, as every save rewrites every file. Found by an outside review. 2 tests updated. (`775e08d`)
- **A wipe counts as finished only after two clean unlocks.** One look at the wallet folder
  could miss a wallet that wrote its files late; the decoy's sealed data now counts unlocks in a
  row that find nothing left. Hidden system names in the wallet folder don't count as leftovers.
  1 new test. (`775e08d`)
- **The wallet no longer sends its transparent addresses.** On every sync the SDK asked the
  server about all of the wallet's transparent addresses (unspent outputs, and transactions
  involving them), directly even with Tor on: the same identifier of the wallet each time,
  across IP addresses, VPN exits and Tor. Zignal uses shielded addresses only; both queries are
  skipped in the vendored SDK (listed in `vendor/zcash-swift-wallet-sdk/ZIGNAL-PATCHES.md`).
  ZEC sent to one of the wallet's transparent addresses isn't shown (the app never gives one
  out). (`775e08d`)
- **Storing the vault is read back before an older copy is deleted**, as moving an older item
  already was. (`775e08d`)

### Documentation
- README: the network privacy section is corrected. With Tor on, syncing (blocks, tree states,
  subtree roots) still connects directly, and until now the wallet's transparent addresses were
  sent too. The duress and panic notes describe the clean-up after the decoy is on screen. (`775e08d`)

## 2026-11-11

### Security
- **Profile files are written in a random order.** Each save writes every profile file again,
  and each write makes a new file, so writing the saved profile's file first let file IDs show
  which profile was in use. 1 new test. (`487ba86`)
- **The recovery words appear only once the screen capture state is known.** The words and
  the restore field start hidden, and the capture watcher covers the whole recovery phrase
  screen, so a recording, mirroring or screen sharing that's already running can't catch the
  words in its first frame. (`487ba86`)
- **Changing the server or Tor can't restart a locked wallet.** A server switch validated the
  new server, then restarted the wallet, even if the profile had locked meanwhile, so a
  stopped wallet could sync again and write its files, including after a panic wipe had
  deleted them. The vendored SDK's `switchTo` no longer restarts a synchronizer the app has
  stopped (a patch listed in `vendor/zcash-swift-wallet-sdk/ZIGNAL-PATCHES.md`), the app stops
  the wallet again if it locked during the change, and a panic wipe waits for such a change
  like it waits for a wallet that is stopping. 1 new test. (`487ba86`)
- **Copying stays on this phone.** Message text and the wallet address could be selected, and
  the system's Copy put them on the general pasteboard: Universal Clipboard to other Apple
  devices, no expiry. Selection is off; a Copy action (touch and hold a message) uses the same
  local, 5-minute clipboard as invites. (`487ba86`)
- **A panic wipe that was cut short is finished the next time the decoy opens.** The panic
  PIN now records in the decoy profile's own sealed data that a wipe is under way, and clears
  the record only once the real profile's file and wallet files are confirmed gone. If the
  app is closed or the phone switched off before then, the next unlock of the decoy, with the
  duress or the panic PIN, finishes the wipe. Before, the real wallet's database stayed on the
  phone until the panic PIN was entered again. A wipe cut short also ends with the usual two
  profile files. 3 new tests. (`0d6a1fc`)
- **Every unlock stores the PIN vault again**, under a new seal, so its Keychain item changes
  on every unlock and its change date no longer marks a panic wipe. 1 new test. (`0d6a1fc`)
- **The Zcash SDK's one setting per wallet moves out of the app's preferences.** The SDK
  recorded the app version for which it last repaired a wallet's notes as
  `ud_fixWitnessesLastVersionCall_c_<alias>` in the app's preferences, which go into device
  backups and outlive the wallet's files, so they kept one entry for every wallet the app had
  opened. The record is now a file in the wallet's own folder, which isn't backed up and is
  deleted with the wallet. The app deletes the old entries each time it starts. The first time
  each wallet opens after the update, the SDK runs that repair once more. A patch to the
  vendored SDK, listed in `vendor/zcash-swift-wallet-sdk/ZIGNAL-PATCHES.md`. 1 new test. (`0d6a1fc`)
- **The PIN vault is sealed by the iPhone's Secure Enclave**, and so is the device key for
  the profile files. Both are stored in the Keychain encrypted to a P-256 key that never
  leaves the Secure Enclave (ECDH with a fresh ephemeral key, HKDF-SHA256, AES-GCM). A copy
  of the Keychain taken off the phone can't be opened, so the PINs can no longer be guessed
  offline from it. An existing install seals its vault the first time it opens after the
  update and its device key at the first unlock, without asking for a PIN; each old copy is
  deleted only after the sealed one has been read back and opened. Each setup makes a new
  key. Release builds refuse to set up without a Secure Enclave. New file
  `Core/DeviceSecrets.swift`; 10 new tests. (`adbf62f`)
- **The wrong-PIN wait no longer follows the clock.** It's measured on
  `CLOCK_MONOTONIC_RAW` (the clock behind Swift's `ContinuousClock`), which keeps counting
  while the phone sleeps and can't be set. Changing the date or time doesn't shorten the
  wait; a restart can start it over but never shortens it. A wait saved by an older version
  starts over once. 2 new tests. (`adbf62f`)

### Repository
- `.gitignore` also keeps out wallet database copies (`*.db`, `*.sqlite` and their journal
  files), logs and traces, key files (`*.key`, `*.pem`, `.env*`), phone screenshots, photos
  and recordings, and local tooling folders. No file in the repository matched these. (`487ba86`)

### Documentation
- New README section "Network privacy: Tor, a VPN or your own server": what the server sees
  with Tor off and on, a comparison with Zodl's Oblivious HTTP relay, and how to use a VPN
  (kill switch, choosing an audited no-logs provider, shared addresses, what a VPN doesn't
  do, and a VPN with Tor as the strongest setup today). The roadmap adds asking ZODL about its
  relay. The README also describes the smaller fixes above. (`487ba86`)
- The README describes how a wipe that was cut short is finished, the vault stored again on
  every unlock, and where the SDK's setting is kept. (`0d6a1fc`)
- The README's security notes describe the seal and the new wait, and what's still possible
  with code running inside Zignal on an unlocked phone. The known limitations about a copy of
  the Keychain and about the clock are gone. (`adbf62f`)

## 2026-11-09

### Security
- **Limits on what strangers can store.** Zignal's core keeps at most 32 contact requests and
  64 incomplete multi-memo messages, and drops the oldest first. Before, anyone with one of
  your addresses could add them without a limit for the price of a fee, and requests are saved
  with the profile. In `zkw-core` and the Python reference, with 2 new tests in each.
  (`3f28c77`)

### Documentation
- The README lists what the November reviews found and what's planned: the trace a panic
  wipe leaves in the wallet folder, how far a short PIN holds against a forensic copy of the
  vault, and the wrong-PIN wait that follows the clock. (`31280e6`)
- This changelog, and a security policy (`SECURITY.md`): how to report a vulnerability
  privately, what's in scope and the testing rules. The README links both, and its "Try it"
  dates and the Python reference's test count are brought up to date. (`9df2f92`)
- The README lists the hidden recovery words, the "Checking" label and the limits on stored
  state, the tests from November 1 to 7 and the Tor library version
  ([zcash/librustzcash#3246](https://github.com/zcash/librustzcash/issues/3246)), and it has
  two screenshots of the hidden recovery words. (`c6a9e82`)

## 2026-11-07

### Security
- **The recovery words are hidden while the screen is recorded, mirrored or shared**, on the
  recovery phrase screen and in the restore field, and a notice says why. iOS can't block
  screenshots, so a screenshot taken while the words show brings up a warning to delete it.
  (`d9ff597`)

### Fixed
- **"Checking whether it went out…"** replaces the red "Not sent" for the few seconds after
  unlocking while the wallet checks a send that a lock cut short. (`220eba7`)
- **"Tap to send again" sends the same transaction again** when the wallet still holds it,
  instead of building a new one. The Zcash SDK resends a failed send's transaction every few
  minutes on its own until it expires, so a new transaction could be paid for twice.
  (`96668c4`)
- **Sending and receiving are more robust.** A new contact's second message is no longer lost
  when it arrives before their first. A send cut short by a lock shows "sent" while its
  transaction waits to be mined, instead of "Not sent". A double tap on "Tap to send again"
  can't send a message twice. (`3a78a62`)

### Changed
- **Add funds says received ZEC can be spent in about 4 minutes:** NU7's 25-second blocks
  make the 10 confirmations take about 4 minutes instead of 12. (`8c6a7f8`)

### Documentation
- The README says what `dev` changes compared with the submission, with the branches, the
  changes and their reasons. (`fe61388`)

## 2026-11-04

### Security
- **Security updates in the SDK's Rust dependencies**, all patch releases: `zstd` 0.13.4,
  `zstd-safe` 7.4.0, `zstd-sys` 2.1.2, `tokio` 1.53.3 and `event-listener` 5.4.2. They fix
  RUSTSEC-2026-0391, -0398, -0403, -0410, -0386 and -0221. Two advisories remain, through the
  Tor client (arti 0.43), with no compatible fix yet: RUSTSEC-2023-0071 (`rsa`) and
  RUSTSEC-2026-0387 (`crypto-bigint`). (`a10e69c`, merged in `d90ffdd`)

### Changed
- The SDK's Rust library builds with no compiler warnings. (`a10e69c`)

## 2026-11-03

### Fixed
- **Interrupted sends are no longer shown as failed.** A message sent just before the app was
  locked shows "Not sent" at first. Once the wallet sees its transaction in a block, it turns
  "delivered" by itself, and "Tap to send again" checks this first. (`5c173ee`)

## 2026-11-01

### Security
- **Updated TLS libraries** for connections made from Rust (Tor): `rustls` 0.23.46,
  `rustls-webpki` 0.103.16, `webpki-roots` 1.0.11 and `h2` 0.4.20. They stop trusting the
  eight compromised eMudhra intermediate CAs disclosed on October 20, 2026, and fix RustSec
  advisories in `rustls` and `h2`. (`829ecb0`)

### Added
- **NU7 support.** The SDK's Rust library (`libzcashlc`) is built from source on
  librustzcash's NU7 releases (`zcash_protocol` 0.11, `zcash_client_backend` 0.25,
  `zcash_client_sqlite` 0.23, `orchard` 0.16). Before, it was ECC's prebuilt 3.0.0 binary,
  which has no NU7 mainnet height. (`829ecb0`, `f66c1c3`, merged in `2842276`)

### Changed
- **Smaller SDK:** EIP-681 payment links and the pool migration, which Zignal doesn't use,
  are left out of the library (about 13,000 lines). Stubs keep the same C declarations, so
  the Swift code is unchanged. (`829ecb0`)
- **The build keeps the builder out of the library.** File paths from the build machine are
  removed, and the build stops if any remain. The library targets iOS 17.0, the app's
  minimum. (`f66c1c3`)

## 2026-10-29

### Changed
- **Prepare** (formerly "Prepare for chatting") splits your balance only when it helps. It
  waits while recent messages' change confirms instead of splitting again, and the button
  shows Ready, Confirming or Prepare, with one line saying why. (`04cd9fd`, `cde5a42`)
