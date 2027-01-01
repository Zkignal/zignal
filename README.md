# Zignal

Private messaging on Zcash: end-to-end encrypted messages carried inside shielded
transactions.

Two iPhones exchange a single-use QR invite. From then on, every message is a shielded
transaction on Zcash mainnet. There is no Zignal server, no account and no phone number.

Zignal is a messaging app, not a wallet. Its balance pays the network fee for each message
and, if you choose, a little postage for a new contact. We don't advise using it as a wallet.

On top of Zcash's own memo encryption, Zignal adds a post-quantum hybrid handshake and a
Double Ratchet. Chats started from build 8 on use P-521 with ML-KEM-1024 and keep mixing fresh
ML-KEM-1024 secrets into the ratchet as the chat goes on. A leaked wallet viewing key reveals
neither past messages nor who sent them, only some metadata (see
[Security notes](#security-notes-and-known-limitations)).

> **Status:** experimental and not audited. In private testing on TestFlight, with testers
> invited by the developer. It runs on Zcash mainnet with real ZEC, so use small amounts.
> Zignal started at the Zecathon (October 2026); the submission is kept as the tag
> `zecathon-final`.

**Privacy:** [PRIVACY.md](PRIVACY.md) says what the app, the demo website and TestFlight
collect, and what they don't.

## What's new

The newest changes. [docs/WHATS-NEW.md](docs/WHATS-NEW.md) keeps the whole list, and
[CHANGELOG.md](CHANGELOG.md) has every change in detail, with its commits.

| Date | Change |
|---|---|
| Dec 31 | **A refused message never shows as sent because of a server's words.** From an outside review of build 12, which found nothing rated above low and two low findings. When a message is sent again and the server refuses it, Zignal asks the server for the transaction. If that question failed too, the word "already" in the refusal was enough to show the message as sent, though it can also mean a spent note. Now only the server's answer counts; otherwise the message shows as not sent, and sending it again costs no second fee. One encryption package moved to a version without a fault that iPhones never had. (`ccec564`) |
| Dec 31 | **Older chats get a last day, and Zignal says when it needs an update.** Chats from before build 8 become read-only after February 8, 2027: they stay on the phone, and a new invite moves you to the stronger encryption. If the Zcash network moves to rules this version doesn't know, the chat list says "Update Zignal to keep chatting" instead of "Something went wrong"; a server that missed the last upgrade is named as the one that is out of date. An iPhone below iOS 26 is told that Zignal will need iOS 26 before the end of 2027. (`2680a3a`) |
| Dec 30 | **A message no longer shows that the wallet holds a lot.** With more than 0.2 ZEC in one or a few notes, a message's transaction had up to three extra actions, which anyone can count. Change now comes back as one note, so a short message has 2 actions with 0.01 ZEC in the wallet or with 5. To send several messages in a row from one note, tap Prepare once. (`b49bfab`) |
| Dec 30 | **Zignal works with newer light server software.** At the end of every sync, the wallet library asked for blocks that don't exist yet. lightwalletd, which Zignal's default servers run, lets that pass; two newer programs, ztreamer and Zinder, refuse it, so the wallet never got up to date with them. It now asks only for blocks that exist. Over Tor, a transaction the server doesn't know is recognised by the server's code, not by its wording, and when a server turns Tor away, the message says so. (`b49bfab` `dec7c29` `b9e6119`) |
| Dec 30 | **Zignal says when private payments look frozen, and suggests a new invite in older chats.** When an hour of blocks holds no private payment at all, the wallet row says "Private pool paused", and each chat says that a message sent now probably won't go out. A chat from before build 8 suggests a new invite above the message field, for the stronger encryption; "Not now" puts it off for 7 days. 14 of the 21 Swift packages moved to their newest versions. (`dec7c29` `d86686a`) |
| Dec 28 | **Zignal says when the network looks paused, or its server can't be reached.** When no new block has come for 30 minutes, the wallet row says "Network paused" instead of "Up to date", and the chat list says what that means. When the server can't be reached, the row says so in a few words, with what to do in small print. Messages can still be sent during a pause: they wait. (`7d7cd64` `5bf2710`) |
| Dec 25 | **Fixes from an outside review of build 10.** Postage received counts only what can pay for a message. Sending a failed first message again checks that the wallet still covers its postage, and otherwise asks whether to send it without. (`50de063`) |
| Dec 25 | **A current Tor library, and the wallet library on librustzcash 0.26.** Tor moves from arti 0.44 to 0.49, which fixes the security issues this README listed for the older version. Each wallet's database is upgraded once, at the first start. While the wallet is a few blocks behind, its ZEC shows as confirming until it has caught up. (`9d23ee7`) |

| Branch or tag | What it holds |
|---|---|
| `main` | Releases: tested versions of `dev`, each tagged (`private-testing-1` and on). |
| `dev` | Where work continues. |
| tag `zecathon-final` | The Zecathon submission (October 28, 2026), exactly as submitted. |
| `nu7` (tag `zecathon-nu7`) | The submission plus only the SDK update for NU7, tested on mainnet past activation. |

**Dates to know**

| When | What |
|---|---|
| February 8, 2027 | The last day to write in a chat from before build 8 (December 18, 2026). After it the chat is read-only; a new invite carries on with the stronger encryption. |
| NU9, no date yet | Zcash's next network upgrade; its developers aim for January 2027. Zignal needs an update before it activates. A version without it says "Update Zignal to keep chatting" and sends nothing. What is known is under [Security notes and known limitations](#security-notes-and-known-limitations) and in [note 11](docs/NOTES-FOR-ZCASH-DEVELOPERS.md#11-before-nu9-what-an-app-that-sends-memos-can-do-now). |
| Before the end of 2027 | Zignal will need iOS 26 or later, so that every phone has the post-quantum seal. |

**Tested** on iPhones and the Simulator on Zcash mainnet since November 1: wallets upgraded
from the Zecathon build, messages both ways with Tor on and off before and after NU7 and NU8,
interrupted sends (no second fee), restores of one or both profiles, and two profiles
messaging each other on one iPhone. Build 8, on one iPhone after NU8: a new chat started by
pasting an invite and by scanning its QR code from another phone's screen, messages both
ways, linking an old chat, Delete, and Delete and inform contact. Build 9, on the Simulator
and on an iPhone with iOS 26 or later, installed over build 8: both profiles open and show
the post-quantum seal, also after a restart of the phone; a wrong PIN is refused; chats and
messages carry on. The six default light servers checked after NU8 on December 20. Since
then, on an iPhone: a one-memo message lowers the balance by 0.00002 ZEC; a first message
with postage for 10 messages sent over Tor to another profile, and answered; no second offer of
postage to the same contact; a code that asks for ZEC refused. Build 11 (tag
`private-testing-11`), on an iPhone, installed over build 10: both wallets kept their
balances and chats; messages both ways, one profile on Tor and the other not; Delete and
inform contact, then a new invite and postage; the network-paused message, previewed with a
debug switch, and a message sent while it showed; Airplane Mode on and off. Build 12, on an
iPhone: messages both ways with Tor off and on, sent through one default server and received
through another; the same with a public ztreamer server, and with a public Zinder server with
Tor off (that server turned Tor away); the frozen-pool message and the suggestion of a new
invite, both previewed with a debug switch. Build 13 (tag `private-testing-13`), on an iPhone:
the update message, the older chats before and after their last day, and the notice about iOS
26, all previewed with debug switches; with the switches off none of it shows and messages go
out as before, also after the core library was rebuilt. 221 app tests and 2 UI tests pass.

> **Upgrading from the Zecathon build:** a later version upgrades each profile's wallet
> database, and an older build can't open it afterwards. Keep your 24-word phrases: they
> restore the wallets in any build. Build 11 upgrades the databases once more.

## Screenshots

<p>
  <img src="pics/01-welcome.png" width="250" alt="Welcome screen">
  <img src="pics/02-set-pins.png" width="250" alt="Setting the unlock and duress PINs">
  <img src="pics/03-panic-pin.png" width="250" alt="Setting the panic PIN">
</p>

From the iOS simulator: the welcome screen; the three PINs (unlock, duress for the decoy
profile, panic to erase the real profile); and the panic PIN, which must be confirmed as
something that can't be undone.

<p>
  <img src="pics/04-Pin1-Account.png" width="200" alt="Real profile: wallet and chats">
  <img src="pics/06-Pin1-Comm.png" width="200" alt="Real profile: the conversation">
  <img src="pics/05-TOR.png" width="200" alt="Network settings: Tor switch and servers">
</p>
<p>
  <img src="pics/07-Pin2-Wallet.png" width="200" alt="Decoy profile: wallet and chats">
  <img src="pics/09-Pin2-Comm-Pin1.png" width="200" alt="Decoy profile: the same conversation">
  <img src="pics/08-sync.png" width="200" alt="Decoy profile: wallet syncing">
</p>

On an iPhone, on Zcash mainnet. The real profile (unlock PIN, "Pin 1") and the decoy
profile (duress PIN, "Pin 2") on the same phone exchange messages as two contacts: each
message is a shielded transaction, shown as delivered once it's in a block. One message went
out with Tor on. Top row: the real profile's chats and wallet, its side of the conversation,
and the network settings (Tor switch and server list). Bottom row: the decoy profile's chats
and wallet, its side of the same conversation, and its wallet syncing.

<p>
  <img src="pics/11-Recording-ScreenShare-Rec-Hide.png" width="200" alt="Recovery phrase screen during a screen recording: the words are hidden">
  <img src="pics/10-ScreenShot-Taken-Recovery-Hide.png" width="300" alt="Warning after a screenshot of the recovery phrase screen">
</p>

On an iPhone, in November. Left: a screen recording of the recovery phrase screen, played
back on a Mac: while the recording runs, a notice takes the place of the 24 words. Right:
the warning after a screenshot of the same screen (the words above it are cropped out of
this picture).

<p>
  <img src="pics/14-Invite-One-time-use.png" width="300" alt="Show my invite: only one of you scans, and the invite works once">
  <img src="pics/13-Invite-Scan-new.png" width="300" alt="Add contact: an invite that was already used is refused">
</p>
<p>
  <img src="pics/12-Invite.png" width="300" alt="Add contact: the note that only one of you scans">
  <img src="pics/15-Invite-Notice.png" width="300" alt="Add contact: a new invite from someone who is already a contact asks before the chat starts over">
</p>

After the invite changes of November 15. Top left: Show my invite says that only one of you
scans and that the invite works once. (It also says that a chat won't work if you both scan;
that was so before build 8, and the text has changed since.) Top right: Add contact refuses
an invite that was already used and says to ask the contact for a new one. Bottom left: the
same note on Add contact, on its own. Bottom right: a new invite from someone who is already
a contact. Add contact warns that sending starts the chat over, so messages sent on the old
chat may not arrive, and to do it only if the contact made the invite just now; the button
says Start over and asks once more. Taken on the Simulator in dark mode on November 17. The
fees in these pictures are the ones of that time; messages cost about a fifth of that since
build 10.

<p>
  <img src="pics/16-Recovery-Warning.png" width="200" alt="Restore: restoring isn't advised, and the choice of the PIN 1 profile, the PIN 2 profile or both">
  <img src="pics/17-Recovery-Warning-Pin1Pin2Both.png" width="200" alt="Restore both profiles: one recovery phrase field for each">
  <img src="pics/18-Recovery-Date-Height.png" width="200" alt="Restore: scanning starts from a block height or a date">
</p>
<p>
  <img src="pics/19-Rec-Profile-Chats-Notification.png" width="200" alt="A restored profile's chat list: it came back without its chats">
  <img src="pics/20-Scanners-Phone-Notification.png" width="300" alt="Add contact on the contact's iPhone: a new invite from an existing contact asks before the chat starts over">
</p>

Restoring, after the changes of November 19 to 21. Top row, on the Simulator: the restore
screen says in red that restoring isn't advised and asks which profile comes back (PIN 1,
PIN 2 or both); with Both, each profile gets its own phrase field; scanning starts from a
block height or a date. Bottom left: a restored profile's chat list says it came back
without its chats and how to reach contacts again. Bottom right, on an iPhone: the contact
scans the restored profile's new invite and is asked before the chat starts over.

## What works today

- **Real messages on mainnet:** each profile has its own Zcash wallet. Messages go out as
  shielded transactions and arrive on the other phone after about one block plus a sync.
- **Invites:** show a single-use QR code on one phone, scan or paste it on the other, and
  send a first message. An invite works for 7 days of the chain's time. Each contact gets a
  fresh shielded address. Either side can name the contact as the chat starts; names stay
  on the phone.
- **Delete chat:** Delete erases a chat from this phone and sends nothing. Delete and inform
  contact first sends one memo that ends the chat on the contact's phone too, which then
  shows it as ended and offers only Delete.
- **Chats from before build 8** can be written in until February 8, 2027 (UTC, on the chain's
  time). After that day they are read-only: what arrives is still shown, and they can be linked
  or deleted. Once a build 8 chat with the same person exists, the old one can be linked to it
  (Contact info > Same person as an older chat) and becomes read-only at once.
- **Delivery status:** every message shows when it was sent, how many memos it took and its
  status: sending, sent, delivered (in a block), not sent (with tap to send again) or received.
  A send cut short by locking the app shows sent while its transaction waits, then delivered
  once it's in a block. Until a first reply has been read in a chat, its messages say
  "sent, waiting for a first reply" instead of delivered.
- **Postage for a new contact:** on the Add contact screen, a switch adds ZEC for about 10,
  25 or 50 messages to the chat's first message, so the new contact can answer once
  it has confirmed (10 confirmations, about 4 minutes). Their chat shows "Postage from" the
  name they gave you and about how many messages it pays for.
- **Balance for messages:** a small shielded balance pays each message's network fee. Add
  funds (QR code of a shielded address), Prepare (splits the balance so several messages can
  go out in a row, only when that helps), sync status, and network settings (server list and
  a Tor switch).
- **When something stops:** the app says when the Zcash network looks paused, when the server
  can't be reached or missed the last upgrade, when the network's new rules need a newer
  Zignal, and what to do.
- **Current network upgrade (NU8):** the wallet library is built from source on librustzcash
  0.26, which knows it. Zignal syncs, sends and receives past NU7 (November 6) and NU8
  (December 17).
- **Messaging core (Rust):** two protocols side by side: v0.4 (build 8) for every new chat
  and v0.3 for chats made before. Memo envelope, hybrid post-quantum handshake, Double
  Ratchet, inbox, replay protection, encrypted save and restore, three-PIN vault. Checked byte
  for byte against an independent Python model.
- **Phone security:** an unlock PIN, a duress PIN that opens a working decoy profile with its
  own wallet, and a panic PIN that silently erases the real profile and opens the decoy. A
  24-word recovery phrase per profile, encrypted storage, lock on background, contact
  verification by safety number.
- **Demo contact:** a contact that lives on the phone and needs no ZEC. It runs the same
  protocol (handshake, ratchet, 512-byte memos) but never touches the network.

## How Zignal differs from a Zcash wallet

Wallets such as ZODL, Zingo, Ywallet or Cake are built for payments; their memo is a note
attached to a payment. Zignal is built for messages, and ZEC is there to pay the network fees.

| | A memo in a Zcash wallet | A Zignal message |
|---|---|---|
| Who can read it | Anyone with the recipient's viewing key, past and future memos alike | A viewing key shows ciphertext and a short header: a second end-to-end layer with forward secrecy |
| Who sent it | No proven sender: anyone can write any name in a memo | Every contact is authenticated in the handshake; safety numbers to compare |
| Quantum | Zcash's note encryption uses classical cryptography | Hybrid post-quantum handshake inside the memos (new chats: P-521 + ML-KEM-1024, renewed as the chat goes on; older chats: X25519 + ML-KEM-768) |
| Addresses | You hand out your wallet address | A fresh shielded address per contact; no transparent addresses |
| Conversation | Shown with each transaction | A chat per contact, delivery status, long messages split across memos |
| On the phone | PIN or Face ID | Duress PIN with a working decoy wallet; panic PIN that erases the real profile |
| Wallet features | Full: any address type, transparent funds, often swaps | Deliberately minimal and shielded-only: enough to fund your messages |

Zignal doesn't yet show plain-text memos that other wallets attach to the ZEC they send you;
that's on the roadmap.

## Try it

- **In a browser:** [the Zignal demo](https://zkignal.github.io/zignal-demo/experience.html), a simulation with the app's own screens and text: no wallet, no keys, nothing sent.
- **TestFlight:** private testing started in November 2026, with testers invited
  by the developer; a public link comes later. Until then, build from source with Xcode
  (see Build and test); a free Apple ID can install it on your own iPhone.
- **Two iPhones:** on each, set PINs and back up the recovery phrase, then fund the wallet
  with about 0.01 ZEC (Add funds). Received ZEC can be spent after 10 confirmations.
  Receiving messages needs no ZEC: the sender pays the network fee.
  Zignal only uses shielded addresses: to fund it from an exchange, withdraw to a wallet that
  accepts transparent deposits (such as ZODL or Zingo), shield there, then send to Zignal.
  On one phone: New chat > Show my invite. On the other: New chat > Scan or paste an invite,
  then write a first message. Only one of you scans. Build 8 invites are dense QR codes:
  turn the screen's brightness up and hold the camera steady.
- **One iPhone, on chain:** set up and fund both profiles, then in one profile New chat >
  Show my invite > Copy invite, and in the other New chat > Scan or paste an invite > Paste.
- **One iPhone, no ZEC:** use the demo contact (New chat > Start demo chat) to see the full
  protocol without touching the network.
- **Tested on:** iPhones and the Simulator, iOS 27, Zcash mainnet (see
  [What's new](#whats-new)).

## Repository layout

| Path | What it is |
|---|---|
| `zkw-core/` | Rust messaging core: memo envelope, handshake, Double Ratchet, inbox, persistence, PIN vault; v0.4 (build 8) in `src/v04/` |
| `zkw-ref/` | Python reference implementation and test vectors (the protocol's ground truth); the build 8 model in `zkw/v04.py` |
| `tools/tx-shape/` | A test that builds whole message transactions and compares what the chain shows of them; not part of the app |
| `zkw-ffi/` | Swift bindings for `zkw-core` (UniFFI) and the iOS XCFramework build script |
| `ios/Zignal/` | SwiftUI iOS app: `Core/` (storage, vault, sessions, wallet), `UI/` (screens), `Generated/` (bindings) |
| `ios/Zignal/scripts/` | Downloads and hash-checks the Zcash Sapling parameters bundled into the app |
| `vendor/zcash-swift-wallet-sdk/` | Zignal's fork of the Zcash Swift SDK 3.0.0 (MIT): two fixes in the Swift code (and six more changes since the Zecathon submission), and its Rust layer on librustzcash 0.26 with a current Tor library, built with `Scripts/build-ios-ffi.sh`. See `ZIGNAL-PATCHES.md` there |
| `docs/` | [Notes for Zcash developers](docs/NOTES-FOR-ZCASH-DEVELOPERS.md): what building Zignal showed about the light-wallet stack; [What's new](docs/WHATS-NEW.md): the whole list |

## Protocol at a glance

Every new chat uses v0.4 (build 8). Chats made before build 8 stay on v0.3 and become read-only
after February 8, 2027; the two cannot read each other, and the memo's version byte (3 or 2) says which one a memo
belongs to. Details of v0.4 are in [zkw-core/README.md](zkw-core/README.md).

- **Transport:** one shielded Zcash transaction per message. Each 512-byte memo is a
  zero-value output to the contact's address, so messages never leave small change in the
  contact's wallet. The one exception is postage you choose to add to a chat's first
  message: its five memo outputs then carry the ZEC. Long messages use up to 15 memos in the
  same transaction (ZIP-321 multi-output).
- **Envelope:**
  - Fixed 512 bytes: a 25-byte header, the encrypted part and random padding. A one-memo
    message holds up to 362 bytes of text (402 in chats from before build 8).
  - The first byte is `0xFF`, which marks the memo as binary data under ZIP-302, so wallets
    never try to read it as text.
  - What kind of message it is stays inside the encryption. The protocol has receipts and
    reactions that look like text on the wire; the app doesn't send them.
- **Handshake (v0.4):** a hybrid of P-521 and ML-KEM-1024 (FIPS 203) with three P-521
  exchanges. The invite carries the inviter's identity key, keys made for that invite only,
  and 32 random bytes; all of it, and the whole first message, go into the keys, so a
  changed invite or first message can't start a chat. The initiator's identity is encrypted
  inside the first message. No signatures. Chats from before build 8 use v0.3: X25519 with
  ML-KEM-768 and signed weekly prekeys.
- **Messages (v0.4):** Double Ratchet over P-521 with header encryption, and a post-quantum
  renewal: new ML-KEM-1024 keys and answers travel in pieces in the memos' spare space, in
  both directions, and each completed exchange is mixed into the ratchet. So forward
  secrecy and recovery after a compromise don't rest on P-521 alone. Keys for skipped
  messages are erased after 14 days of chain time.
- **Contacts:** single-use invites by QR code or paste, valid for 7 days. Each contact gets
  its own receive address. Contacts verify each other with a 60-digit safety number; in
  build 8 it is computed over the whole handshake, so each chat has its own.
- **Conversation lookup:** a tag that rotates daily (each UTC day, by the chain's block
  time) instead of any sender identifier. It sits in the memo's readable header (see the
  security notes).
- **Primitives (v0.4):** P-521, ML-KEM-1024, ChaCha20-Poly1305, HKDF-SHA512 and
  HMAC-SHA512. v0.3 adds X25519, Ed25519, ML-KEM-768 and HKDF-SHA256. The PIN vault uses
  Argon2id. All from widely used RustCrypto and dalek crates (not every one of them has had
  an independent audit; `p521` and `ml-kem` say they never have). Zignal's own code uses `p521`
  0.14.1 for key agreement only. The Tor library in the vendored SDK lists `p521` 0.13.3 and
  `ecdsa` 0.16.9, older than the versions with the signing flaws in RUSTSEC-2026-0662 and
  RUSTSEC-2026-0675. No custom primitives.

## How the app uses Zcash

- **One wallet per profile.** The real and decoy profiles each have their own wallet, derived
  from that profile's 24-word phrase (BIP-39). The phrase restores the wallet and identity,
  not chat history. Start with new profiles: restoring isn't advised, and the panic PIN
  can't erase a copy of the words kept in another app. A restore brings back the real
  profile (PIN 1), the decoy (PIN 2) or both, each from its own phrase; a profile that
  isn't restored starts new. It takes a block height or a date (with both, the earlier one
  is used; with neither, October 1, 2026) and shows only funds from that point on.
- **Shielded only.** Addresses have a single Orchard receiver, and a new one is made for every
  contact and every invite, so contacts can't link you across chats. No transparent address
  is ever shown or used. Since NU6.3, these payments land in the Ironwood shielded pool.
- **Fees:** the network's standard fee, 1,000 zatoshis per action since block 3,590,000 (ZIP
  2009): 0.00002 ZEC for a one-memo message (two actions) and about 0.00006 ZEC for a new
  chat's first message (five memos and the change). Builds up to 9 pay 5,000 per action, the
  earlier standard. Fees are public and reveal roughly how many memos a transaction carried,
  and, while wallets move to the new fee at different times, which fee rule a wallet follows
  (ZIP 2009, Privacy Implications).
- **Postage:** 0.0002, 0.0005 or 0.001 ZEC for about 10, 25 or 50 messages at today's fee,
  as five equal amounts on the first message's own five memo outputs. No output is added, so
  the fee and the number of actions normally stay the same (a wallet holding only very small
  notes may need to spend more of them), and the amounts are hidden on chain.
  Never more than 0.01 ZEC, checked again in the wallet layer: more is refused, not trimmed.
  Only a chat's first message can carry it. The contact's phone counts what arrived; the
  message itself never states an amount, and no message can ask for postage.
- **Clock:** messages, invites and prekeys use the time of the newest block the wallet has
  scanned, never the phone's date, so a phone with a wrong date works normally. That time
  comes from the light server, so it is checked against a clock worked out from block height
  alone (the SDK's checkpoints and the block spacing of each network upgrade): more than a
  day off, the height's time is used. Until the wallet has nearly caught up with the
  network, sending a message or making an invite waits for it. Making an invite, dropping
  old prekeys and giving up on a transaction that couldn't be read also wait while the
  server's block times don't match their height (see Security notes).
- **Receiving:** after each sync, new transactions are read in chain order, each at its own
  block time, so a message read days later still finds its chat.
- **Delivered** means the transaction is in a block. There are no read receipts, which would
  cost the reader a transaction and reveal when they read. So it doesn't show that the
  contact's phone could read the message: until a first reply has been read in a chat, its
  messages say "sent, waiting for a first reply".
- **Servers:** public lightwalletd servers by default (zec.rocks, Stardust and Cake Wallet;
  only the first is used), editable in the app, including your own. Tor is on by default
  for new profiles and can be switched off per profile.
- **Sapling parameters** are bundled in the app and checked against pinned hashes at build
  time, so the app never downloads them.
- **Wallet library:** the SDK's Rust library is built from source on librustzcash 0.26
  (`zcash_client_backend` 0.26.0), which knows NU7, NU8 and the current fee. The 14
  librustzcash crates come from Zignal's public copy,
  [Zkignal/librustzcash](https://github.com/Zkignal/librustzcash/tree/zignal/arti-049-on-zcb-0.26.0):
  that release plus upstream's own updates to Arti 0.49 and a newer SQLite, which upstream
  has merged but not released yet
  ([zcash/librustzcash#3246](https://github.com/zcash/librustzcash/issues/3246)). Zignal goes
  back to the published crates once a release has them. `sapling-crypto` stays at 0.10.0, the
  version that release was built with; Zignal has no Sapling funds.
- **Transactions** are version 6 with a 120-block expiry, which NU8 keeps valid, and
  addresses stay revision-0 `u1…` addresses. EIP-681 parsing and the pool migration, which
  Zignal doesn't use, are left out.
- **When the network looks paused:** if the newest block the wallet has is 30 minutes old by
  the phone's date, it asks the server for a newer one, at most once a minute (over Tor when
  Tor is on). If there is none, the app says the network looks paused. It is only a message:
  nothing is held back, and what you send waits for the next block.
- **Patched SDK:** the app builds against Zignal's fork of the Zcash Swift SDK 3.0.0 in
  `vendor/`. Its Swift code fixes two bugs in the released SDK
  that kept a locked wallet working in the background until the app was closed: stopping a
  wallet while it was syncing could be undone by the SDK's own retry timer, and every sync
  started another mempool watcher that stopping didn't end (each kept a server connection
  open and could recreate a deleted wallet database). With the fixes, a stopped wallet stays
  stopped. Details in `vendor/zcash-swift-wallet-sdk/ZIGNAL-PATCHES.md`; both are reported
  upstream in [zcash/zcash-swift-wallet-sdk#2012](https://github.com/zcash/zcash-swift-wallet-sdk/issues/2012).
  Since the Zecathon submission, six more changes: the SDK's per-wallet record of its
  witness repair is kept in the wallet's own folder instead of the app's preferences, a
  server switch no longer restarts a wallet the app has stopped, the wallet never asks the
  server about its transparent addresses, a recent checkpoint (block 3,565,000, after NU7)
  shortens restores from a recovery phrase, the wallet can read the time of the newest
  block it has scanned (the clock for messages and invites), and a light server that serves
  no data for the current shielded pool is refused again (that check had stopped at NU7).

## How the app protects data on the phone

**PINs**
- Your unlock, duress and panic PINs each open one slot in a fixed-size, three-slot vault
  (Argon2id, 64 MiB). Each attempt runs Argon2id once and then tries every slot, so all three
  PINs take the same time and nothing on disk says which slot is which.
- The vault is stored in the Keychain (this device only, never synced), encrypted to keys in
  the iPhone's Secure Enclave. On iOS 26 and later: a P-256 key and an ML-KEM-1024 key, a
  fresh ephemeral P-256 key and a fresh ML-KEM-1024 encapsulation for every write, both
  secrets through HKDF-SHA512, then AES-GCM; opening needs both keys. On earlier iOS: the
  P-256 key alone, with HKDF-SHA256. The Secure Enclave keys never leave the chip and work
  only on this phone, while it's unlocked, for this app. So a copy of the Keychain taken off
  the phone can't be opened, and the PINs can't be guessed offline from it.
- Older copies move to the newest seal without asking for a PIN: plain items from before the
  seal, and P-256-only items once the phone runs iOS 26. Each old copy is deleted only after
  the new one has been read back and opened, and the P-256-only key once nothing uses it. If
  the new seal can't be made, the app keeps the old copy and tries again the next time it
  reads it. Network > This phone shows which seal the phone uses. Below iOS 26 the chat list
  says so too, and that Zignal will need iOS 26 before the end of 2027; "Not now" puts that
  off for 30 days.
- 5 wrong PINs are free. Past them, each try waits 30 seconds, doubling up to 1 hour, shown
  as a live countdown. Each try is counted in the Keychain before the PIN is checked, so
  force-quitting the app doesn't reset the count.
- **What starts the count over: 2 hours with no wrong PIN.** Unlocking doesn't, with any of
  the three PINs: a PIN that opens a profile takes back only its own count, so earlier wrong
  PINs still count. The lock screen says so under the countdown. For example: 4 wrong PINs,
  then the duress PIN opens the decoy; Lock; PIN 1 opens the real profile; the next wrong PIN
  (the 5th) waits 30 seconds, the one after it 1 minute, then 2 minutes, and so on, until 2
  hours pass with no wrong PIN.
- Why not clear the count on a right PIN: someone who knows the duress PIN could then guess 4
  PINs, open the decoy, and start again, without ever waiting. With the 2-hour rule they get
  5 free guesses and a few more after growing waits, then must stop for 2 hours: at most
  about 106 guesses a day, so trying every 6-digit PIN would take about 25 years. Clearing
  it on the real PIN only isn't possible either: the vault doesn't record which PIN opens
  the real profile, so the decoy can't be told apart from it.
- A counter that can't be read counts as no free tries left.
- The wait and the 2 hours are measured on `CLOCK_MONOTONIC_RAW`, which keeps counting while
  the phone sleeps and can't be set, so changing the date or time doesn't shorten them. A
  restart starts them over but never shortens them.

**Duress and panic**
- The duress PIN opens a decoy profile that looks and works like a normal one, with its own
  wallet. It never starts a wipe; it only finishes one that the panic PIN started.
- The panic PIN is a last resort. It silently destroys the real profile (its PIN slot, its
  saved data, its wallet files and the Zcash SDK's settings for that wallet), then opens the
  decoy as usual. The clean-up runs once the decoy is on screen, so a panic unlock doesn't
  wait for it, though it saves the profile files once more than other unlocks (see
  [Security notes](#security-notes-and-known-limitations)). The clean-up waits for any wallet
  that is still stopping; files written back later, for example by a wallet that was still
  starting, are found and deleted at a later unlock (below). The phone keeps the same profile
  file names at the same size: the real profile's file is overwritten with filler under
  its own name, as every save rewrites every file. The wiped profile's wallet files are
  deleted without a replacement, which leaves a trace (see
  [Security notes](#security-notes-and-known-limitations)).
- Until the wipe is confirmed finished, the decoy profile's own sealed data records that it
  is under way. If the app is closed or the phone switched off before then, the next time
  the decoy opens, with the duress or the panic PIN, the wipe is finished. It counts as
  finished only after two unlocks in a row find nothing of the wiped profile left.
- Every successful unlock stores the vault again under a new seal, so its Keychain item
  changes on every unlock, not only when the panic PIN is used.
- Changing the server or Tor can take a few seconds. If the profile locks meanwhile, the
  wallet is stopped again when the change finishes (a server switch used to restart it),
  and a panic wipe waits for the change like it waits for a wallet that is stopping.
- On the recovery phrase screen, the panic PIN counts as a wrong PIN, like the other
  profile's PIN: it never shows a phrase there and never wipes there.
- The app never shows which profile is open.

**Storage**
- Each profile's data is sealed under that profile's own key, inside a second layer sealed
  under a random 32-byte device key. The device key is stored in the Keychain sealed by the
  Secure Enclave, the same way as the vault.
- The Zcash SDK keeps one setting per wallet (the app version for which it last repaired
  that wallet's notes). It is a file in the wallet's own folder, which isn't backed up and
  is deleted with the wallet, and no longer an entry in the app's preferences, which go
  into device backups. The app deletes the old entries each time it starts.
- Every save rewrites all profile files to one common size with the same timestamps, so the
  files change together whichever profile is in use. They're written in a random order:
  each write makes a new file, so a fixed order could show which profile was saved.
- Data is saved before anything is sent, so a crash can't cause message keys to be reused.
- Profile files and wallet files use complete data protection and are excluded from device
  backups. Wallet file names are derived from each profile's key and don't say which profile
  is which.
- If a restored phone backup brings back the PIN vault (it's in the Keychain, this device
  only), the profiles' files and wallets still aren't there: each profile opens empty and
  asks for its wallet's block height or date, then looks for its funds from there. Chats
  can't come back.

**Screen and input**
- The app locks when it goes to the background. Locking stops the profile's wallet: no more
  syncing, network traffic or file writes for that profile until it is unlocked again.
- A cover window hides it, including open sheets and alerts, in the app switcher.
- Third-party keyboards are blocked, and the message box has autocorrect off.
- Received text is shown verbatim, never rendered as Markdown or links.
- Copied invites, addresses and message text stay on this phone (no Universal Clipboard)
  and expire after 60 seconds: iOS removes them then. The Lock button and the next unlock
  remove Zignal's copy sooner, so a copy made in one profile isn't left for the other, also
  after the app was ended or a trip to the Home Screen: the Keychain keeps the pasteboard's
  change count and the expiry time (never the text) until the next unlock or lock. Within
  those 60 seconds they clear the whole pasteboard, a copy made in another app included
  (see [Security notes](#security-notes-and-known-limitations)). Going to the background
  keeps the copy, so an invite or an address can be pasted into another app; until it
  expires, any app can read it then. Share invite and Share address send it straight to the
  app you pick, without the pasteboard (the share sheet has no Copy). Message text and the
  wallet address can't be selected; copy them with Copy (touch and hold a message).
- The recovery words appear only once the app knows the screen isn't being recorded,
  mirrored or shared, so a recording that's already running doesn't catch them.

**Logging and network**
- The app has no logging and no analytics, and the Zcash SDK's logging is turned off. Debug
  builds run from Xcode print three kinds of lines to Xcode's console, to check that
  Zignal's copy is cleared, to time unlocks and to measure how crowded the synced blocks
  are: counts, sizes and durations, never text, keys, addresses or what was copied.
  TestFlight and App Store builds don't contain them.
- Its only network traffic is the wallet talking to the server you choose.

## Network privacy: Tor, a VPN or your own server

Zcash hides sender, recipient and amount on chain. Who connects to the server, from which IP
address and when, is a separate problem, and the app can only solve part of it.

**Who can see what, step by step** (Tor on, the default for new profiles)

| What you do | Anyone reading the blockchain | The light server | Your internet provider or Wi-Fi |
|---|---|---|---|
| Make an invite | Nothing: it is made on the phone | Nothing | Nothing |
| Start a chat (first message) | One shielded transaction, normally with 6 actions and a fee of 0.00006 ZEC (text up to 318 bytes), and when. Not who, and not whether postage is in it | That transaction, coming from Tor; later, that someone asks whether it was mined | Tor traffic |
| Send a message | One shielded transaction, its number of actions, its fee, and when. Not who, and no amount | The same as above | Tor traffic |
| Sync | Nothing | Your IP address, which blocks you download, when, and how long the app stays open. Not your addresses, balance or contacts | That you connect to that server, when, and how much data |
| Read a message | Nothing | The ID of the transaction, asked for over Tor. The timing can tie it to your sync | Tor traffic |

- **Tor off:** the server sees your IP address on every row but the first, and your provider
  sees one encrypted connection to the server for all of them.
- **How long a message is** shows only as a number of actions. Every memo is exactly 512
  bytes, so all texts up to 362 bytes look alike, normally with 2 actions and a fee of
  0.00002 ZEC. From there each further 487 bytes add one action and 0.00001 ZEC, up to 10
  actions for the longest text the app sends (4,000 bytes). We test this on whole
  transactions ([note
  9](docs/NOTES-FOR-ZCASH-DEVELOPERS.md#9-what-a-message-transaction-shows-measured)).
- **What the wallet holds no longer shows** (since build 12). Change comes back as one note,
  so a short message has 2 actions whether the wallet holds 0.01 ZEC or 5. Before, with more
  than 0.2 ZEC in one or a few notes, the wallet library used a send to split the change, and
  a short message had up to 5 actions. One case is left: a wallet that has to combine many
  very small notes needs more actions. The price: after a message paid from a single note, the
  next one waits until the change has confirmed. Prepare splits the balance once, on request,
  so several messages can go out in a row.
- **Two actions is the biggest crowd:** 66% of the shielded transactions we counted on
  mainnet in November had two, and 4% had five to eight ([note
  1](docs/NOTES-FOR-ZCASH-DEVELOPERS.md#1-how-crowded-shielded-blocks-are-measured-on-mainnet)).
  So a first message or a long one stands out more than a short one.
- **Postage doesn't show on chain:** it sits on the first message's own memos, so it changes
  neither the fee nor, normally, the number of actions, and shielded amounts are hidden. The
  contact's first reply is an ordinary message.

**What the server sees**
- **Which transactions you read:** to read a message, the wallet asks the server for its
  transaction by ID (lightwalletd's `GetTransaction`), and it checks the messages you send
  the same way until they are mined. So the server learns which transactions carry messages
  for you, with Tor on or off; the messages stay encrypted. Hiding this is on the
  [roadmap](#roadmap).
- **Tor off:** the server you use sees your IP address with every request:
  the transactions you send, the ones it fetches for you to read messages, and the blocks you
  download. One server operator often sees the sender's IP address submit a transaction and
  the recipient's IP address fetch it, which shows who writes to whom and when, even though
  the messages stay encrypted.
- **Tor on (the default for new profiles):** sending, fetching transactions, checking the
  server and reading the chain tip go over Tor, so the server sees a Tor exit instead of
  your IP address. Syncing still connects directly: downloading blocks, tree states and
  subtree roots, which are the same for every wallet. So does the wallet's live feed of new
  transactions (the mempool stream, also the same for every wallet), which stays open while
  the app is unlocked so that a message shows up within seconds instead of after it is
  mined. The server learns that you use Zcash, when you sync and when the app is open. It doesn't see your IP address on the transactions the wallet fetches
  over Tor, but it may link them to your sync by timing: the wallet fetches them right after
  it has downloaded, directly, the blocks that hold them. On a quiet server, or after a long
  time offline, such a fetch can stand out. Tor depends on no single company, but it's
  slower.
- **Profiles made by earlier versions** keep the setting they had: Tor off unless it was
  turned on. Turn it on under Network.
- **When Tor can't connect,** Zignal says so ("Zignal couldn't reach the server over
  Tor...") and sends or fetches nothing another way. Try again later. Some servers turn Tor
  away altogether; then choose another under Network. With such a server the wallet row can
  still say "Up to date" while messages neither go out nor arrive; they arrive once the server
  or the Tor setting is changed. One known cause, reported in November 2026, was in the Tor
  library version this SDK copy used until December 2026 (arti 0.43; it is 0.49 now): see
  note 3 of the [notes for Zcash developers](docs/NOTES-FOR-ZCASH-DEVELOPERS.md).
- **No wallet identifier:** until November 12, the wallet also sent all of its transparent
  addresses on every sync, directly even with Tor on, which let the server recognize the
  same wallet across IP addresses, VPN exits and Tor. Zignal uses shielded addresses only
  and no longer asks about transparent ones.
- **Where a sync resumes:** each sync downloads blocks, directly even with Tor on, from where
  the wallet's last sync stopped. A server that sees one sync stop and a later one start at
  the next block can guess they're the same wallet, across IP addresses and VPN exits. It
  doesn't learn from this which transactions are yours.
- **Your own server:** point Zignal at a light server you run (lightwalletd, or another that
  speaks the same protocol), with its own full node, and the
  whole "light server" column of the table is yours: nobody else learns your IP address from a
  sync, which blocks you download or which transactions you read. What it doesn't change:
  - your node passes the messages you send on to the Zcash network from its own IP address.
    Someone who watches many nodes can guess where a transaction started, and a server only
    you use points at you more than one that many people share, with Tor on too;
  - on a rented machine, the hosting company sees who connects to it;
  - it has to be kept up to date, or it stops at the next network upgrade;
  - Zignal connects with TLS only, so it needs a certificate the iPhone trusts. With Tor on,
    it must be reachable from the internet: Tor can't reach a home network.

  Zebra 6.4 and later can also serve wallets itself, with an experimental
  lightwalletd-compatible server (`rpc.lightwalletd_listen_addr`), so a separate
  lightwalletd isn't needed. Zignal hasn't been tested with it yet.

**Why Tor, and not a relay service.** Some wallets send their requests through Oblivious
HTTP: a relay company sees your IP address but not the request, and the wallet's gateway sees
the request but not your IP address. That protects you only while the two companies don't
work together. Zignal doesn't rely on relays or gateways run by others: with Tor on, sending
and fetching get the same protection without trusting any one company. Syncing (block
downloads) isn't covered yet: the SDK's download code has no way through Tor. That is a gap
we inherited, not a choice; see the [roadmap](#roadmap).

**Using a VPN (recommended, with a kill switch and a no-logs provider).** Privacy-focused
Zcash users should consider a VPN as well as Tor. Here is what changes.

| Who | Without a VPN | With a VPN and a kill switch |
|---|---|---|
| Your internet provider or the Wi-Fi owner | Sees that you connect to a Zcash server, and when | Sees only an encrypted connection to the VPN |
| The light server | Your IP address with every send, fetch and block download | The VPN's address for everything, block downloads included |
| The VPN company | Not involved | Your IP address, which server you use, when and how much. Not the content: the connection to the server is encrypted |
| The blockchain, a viewing-key holder, someone holding your phone | No change | No change |

- **Turn on the VPN's kill switch.** Zignal's wallet reconnects by itself. If the VPN drops
  without a kill switch, the next sync or send leaves from your real IP address, and one such
  request is enough to link the VPN's address to you. On iPhone, choose a VPN whose kill
  switch sends all traffic through the VPN (often called "include all networks" or "block
  connections without VPN"), and check it's still on after every VPN app update.
- **Choose a no-logs provider, and check the claim.** A VPN sees your real IP address next to
  every server you talk to, so its records matter more than anyone else's. Look for:
  - a no-logs policy that an independent firm has audited recently, with the report
    published;
  - a record of what the company handed over when it received legal requests (a transparency
    report, or a court case where nothing was there to hand over);
  - payment without your name: cash or cryptocurrency, an account number instead of an email
    address;
  - servers that keep nothing on disk (RAM-only), and a jurisdiction you're comfortable with.

  "No logs" in an advert proves nothing; an audit and a track record are evidence, not proof.
- **Use a shared address, not a dedicated one.** Many users behind the same VPN address hide
  each other. A dedicated or static address becomes a fixed identity the server can follow.
- **What a VPN doesn't do.** Every request from your phone comes from the same VPN address,
  so the server can still group your own requests together ("this user sent A, fetched B,
  synced at 9 PM") without knowing who you are. A VPN company that keeps logs, or is ordered
  to, and a server operator who cooperates could link you. A VPN changes nothing on the
  blockchain, nothing a viewing-key holder sees, and nothing for someone holding your
  unlocked phone.
- **The strongest setup today: a VPN with a kill switch, plus Tor on in Zignal.** Your
  internet provider sees only the VPN. The VPN sees only Tor traffic for sends and fetches.
  The server sees Tor for sends and fetches and the VPN's address for syncing. No
  single party sees your IP address together with your transactions. The cost is speed:
  syncing and sending are slower.
- **Your own server at home:** a kill switch that blocks local network access also blocks a
  server on your home network. Either allow local network access in the VPN app, or reach
  your server through the VPN.

## Build and test

Requirements: macOS with Xcode 27, an iPhone on iOS 17 or later, Rust (`rustup`), and
Python 3.11+ with `cryptography` (reference only). The app runs on iOS 17 or later (iOS 26 or
later before the end of 2027, so that every phone has the post-quantum seal); the
test targets are set to iOS 27, so the tests need an iOS 27 Simulator or iPhone.

```bash
# First time only: download the Rust dependencies. The build script then works offline.
(cd zkw-core && cargo fetch) && (cd zkw-ffi && cargo fetch)

# Rust core tests, including byte-for-byte checks against the Python reference
(cd zkw-core && cargo test)

# Robustness: mutated and random memos and invites into the core; fails on any panic
(cd zkw-core && ZKW_FUZZ_ROUNDS=200000 cargo test --release --test fuzz_receive --test fuzz_v04)

# Python reference tests
(cd zkw-ref && python3 -m unittest -v)

# Swift bindings + iOS XCFramework, plus the binding tests. The library keeps no file paths
# from the build machine; the script stops if any remain.
(cd zkw-ffi && ./build-ios.sh)

# Zcash Sapling parameters (about 51 MB from download.z.cash, size and hash checked)
bash ios/Zignal/scripts/fetch-sapling-params.sh

# The Zcash SDK's Rust library (libzcashlc) for iPhone and the Simulator, on dev and nu7.
# Needs Rust 1.97 or newer. The first build downloads the crates and takes a few minutes.
rustup target add aarch64-apple-ios aarch64-apple-ios-sim   # Intel Mac: x86_64-apple-ios
vendor/zcash-swift-wallet-sdk/Scripts/build-ios-ffi.sh
```

`build-ios-ffi.sh` installs the library in `vendor/zcash-swift-wallet-sdk/LocalPackages/`
(git-ignored), which the SDK's `Package.swift` links. There is no fallback to ECC's prebuilt
binary, which stops working at NU7: without this step, Xcode reports the missing library.
Run it again after pulling changes to `vendor/`.

Then open `ios/Zignal/Zignal.xcodeproj`:
- `cargo test` in `tools/tx-shape` builds and proves whole message transactions with the app's
  wallet library and compares them (5 tests, some minutes; it sends nothing).
- Cmd+U runs the 221 app tests and the 2 UI tests. They cover the PINs, the wrong-PIN wait
  and the three-PIN vault; the Secure Enclave seal; storage, tamper checks and wipes;
  recovery phrases and restores; invites, contact names and the safety checks around them;
  sending, delivery, interrupted sends, "Tap to send again" and the line under each message;
  the chain's clock and the height clock; the fee and postage; the pasteboard; Tor and
  server errors; the network-paused and update messages; the older chats' last day; and the
  privacy manifest. The test names in
  `ios/Zignal/ZignalTests/ZignalTests.swift` say what each one checks.
- The Zcash SDK is a local package in `vendor/`. On the first build Xcode downloads its Swift
  dependencies (grpc-swift, SQLite.swift).
- Cmd+R runs the app. The wallet connects to the first server in its list.

## Security notes and known limitations

To report a vulnerability privately, see [SECURITY.md](SECURITY.md).

- **Not audited.** Treat as experimental software. Outside reviewers and our own reviews
  went through the code; what they found is fixed, listed below, or planned. The latest
  outside review looked at build 13 (`d9f6553`, December 31, 2026) and found nothing rated
  above low: it confirmed both fixes from the review of build 12, and its one item is the two
  advisories in the SDK's Tor library, listed below.
- **On chain:** Zcash shielded transactions hide sender, recipient and amount. Your IP address
  and timing are a separate problem.
- **Network privacy:** with Tor off, the server you use sees your IP address and which
  transactions are yours: the ones you send and the ones it fetches for you to read. That
  links who messaged when to an IP, even though the contents stay encrypted. Tor is on for
  new profiles; a profile made by an earlier version keeps the setting it had. The
  Zcash SDK's Tor covers sending and fetching; syncing (blocks, tree states, subtree roots)
  and the live feed of new transactions still connect directly, and the wallet sends no
  transparent addresses at all. Your own
  server removes the third party entirely. A VPN with a kill switch and a no-logs provider,
  together with Tor, covers the rest (see
  [Network privacy](#network-privacy-tor-a-vpn-or-your-own-server)).
- **Transparent addresses:** Zignal never gives out a transparent address and doesn't look
  them up. ZEC sent to one of the wallet's transparent addresses isn't shown; restoring the
  24 words in a full Zcash wallet recovers it.
- **Tor and certificates:** with Tor on, the server's certificate is checked by the Zcash SDK's
  own code, not by iOS. The Zecathon build (`zecathon-final`, SDK 3.0.0) still trusts eight
  certificate authorities whose keys leaked in October 2026. iOS itself already blocks them,
  so Tor off is not affected. Someone holding one of those keys and sitting between Tor and
  the server could pose as the server: see which transactions you fetch, hide or fake server
  data, block sends. They can't take funds or read messages. **Fixed on `dev` and `nu7`**,
  which use `rustls-webpki` 0.103.16 and `webpki-roots` 1.0.11.
- **A send that didn't finish:** after a lock or a crash, the message shows "Checking whether
  it went out…" until the wallet has looked, then "sent" while its transaction waits to be
  mined. If it never reached the server, the Zcash SDK resends it every few minutes while the
  app is open, until it's mined or expires (about 50 minutes). When a send fails outright,
  "Tap to send again" sends the same transaction if the wallet still holds it, so a message
  is paid for once. "Checking" waits for the wallet to catch up with the network; if that
  takes more than a minute (no server reached, or a long sync), it says so. Zignal keeps
  trying.
- **After a long pause:** a sent message counts as not sent only once the wallet has scanned
  past the block its transaction expires at. Until the wallet has caught up with the
  network, "Tap to send again" sends nothing while a copy may still be mined, and says it is
  checking.
- **Sending again on a later day:** a message's memos carry a tag made from the UTC day
  they were written on, and the contact's phone reads a message only if it is mined within a
  day of that. So once no copy of a message can be mined any more and the day has changed,
  "Tap to send again" encrypts the text again as a new message with the new day's tag. It
  keeps its place in the chat here; on the contact's phone it arrives after the messages
  sent since, and the unused key of the first try stays on that phone with the keys the
  ratchet keeps for messages that haven't arrived. On the same day the saved memos go out
  again unchanged.
- **The chain's time comes from the light server, checked by height:** Zignal's clock is the
  time in the newest block the wallet has scanned. Every block time is checked against a
  clock worked out from block height alone (the SDK's checkpoints and the block spacing of
  each network upgrade; measured within minutes of the real time). A time more than a day
  away from its height's is replaced by the height's, so messages are still sent and read on
  the right day, and the chat list says the server's times don't match the chain. A block
  the height clock can't date (below its oldest anchor of June 2026, which is older than
  Zignal, or with a height no chain has) gives no time at all: nothing is sent, read or
  dropped on it. Until the times match again, no invite can be made and nothing that can't
  be undone happens: old prekeys aren't dropped (so prekeys aren't rotated either) and no
  unread transaction is given up on. The phone's date plays no part. What's left: a server
  off by less than a day goes unnoticed (messages are matched to the day before and after);
  the height clock assumes the block spacing the app knows, so a network upgrade that
  changes it needs an app update; and a server that serves a whole fake chain isn't caught.
  Use servers you trust, or your own.
- **A contact who restored their profile:** a recovery phrase brings back the wallet and the
  identity, not chats. What you send them on the old chat still shows delivered, and their
  phone can't read it; nothing tells your phone that they restored. Their app says, until it
  has a contact, that one of you has to scan a new invite from the other. "Delivered" only
  means the transaction is in a block: a new chat's messages say "sent, waiting for a first
  reply" until something from the contact has been read.
- **Zignal's copy and other copies:** while Zignal's last copy may still be on the
  pasteboard (its 60 seconds), the Lock button and the next unlock clear the whole
  pasteboard. An iPhone changes the pasteboard's change count by itself while Zignal is in
  the background, so Zignal can't tell its copy from one made elsewhere since: something
  you copied in another app within those seconds is cleared too. In the background the
  copy stays, so an address or an invite can be pasted into another app; until it
  expires, any app can read it then.
- **The camera:** the Add contact screen turns the camera off as soon as it has read an
  invite, scanned or pasted, before you type the first message; it's on only while you
  scan. Zignal doesn't record or keep what the camera sees. Paste works without the camera:
  if you prefer, turn off camera access for Zignal in the Settings app and paste invites
  instead.
- **Message length shows in the fee:** each memo adds an output, so the fee (and the number of
  actions in the transaction) shows roughly how long a message was. Padding to fixed sizes
  would hide it at a higher fee; that's on the roadmap.
- **Remaining RustSec advisories** (checked January 1, 2027, against the four lock files;
  none in the messaging core, its Swift bindings or `tools/tx-shape`):
  - in the SDK's Rust library, through arti (the Tor client, on for new profiles), with no
    compatible fix yet: `rsa` (RUSTSEC-2023-0071; the Marvin attack targets private-key
    decryption, and a Tor client only verifies signatures) and `crypto-bigint`
    (RUSTSEC-2026-0387; used for SSH key parsing for onion services, which Zignal doesn't
    use);
  - marked unmaintained, with no known vulnerability: `chrono`, `humantime`, `bincode` and
    `paste` in the SDK's library (RUSTSEC-2026-0543, RUSTSEC-2026-0542, RUSTSEC-2025-0141,
    RUSTSEC-2024-0436); `basic-toml` (RUSTSEC-2026-0374), `bincode` and `paste` in the
    bindings, through UniFFI, which generates them.

  Build 11 cleared the ones listed here before for SQLite, `rustix`, `url` and `serde_json`,
  and `curve25519-dalek` in the SDK's library; build 13 clears it in the core and the bindings
  (4.1.4). Details in
  `vendor/zcash-swift-wallet-sdk/ZIGNAL-PATCHES.md`.
- **Tor library version:** the Tor client is arti 0.49, which is Arti 2.9.0 of December 1,
  2026, the newest as of December 29. Builds 6 to 10 used 0.44 (Arti 2.5.0), without the
  security fixes of three later releases, one of them rated high by the Tor Project
  (TROVE-2026-047). Update to build 11 or later if you use Tor.
- **Open app only:** messages arrive while the app is unlocked and synced. There are no push
  notifications, which would need a Zignal server. What arrived is marked new on the chat
  list, and optional reminders (notifications your iPhone makes, always the same words:
  every day at a time you pick, or after a length of time you pick) can nudge you to open
  the app; they can't know whether anything arrived.
- **Cost and delay:** each message costs a normal network fee and arrives after about one block
  plus a sync.
- **Wallet files:** the Zcash SDK stores each wallet in a plaintext database, protected by iOS
  file protection. A forensic image of an unlocked phone could tell which wallet has history:
  Zignal makes the profile files the same size, but not the wallets' databases, whose sizes
  and dates differ with use. So a copy taken before the panic PIN is used can show that one
  profile was used more than the other. The panic PIN removes the erased profile's wallet
  files, not a copy someone already has.
- **What a viewing key still shows:** each memo starts with a short header in the clear: the
  Zignal marker and version, the message type (for example, that it starts a chat), a
  conversation tag that stays the same for a chat through a whole UTC day, and how many bytes
  of the encrypted message it carries. So anyone with a profile's viewing key, or a copy of
  its wallet database (which keeps its memos), can see that Zignal is in use, group a day's
  messages by chat, count them, see how long each one is, and see when a chat started. A
  chat's first message also carries its invite's ID, so someone who saw that invite can match
  the two. In chats from before build 8 it also carries the IDs of the inviter's prekeys:
  counters that grow by two each week, so they show roughly how long the inviter's profile
  has existed; build 8 has no prekey IDs. The version byte shows whether a memo belongs to a
  build 8 chat. Message text and who your contacts are stay encrypted. Encrypting more of
  the header is on the roadmap.
- **Seed in memory:** while a profile is unlocked, its wallet seed stays in memory to sign
  sends. Swift can't reliably wipe memory after lock; the Rust core wipes its own copies.
- **PIN strength:** with a copy of the Keychain, PINs can only be tried on the phone itself,
  through the app: about a second per try, plus the wrong-PIN wait. Someone who can run their
  own code inside Zignal on an unlocked phone (through an iOS exploit) could open the seal
  and then guess offline as before: a 6-digit PIN within hours. Use 8 or more digits for real
  use. Each extra digit multiplies the work by 10, and Zignal accepts up to 16.
- **Decoy realism:** a decoy profile is only convincing if it's used now and then and holds
  a little ZEC.
- **Panic PIN:**
  - It can't be undone. The real wallet's funds come back only with its 24-word phrase, so
    keep that phrase off the phone; chat history can't be recovered.
  - Choose the three PINs several digits apart. An unlock PIN mistyped into the panic PIN
    erases the real profile, and one mistyped into the duress PIN opens the decoy. The app
    doesn't check this yet.
  - Someone who saw your unlock PIN work before will notice that it stops working.
  - It erases only what's on this phone. Transactions stay on chain (unreadable without the
    keys), the server may keep its own records of your IP address, your contacts keep their
    copies, and the app itself stays installed.
  - Wiping data while being forced to unlock may carry legal risk where you live.
  - A wipe is detectable by someone who knows how Zignal works: two wallets' files normally
    exist, and afterwards only one does.
  - If the app is closed or the phone switched off during a wipe, the real wallet's database
    stays on the phone (its seed is already gone) until the decoy opens again, with the
    duress or the panic PIN, which finishes the wipe. Only if the app stops in the instant
    between wiping the vault slot and recording that a wipe is under way does it stay until
    the panic PIN is entered again.
  - Opening the decoy never waits for the clean-up: a wallet that is still stopping is
    waited for in the background, after the decoy is on screen.
  - Before the decoy shows, a panic unlock saves the profile files once more than other
    unlocks do, and any profile takes longer to open the more it holds. Every unlock now
    takes at least 0.75 seconds from the accepted PIN to the profile showing, which covers
    both as long as opening stays under that. It hasn't been measured on an iPhone with a
    large profile yet; removing the extra save is still planned.
- **The panic PIN leaves a trace:** it destroys the real profile and keeps the same number of
  profile files, but the real profile's wallet files are deleted without a replacement.
  Someone examining the phone's files can then see that only the open profile has a wallet.
  Many phones look like that anyway (a profile's wallet only appears once it's opened), but
  next to a decoy wallet created minutes earlier it can suggest a wipe. A fix is planned.
- **PINs against a forensic copy:** the vault and the device key are sealed by keys in this
  iPhone's Secure Enclave (P-256 with ML-KEM-1024 on iOS 26 and later), so a copy of the Keychain taken off the phone can't be opened
  anywhere else, and the PINs can't be guessed offline from it. Tools that can run code as
  Zignal on the unlocked phone could still open the seal (see PIN strength). Debug builds on
  a device without a Secure Enclave (some Simulators) keep the sealing key in the Keychain
  instead; release builds refuse to set up there.
- **Wrong-PIN wait after a restart:** restarting the phone during a wait can start the wait
  over. It never ends it early.
- **Recovery words on screen:** they're hidden while the screen is recorded, mirrored or
  shared. iOS can't block screenshots or stop a camera pointed at the screen: after a
  screenshot the app warns you to delete it, and nothing can detect a camera.
- **One phrase, two roles:** a profile's 24-word phrase is both its wallet seed and its
  messaging identity. Anyone with the words can spend the funds and pose as you to your
  contacts, though they can't read past messages. In chats from before build 8 they would
  even show the same safety number; a build 8 chat they start has a new one.
- **First message of a chat:** in build 8 it is protected by keys made for that one invite,
  erased once it is used or its 7 days end, so a phone seized later can't open it. In chats
  from before build 8 its forward secrecy rests on the weekly rotation of signed prekeys.
  From the first reply on, the Double Ratchet applies.
- **Unused invites:** a build 8 invite works for 7 days of the chain's time, and its keys are
  erased then; a phone stops accepting it an hour before, so the first message can still
  arrive in time. Whoever uses an invite first becomes that contact. Show an invite only to
  the person it's for, and compare safety numbers in person before trusting a chat. An
  invite made by a version before build 8 is refused.
- **Starting a chat:** only one person needs to scan. In build 8, if both scan each other's
  invite, both chats work; the one that isn't used is erased after 7 days. (Before build 8
  this broke the chat on both phones.) An invite used before is refused, and a new invite from an existing contact
  asks before a new chat starts. A changed invite can't start a chat: everything in it goes
  into the keys.
- **A deleted chat:** Delete only erases this phone's copy; the contact keeps theirs and
  isn't told. Delete and inform contact sends one memo, which costs a fee and shows on chain
  like any message. If that memo doesn't go out, the chat is still gone from this phone and
  the app says the contact wasn't told.
- **Postage can't be taken back.** If someone else used the invite first, the ZEC still goes
  to whoever made the invite, but they can't read the message. Deleting a chat doesn't recall
  a first message the wallet is still sending. Zignal doesn't remember deleted contacts, so
  a new invite from that person is offered postage again. A first message isn't sent again
  once its invite has ended.
- **Two protocols for a while:** chats made before build 8 keep their earlier protection
  (X25519 with ML-KEM-768). After February 8, 2027 nothing is written in them any more. An app
  from before build 13 doesn't know that date: a contact who hasn't updated can still write,
  and you still see it. Neither the last day nor linking changes how past messages were
  protected. A server that lies about the time can't bring that day forward. One that serves a
  whole fake chain, with heights to match, could, on the phones that use it (note 2 in the
  notes for Zcash developers); the same has been true of an invite's seven days.
- **Spam:** anyone with one of your addresses can send you partial messages, or contact
  requests in the older protocol (never shown in the app), for the price of a fee. Zignal's
  core keeps at most 32 requests and 64 incomplete messages, dropping the oldest first.
- **NU7:** NU7 activated on mainnet at block 3,543,405 on November 6, 2026, at 02:34 UTC.
  - The Zecathon build (`zecathon-final`) uses SDK 3.0.0's prebuilt library, so it
    stops syncing and can't send after that.
  - ECC's SDK ends support at NU7. Its final release, 4.0.0, doesn't include NU7, and
    development continues in the ZODL Swift Wallet SDK (AGPL-3.0, with a commercial licence).
  - Zignal chose to keep its own MIT fork in `vendor/`: SDK 3.0.0's Swift code with Zignal's
    two fixes, and its Rust layer rebuilt on librustzcash's NU7 releases.
  - That update is on `nu7`, changing only the SDK in `vendor/` (and the README), and on
    `dev`. It is tagged `zecathon-nu7` and was tested on mainnet after activation.
  - The light server you use must run NU7-ready software (Zebra 7.0.0 or later), or syncing
    stops until it does.
- **NU8:** NU8 activated on mainnet at block 3,685,000 on December 17, 2026.
  - Zignal versions from before `cb38171` stop syncing at that block and can't send.
    Updating fixes it, and nothing is lost.
  - Tested past activation on an iPhone: syncing, and messages sent and received.
  - Since build 11 the library also knows version 7 transactions, NU8's new format. Zignal's
    own messages and payments are version 6. Receiving ZEC sent in a version 7 transaction
    hasn't been tested.
  - NU8 closes the Sapling pool to new deposits. Zignal uses only the current shielded pool,
    so nothing changes for it.
  - The light server you use must run NU8-ready software, or syncing stops until it does.
- **NU9:** the next planned upgrade. Its developers aim for January 2027; as of January 1, 2027
  the [draft](https://github.com/zcash/zips/pull/1629) had no height yet, for testnet or
  mainnet. It is planned to replace the proofs of the shielded pool Zignal uses with
  post-quantum ones (Hinoki).
  - Before it activates, Zignal needs a Zcash library that knows it, or syncing and sending
    stop there until the app is updated. Since build 13 the app says so when that happens:
    "Update Zignal to keep chatting". Nothing is deleted, and chats stay readable.
  - On January 1 the library Zignal builds on (librustzcash) didn't know NU9 yet. A prototype
    exists in other repositories; we have read it and not run it.
  - **Cost.** In that prototype the smallest payment is quoted at 64,000 zatoshis (160 logical
    actions at 400 each), against 2,000 for a short Zignal message today. Most of it stands for
    the new proof, which is about 71 kB. The numbers are test estimates and not decided. At
    that quote 0.01 ZEC would pay for about 15 messages instead of 500. We said so on the
    [draft](https://github.com/zcash/zips/pull/1605).
  - **Messages carry no ZEC.** The prototype's wallet code refuses a payment of zero. We asked
    whether that stays:
    [zakura-core/wallet-libraries#757](https://github.com/zakura-core/wallet-libraries/issues/757).
  - **Longer messages.** In the prototype a payment has one output for the contact, so one memo.
    Every output will also carry 1,690 extra bytes, but the draft's own example fills them with
    the note's post-quantum key exchange, so they are not simply room for text. A message that
    takes several memos today, like a chat's first one, would then need the fee of more than
    one payment.
  - A wallet will move its balance to a new kind of key once. In the prototype the first
    payment can do that, so it needs no step of its own.
  - Details, with where each number is from:
    [note 11](docs/NOTES-FOR-ZCASH-DEVELOPERS.md#11-before-nu9-what-an-app-that-sends-memos-can-do-now).
- **20-second blocks (ZIP 223):** planned for a later upgrade, NU7.1, which was reported to
  have rough consensus on December 1, 2026. We found no activation date as of December 23,
  so blocks stay 25 seconds apart for now. Before it activates, Zignal needs a Zcash library
  that knows that upgrade (or sending stops working) and the height clock's new block
  spacing (or block times drift by about a day every four days). The restore screen's height
  check already allows for 20-second blocks.

## Roadmap

- **The next network upgrade (NU9):** a Zcash library that knows it, before it activates, on
  published librustzcash crates instead of Zignal's copy. For 20-second blocks (ZIP 223): the
  height clock's new spacing, before they activate. Light servers that run other software than
  lightwalletd: ztreamer and Zinder are tested since build 12, Zaino is next. Default servers
  that keep working when lightwalletd's support ends, and that accept Tor.
- **SQLite.swift:** the one Swift package build 12 left where it was (0.16.0); its newer
  versions change how it is used and need their own test.
- **Syncing over Tor:** measure first how long block downloads take over Tor, then decide.
  Until then, a VPN or your own server hides your IP address while syncing.
- **Hide which transactions the wallet reads.** Two ways are being measured: cover fetches,
  where the wallet also fetches other shielded transactions from the same blocks, in random
  order and after a random delay, so the server can't tell which one it wanted; and private
  retrieval, where the server can't see which transaction was asked for at all.
- **Length privacy:** an option to pad messages to fixed memo counts, so the fee doesn't show
  how long a message was.
- **Hardening from the reviews:** a memo header that shows less to a viewing key; unused
  invites that can be revoked before their 7 days end; a sign when a contact resets a chat;
  PIN rules that keep the three PINs apart; a panic wipe that leaves the wallet folder looking the same, without
  the extra save; a notice when the Secure Enclave seal can't be made.
- **Notes from other wallets:** show the text memos other wallets attach to the ZEC they send
  you, read-only and labelled "sender not verified", with no links.
- **Contact requests:** start a chat with any Zignal user from their shielded address, with a
  requests inbox, accept and block. QR invites stay for meeting in person.
- **Faster restores and builds:** more checkpoints between June and November 2026, and the
  SDK's library published with each release so building the app doesn't need Rust.
- **Later:** Android.

## Development log

Milestones. Every commit is in the git history and every change since the Zecathon
submission in [CHANGELOG.md](CHANGELOG.md).

| Date | Commit | Milestone |
|---|---|---|
| 2026-10-06 | `7339654` | Protocol v0.2: Python reference and Rust core with byte-exact test vectors |
| 2026-10-07 | `2ca7515` | Swift bindings (UniFFI) and the iOS app on the Zcash Swift SDK |
| 2026-10-19 | `df8bd04` | Real messages on mainnet: a wallet per profile, invites, delivery status |
| 2026-10-25 | `1ccba0e` | Panic PIN: the three-slot vault |
| 2026-10-26 | `7b350bf` | Wallets really stop on lock: the Zcash SDK vendored with two fixes |
| 2026-10-28 | `462335c` | Zecathon submission (`zecathon-final`) |
| 2026-11-01 | `829ecb0` | NU7: the SDK's Rust layer built from source on the NU7 crates |
| 2026-11-11 | `adbf62f` | PIN vault and device key sealed by the Secure Enclave |
| 2026-11-21 | `5bb6e53` | License: AGPL-3.0-only (earlier versions stay MIT or Apache-2.0) |
| 2026-11-21 | `c1ef831` | Tor on for new profiles |
| 2026-11-22 | `e94d312` | Private testing on TestFlight (tag `private-testing-1`) |
| 2026-11-26 | `b650f2d` | The height clock instead of the phone's date |
| 2026-11-26 | `6853f15` | Release `private-testing-5` |
| 2026-12-03 | `1c75271` | Contact names; "Tap to send again" can't pay twice |
| 2026-12-09 | `aca4ec2` | The Tor library on arti 0.44; release `private-testing-6` |
| 2026-12-15 | `81f7654` | "Tap to send again" on a later day; date, memos and status on every message |
| 2026-12-15 | `cb38171` | Ready for NU8, on Zignal's public copy of librustzcash |
| 2026-12-15 | `c225c56` | Release `private-testing-7` |
| 2026-12-17 | `7166f67` | Build 8 core: protocol v0.4 (P-521 with ML-KEM-1024) beside v0.3 |
| 2026-12-17 | `2215a93` | Build 8 in the app: every new chat on v0.4; delete chat; linking old chats |
| 2026-12-18 | `c72659a` | Docs for build 8 and NU8; release `private-testing-8` |
| 2026-12-20 | `de7e5b1` | Post-quantum seal on the phone: P-256 with ML-KEM-1024 in the Secure Enclave |
| 2026-12-20 | `e9ca2cd` | Docs for build 9; release `private-testing-9` |
| 2026-12-22 | `1bfafe5` | The standard fee of 1,000 zatoshis per action (ZIP 2009) |
| 2026-12-22 | `19f0e28` | Fixes from the outside review of build 9 |
| 2026-12-23 | `0519392` | Postage: ZEC for a new contact's first replies |
| 2026-12-23 | `851cd17` | A Cancel button on every question before a lasting step; release `private-testing-10` |
| 2026-12-25 | `9d23ee7` | The wallet library on librustzcash 0.26 with arti 0.49 |
| 2026-12-25 | `50de063` | Fixes from the outside review of build 10 |
| 2026-12-28 | `7d7cd64` | The app says when the Zcash network looks paused |
| 2026-12-28 | `5bf2710` | A short message when the server can't be reached; release `private-testing-11` follows with its docs |
| 2026-12-29 | `b49bfab` | A message's transaction no longer shows a large balance; "not found" over Tor goes by the server's code |
| 2026-12-29 | `dec7c29` | The app says when private payments look frozen, and suggests a new invite in older chats |
| 2026-12-30 | `d86686a` | 14 Swift packages brought up to date |
| 2026-12-30 | `b9e6119` | Blocks are asked for only up to the newest one, so ztreamer and Zinder servers work; release `private-testing-12` follows with its docs |
| 2026-12-31 | `2680a3a` | Older chats get a last day; the app says when it needs an update |
| 2026-12-31 | `ccec564` | A refused message never counts as sent because of a server's words; `curve25519-dalek` 4.1.4; release `private-testing-13` follows with its docs |

## Credits

Zignal's own code is everything in this repository except `vendor/`. It builds on these
libraries:

- **Zcash Swift SDK** ([ZcashLightClientKit](https://github.com/zcash/zcash-swift-wallet-sdk),
  MIT, Znewco, Inc. (Zcash Open Development Lab), maintained in the `zcash` GitHub
  organization): wallet sync, keys, addresses and transactions. Release 3.0.0 is
  included in `vendor/` under its own MIT license, with Zignal's two fixes (and six more
  changes since the Zecathon submission) and its Rust layer rebuilt on librustzcash 0.26, all
  listed in `ZIGNAL-PATCHES.md`. It includes
  **[librustzcash](https://github.com/zcash/librustzcash)** (MIT/Apache-2.0) and
  **[arti](https://gitlab.torproject.org/tpo/core/arti)** (Tor in Rust, MIT/Apache-2.0).
- **RustCrypto** crates: `p521`, `ml-kem`, `chacha20poly1305`, `hkdf`, `hmac`, `sha2`, `argon2`.
- **dalek-cryptography**: `x25519-dalek`, `ed25519-dalek`.
- **`bip39`** crate for recovery phrases.
- **[UniFFI](https://github.com/mozilla/uniffi-rs)** (Mozilla, MPL-2.0) for the Swift
  bindings.
- **Python `cryptography`** for the reference implementation.
- **Apple frameworks:** SwiftUI, VisionKit (QR scanning), Core Image (QR codes).
- **Protocol design:** the handshake and ratchet follow the PQXDH and Double Ratchet
  specifications published by Signal. No code was taken from Signal.
- **Public lightwalletd servers** run by zec.rocks, Stardust and Cake Wallet, used as defaults.
- **AI assistance:** built with help from Claude (Anthropic); commits list it as co-author.

## License

Zignal's own code (everything in this repository except `vendor/`) is licensed under the GNU
Affero General Public License, version 3 only (`AGPL-3.0-only`): see [LICENSE](LICENSE).

```text
Zignal: end-to-end encrypted messaging carried inside Zcash shielded transactions
Copyright (C) 2026 The Zignal authors

This program is free software: you can redistribute it and/or modify it under the terms of
the GNU Affero General Public License as published by the Free Software Foundation, version 3.

This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See
the GNU Affero General Public License for more details.
```

- **In short** (the license itself is what counts): anyone may use, study, change and share
  this code. Whoever shares it, changed or not, must pass on the source under this same
  license; whoever lets people use a changed version over a network must offer them its
  source too.
- **`vendor/zcash-swift-wallet-sdk/`** keeps its own MIT license, Zignal's changes to it
  included.
- **Earlier versions:** everything published before commit `5bb6e53` (the tags
  `zecathon-final` and `zecathon-nu7`, the `nu7` branch, and all commits up to `1341797`) was
  published under the MIT license or the Apache License 2.0, at your option, and stays under
  those terms. Their license files are in the repository's history.
- **Other terms:** the Zignal authors can also release Zignal's own code under other terms,
  and do so for any build they distribute through Apple (TestFlight, the App Store). Code
  from other people can be added only under an agreement that keeps this possible. There
  isn't one yet, so please open an issue before sending code.
