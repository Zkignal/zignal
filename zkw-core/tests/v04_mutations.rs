//! Damage tests for what build 8 reads from outside: invites and memos with one bit changed,
//! cut short or made longer. Nothing may crash, nothing damaged may start a chat or show text
//! that was not sent, and damage must not use up the real invite or message.
//! (Optimized builds try every position; unoptimized builds try a sample, to stay quick.)

use zkw_core::both::invite_info;
use zkw_core::v04::invite::Identity;
use zkw_core::v04::session::{Event, EventKind, Inbox};

const T0: u64 = 1_800_000_000;
/// Try every `n`th position: `fast` in optimized builds, `slow` otherwise.
fn every(fast: usize, slow: usize) -> usize {
    if cfg!(debug_assertions) { slow } else { fast }
}
fn identity(n: u8) -> Identity {
    Identity::from_seed(&[n; 32]).unwrap()
}
fn address(n: u8) -> Vec<u8> {
    vec![b'a' + n; 106]
}
fn deliver(to: &mut Inbox, memos: &[Vec<u8>], now: u64) -> Vec<Event> {
    memos.iter().filter_map(|m| to.receive(m, now)).collect()
}
/// Saves and loads: the loaded copy holds no half-received messages.
fn reload(inbox: &Inbox, n: u8) -> Inbox {
    Inbox::import_value(identity(n), &inbox.export_value().unwrap()).unwrap()
}

#[test]
fn a_damaged_invite_never_starts_a_chat_and_never_uses_up_the_real_one() {
    let (mut a, mut b) = (Inbox::new(identity(1), true), Inbox::new(identity(2), true));
    let invite = a.create_invite(&address(1), T0).unwrap();
    assert_eq!(invite.len(), 1870);

    // cut short or made longer: refused at once
    for len in 0..invite.len() {
        assert!(invite_info(&invite[..len]).is_err());
        assert!(b.start_from_invite(&invite[..len], &address(2), b"hello", T0 + 60).is_err());
    }
    for extra in [1usize, 2, 16, 512] {
        let longer = [invite.clone(), vec![0u8; extra]].concat();
        assert!(invite_info(&longer).is_err());
        assert!(b.start_from_invite(&longer, &address(2), b"hello", T0 + 60).is_err());
    }
    assert_eq!(b.contacts().len(), 0);

    // one bit changed anywhere: the scanner's phone may not notice (keys are just numbers), but
    // the inviter's phone refuses the first message and keeps the invite open
    let (mut tried, mut refused_by_scanner) = (0u32, 0u32);
    for at in (0..invite.len()).step_by(every(3, 60)) {
        let mut damaged = invite.clone();
        damaged[at] ^= 1 << (at % 8);
        tried += 1;
        match b.start_from_invite(&damaged, &address(2), b"hello", T0 + 60) {
            Err(_) => refused_by_scanner += 1,
            Ok((_, memos)) => {
                assert!(deliver(&mut a, &memos, T0 + 120).is_empty(), "a chat started from an invite damaged at byte {at}");
                a = reload(&a, 1);
            }
        }
        assert_eq!((a.open_invites(), a.contacts().len()), (1, 0), "damage at byte {at} used the invite");
    }
    assert!(tried >= 30);
    println!("damaged invites tried: {tried}; refused when scanned: {refused_by_scanner}; refused by the inviter's phone: {}", tried - refused_by_scanner);

    // the real invite still works
    let mut c = Inbox::new(identity(3), true);
    let (_, memos) = c.start_from_invite(&invite, &address(3), b"the real one", T0 + 600).unwrap();
    assert_eq!(deliver(&mut a, &memos, T0 + 660), vec![Event { kind: EventKind::NewSession, peer: c.my_id().unwrap().to_vec(), data: b"the real one".to_vec() }]);
}

#[test]
fn a_damaged_first_message_never_starts_a_chat_and_never_uses_up_the_invite() {
    let (mut a, mut b) = (Inbox::new(identity(1), true), Inbox::new(identity(2), true));
    let invite = a.create_invite(&address(1), T0).unwrap();
    let (_, memos) = b.start_from_invite(&invite, &address(2), b"hello", T0 + 60).unwrap();
    // five memos, each one full: a first message has no filler that a key does not protect
    assert_eq!(memos.iter().map(|m| u16::from_be_bytes([m[23], m[24]])).collect::<Vec<_>>(), vec![487; 5]);
    let mut tried = 0u32;
    for memo in 0..memos.len() {
        // every byte of the memo's header, then a sample of the rest
        for at in (0..25).step_by(every(1, 6)).chain((25..512).step_by(every(7, 150))) {
            let mut set = memos.clone();
            set[memo][at] ^= 1 << (at % 8);
            tried += 1;
            assert!(deliver(&mut a, &set, T0 + 120).is_empty(), "a chat started from a first message damaged in memo {memo} at byte {at}");
            assert_eq!((a.open_invites(), a.contacts().len()), (1, 0), "damage in memo {memo} at byte {at} used the invite");
            a = reload(&a, 1);
        }
    }
    assert!(tried >= 40);
    println!("damaged first messages tried: {tried}; all refused");
    // the real one still starts the chat
    assert_eq!(deliver(&mut a, &memos, T0 + 180), vec![Event { kind: EventKind::NewSession, peer: b.my_id().unwrap().to_vec(), data: b"hello".to_vec() }]);
}

#[test]
fn a_damaged_message_never_shows_wrong_text_and_never_uses_up_the_real_one() {
    let (mut a, mut b) = (Inbox::new(identity(1), true), Inbox::new(identity(2), true));
    let invite = a.create_invite(&address(1), T0).unwrap();
    let (a_id, memos) = b.start_from_invite(&invite, &address(2), b"hello", T0 + 60).unwrap();
    let b_id = deliver(&mut a, &memos, T0 + 120)[0].peer.clone();
    let (mut tried, mut harmless) = (0u32, 0u32);
    for at in (0..512usize).step_by(every(1, 9)) {
        for bit in [0u8, 7] {
            let now = T0 + 200 + at as u64;
            let text = format!("message for byte {at}");
            let memo = b.send_text(&a_id, text.as_bytes(), now).unwrap().remove(0);
            let real = Event { kind: EventKind::Message, peer: b_id.clone(), data: text.into_bytes() };
            let mut damaged = memo.clone();
            damaged[at] ^= 1 << bit;
            tried += 1;
            match a.receive(&damaged, now) {
                // Read as sent, and then it is a repeat. Only two things in a memo are outside the
                // keys' protection: the number that memos of one message share (bytes 15 to 22), and
                // random filler after the content when a message does not fill its memo.
                Some(event) => {
                    assert!((15..23).contains(&at) || at >= 25 + usize::from(u16::from_be_bytes([memo[23], memo[24]])), "damage at byte {at} was accepted");
                    assert_eq!(event, real, "damage at byte {at} changed what was shown");
                    assert_eq!(a.receive(&memo, now), None);
                    harmless += 1;
                }
                None => assert_eq!(a.receive(&memo, now), Some(real), "damage at byte {at} used up the real message"),
            }
        }
    }
    println!("damaged messages tried: {tried}; refused: {}; in the message number or filler, read as sent: {harmless}", tried - harmless);
    // the chat is still in step both ways
    let memos = a.send_text(&b_id, b"all good", T0 + 9000).unwrap();
    assert_eq!(deliver(&mut b, &memos, T0 + 9000), vec![Event { kind: EventKind::Message, peer: a_id.clone(), data: b"all good".to_vec() }]);
}
