# What's new in Zignal: the whole list

Every change worth knowing about, in plain words, newest first. The
[README](../README.md#whats-new) shows the newest eight; nothing is ever removed here.
[CHANGELOG.md](../CHANGELOG.md) has every change in detail, with what was tested.

| Date (2026) | Change |
|---|---|
| Dec 31 | **A refused message never shows as sent because of a server's words.** From an outside review of build 12, which found nothing rated above low and two low findings. When a message is sent again and the server refuses it, Zignal asks the server for the transaction. If that question failed too, the word "already" in the refusal was enough to show the message as sent, though it can also mean a spent note. Now only the server's answer counts; otherwise the message shows as not sent, and sending it again costs no second fee. One encryption package moved to a version without a fault that iPhones never had. (`ccec564`) |
| Dec 31 | **Older chats get a last day, and Zignal says when it needs an update.** Chats from before build 8 become read-only after February 8, 2027: they stay on the phone, and a new invite moves you to the stronger encryption. If the Zcash network moves to rules this version doesn't know, the chat list says "Update Zignal to keep chatting" instead of "Something went wrong"; a server that missed the last upgrade is named as the one that is out of date. An iPhone below iOS 26 is told that Zignal will need iOS 26 before the end of 2027. (`2680a3a`) |
| Dec 30 | **A message no longer shows that the wallet holds a lot.** With more than 0.2 ZEC in one or a few notes, a message's transaction had up to three extra actions, which anyone can count. Change now comes back as one note, so a short message has 2 actions with 0.01 ZEC in the wallet or with 5. To send several messages in a row from one note, tap Prepare once. (`b49bfab`) |
| Dec 30 | **Zignal works with newer light server software.** At the end of every sync, the wallet library asked for blocks that don't exist yet. lightwalletd, which Zignal's default servers run, lets that pass; two newer programs, ztreamer and Zinder, refuse it, so the wallet never got up to date with them. It now asks only for blocks that exist. Over Tor, a transaction the server doesn't know is recognised by the server's code, not by its wording, and when a server turns Tor away, the message says so. (`b49bfab` `dec7c29` `b9e6119`) |
| Dec 30 | **Zignal says when private payments look frozen, and suggests a new invite in older chats.** When an hour of blocks holds no private payment at all, the wallet row says "Private pool paused", and each chat says that a message sent now probably won't go out. A chat from before build 8 suggests a new invite above the message field, for the stronger encryption; "Not now" puts it off for 7 days. 14 of the 21 Swift packages moved to their newest versions. (`dec7c29` `d86686a`) |
| Dec 28 | **Zignal says when the network looks paused, or its server can't be reached.** When no new block has come for 30 minutes, the wallet row says "Network paused" instead of "Up to date", and the chat list says what that means. When the server can't be reached, the row says so in a few words, with what to do in small print. Messages can still be sent during a pause: they wait. (`7d7cd64` `5bf2710`) |
| Dec 25 | **Fixes from an outside review of build 10.** Postage received counts only what can pay for a message. Sending a failed first message again checks that the wallet still covers its postage, and otherwise asks whether to send it without. (`50de063`) |
| Dec 25 | **A current Tor library, and the wallet library on librustzcash 0.26.** Tor moves from arti 0.44 to 0.49, which fixes the security issues this README listed for the older version. Each wallet's database is upgraded once, at the first start. While the wallet is a few blocks behind, its ZEC shows as confirming until it has caught up. (`9d23ee7`) |
| Dec 23 | **Every "are you sure" box shows Cancel.** iOS 26 and later had left the button out when sending postage, starting a chat over, deleting a chat or linking an older one. (`851cd17`) |
| Dec 23 | **Postage for a new contact.** Whoever scans or pastes an invite can add a little ZEC to the chat's first message, about 10, 25 or 50 messages' worth, so the new contact can answer without buying any first. It's off until turned on, asks once more with the amount, and is offered once per new contact. A Zignal invite never asks for ZEC: a code that does is refused with a warning. (`0519392`) |
| Dec 22 | **Messages cost a fifth of what they did.** Zignal pays the network's current standard fee, 1,000 zatoshis per action: 0.00002 ZEC for a one-memo message instead of 0.0001. (`1bfafe5`) |
| Dec 22 | **Fixes from an outside review of build 9.** The most important: a contact could make its own chat with you stop working and its saved data grow. No message, key or ZEC was exposed. (`19f0e28`) |
| Dec 20 | **Post-quantum seal on the phone.** On iOS 26 and later, the PIN vault and the device key are sealed by two keys in the Secure Enclave, P-256 and ML-KEM-1024; opening needs both. Phones that have Zignal move at the next unlock; earlier iOS versions keep the P-256 seal. Network shows which seal the phone uses. The invite screens no longer say that both scanning breaks a chat (build 8 fixed that). (`de7e5b1`) |
| Dec 17 | **Build 8 encryption for every new chat.** New invites and chats use P-521 with ML-KEM-1024 (FIPS 203's largest size), SHA-512, and fresh ML-KEM-1024 secrets mixed into the ratchet as the chat goes on, carried in the memos' spare space. Invite keys are made for one invite and erased once it is used or its 7 days end. Chats made before keep working on the earlier protocol; an invite made by an older version is refused with a message to ask for a new one. (`7166f67` `2215a93`) |
| Dec 17 | **Delete chat.** In Contact info: Delete (erases the chat from this phone and sends nothing) or Delete and inform contact (one memo tells the contact's phone the chat has ended; it then shows it as ended). An old chat can be linked to a new chat with the same person and becomes read-only. The mark is now "Verified in person" and is kept per chat. (`2215a93`) |
| Dec 17 | **NU8 is live.** It activated at mainnet block 3,685,000 on December 17. Zignal synced past it and sent and received messages after it. (`cb38171`) |
| Dec 15 | **Ready for the NU8 network upgrade.** NU8 activates at Zcash mainnet block 3,685,000, expected on December 17, 2026. The wallet library now knows the upgrade, so Zignal keeps syncing and sending after that block; earlier versions stop syncing there until they are updated. A light server that serves no data for the current shielded pool is refused again, a check that had been off since NU7. (`cb38171`) |
| Dec 15 | **"Tap to send again" on a later day writes the message again.** A message's memos carry the day they were written on, and a contact's phone reads them only within a day of it. Once no copy can be mined any more and the day has changed, the text is encrypted again with the new day's tag, so it is read. Every message now shows its date, memo count and status, and a name typed for an invite is saved as it is typed. (`81f7654`) |
| Dec 9 | **The Tor library moves to arti 0.44.** With 0.43, Tor could fail to connect when the Tor network's consensus lacked one line, and Zignal then couldn't reach its server over Tor. (`aca4ec2`) |
| Dec 3 | **Name a contact as the chat starts.** An optional Name field on the Add contact screen, and "Who is this invite for?" on the invite screen. Names stay on the phone and are never sent. (`1c75271`) |
| Dec 3 | **"Tap to send again" can't pay twice after a long pause.** A sent message counts as expired only once the wallet has scanned past the block its transaction expires at. While a copy may still be mined, Send again sends nothing and says it is checking. Nothing runs in the background. (`1c75271`) |
| Dec 3 | **Ready for 20-second blocks** in the restore screen's height check, a robustness test for the Rust core, and a note for Zcash developers on network-wide limits. (`1c75271`) |
| Nov 26 | **A request that can't get through Tor says so.** Notes for Zcash developers. The phone's date no longer decides anything: block times are checked against block height. (`6853f15` `615f969` `b650f2d`) |
| Nov 25 | New-message marks, an optional daily reminder and "Remind me in". Fixes from an outside review. (`72ba91f` `6c01d4d` `d7e1793`) |
| Nov 21 | Tor on for new profiles. Restore from a block height or a date. License: AGPL-3.0-only. (`c1ef831` `4679be2` `5bb6e53`) |
| Nov 1 | NU7 support: the SDK's Rust library built from source on librustzcash's NU7 releases. (`829ecb0` `f66c1c3`) |

## Releases

Each release is a tag on `main`, sent to testers on TestFlight.

| Tag | What it brought |
|---|---|
| `private-testing-11` | Tor and wallet library updates, fixes from the review of build 10, the network-paused and server messages |
| `private-testing-10` | The lower network fee, postage for a new contact, fixes from the review of build 9 |
| `private-testing-9` | The post-quantum seal on the phone |
| `private-testing-8` | Build 8 encryption (P-521 with ML-KEM-1024) for every new chat; Delete chat |
| `private-testing-7` | Ready for NU8; "Tap to send again" on a later day |
| `private-testing-6` | Contact names; the Tor library on arti 0.44 |
| `private-testing-5` | The clock from block height; a clear message when Tor can't connect |
| `private-testing-1` to `private-testing-4` | The first private testing builds: Tor on for new profiles, restore, the privacy policy, the camera off after a scan, new-message marks, reminders |
| `zecathon-final` | The Zecathon submission, October 28, 2026 |
