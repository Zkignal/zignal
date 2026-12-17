//! The build 8 inbox, Rust against Rust: an invite is made, a chat starts, messages go back and
//! forth, a chat is deleted, an invite ends. Sizes are checked against the spec's numbers.

use zkw_core::v04::invite::{Identity, INVITE_LIFE_S};
use zkw_core::v04::session::{Event, EventKind, Inbox, SPARE_SESSION_TTL_S};

const T0: u64 = 1_800_000_000;

fn profile(n: u8) -> Inbox {
    Inbox::new(Identity::from_seed(&[n; 32]).unwrap(), true)
}
fn address(n: u8) -> Vec<u8> {
    vec![b'a' + n; 106]
}
/// Feeds memos to an inbox and returns what came out.
fn deliver(to: &mut Inbox, memos: &[Vec<u8>], now: u64) -> Vec<Event> {
    memos.iter().filter_map(|m| to.receive(m, now)).collect()
}
/// Two profiles with a chat started by `b` from `a`'s invite. Returns (a, b, a's id, b's id).
fn chat() -> (Inbox, Inbox, Vec<u8>, Vec<u8>) {
    let (mut a, mut b) = (profile(1), profile(2));
    let invite = a.create_invite(&address(1), T0).unwrap();
    let (a_id, memos) = b.start_from_invite(&invite, &address(2), b"hello", T0 + 60).unwrap();
    let events = deliver(&mut a, &memos, T0 + 120);
    assert_eq!(events.len(), 1);
    let b_id = events[0].peer.clone();
    (a, b, a_id, b_id)
}

#[test]
fn an_invite_starts_a_chat_and_messages_go_both_ways() {
    let (mut a, mut b) = (profile(1), profile(2));
    let invite = a.create_invite(&address(1), T0).unwrap();
    assert_eq!(a.open_invites(), 1);
    let (a_id, memos) = b.start_from_invite(&invite, &address(2), b"hello", T0 + 60).unwrap();
    assert_eq!(a_id, a.my_id().unwrap().to_vec());

    let events = deliver(&mut a, &memos, T0 + 120);
    assert_eq!(events, vec![Event { kind: EventKind::NewSession, peer: b.my_id().unwrap().to_vec(), data: b"hello".to_vec() }]);
    let b_id = events[0].peer.clone();
    assert_eq!(a.open_invites(), 0, "a used invite is kept");
    assert_eq!((a.contacts(), b.contacts()), (vec![b_id.clone()], vec![a_id.clone()]));
    assert_eq!(a.active(&b_id).unwrap().peer_address(), address(2).as_slice());
    assert_eq!(b.active(&a_id).unwrap().peer_address(), address(1).as_slice());
    assert_eq!(a.active(&b_id).unwrap().safety_number(), b.active(&a_id).unwrap().safety_number());
    assert_eq!(a.active(&b_id).unwrap().safety_number().len(), 12 * 5 + 11);
    assert!(b.active(&a_id).unwrap().i_started() && !a.active(&b_id).unwrap().i_started());

    for i in 0..40u64 {
        let now = T0 + 200 + i * 60;
        let text = format!("message number {i}").into_bytes();
        let (from, to, to_id, from_id) = if i % 2 == 0 { (&mut a, &mut b, &b_id, &a_id) } else { (&mut b, &mut a, &a_id, &b_id) };
        let memos = from.send_text(to_id, &text, now).unwrap();
        assert_eq!(memos.len(), 1);
        assert!(memos.iter().all(|m| m.len() == 512));
        assert_eq!(deliver(to, &memos, now), vec![Event { kind: EventKind::Message, peer: from_id.clone(), data: text }]);
        // the same memo a second time is not shown again
        assert!(deliver(to, &memos, now).is_empty());
    }
    // Each side counts a new secret when it starts its next sending chain, so the one that
    // received last can be ahead by the pair it has just mixed in.
    let (ma, mb) = (a.active(&b_id).unwrap().mixes(), b.active(&a_id).unwrap().mixes());
    assert!(ma > 0 && mb > 0, "no renewal after 40 messages");
    assert!(ma.abs_diff(mb) <= 2, "the two sides drifted apart: {ma} and {mb}");
}

#[test]
fn sizes_match_the_spec() {
    let (mut a, mut b) = (profile(1), profile(2));
    let invite = a.create_invite(&address(1), T0).unwrap();
    assert_eq!(invite.len(), 1870);
    // first message: 5 memos with up to 318 bytes of text
    let (_, memos) = b.start_from_invite(&invite, &address(2), &[b'x'; 318], T0).unwrap();
    assert_eq!(memos.len(), 5);
    let invite2 = a.create_invite(&address(1), T0).unwrap();
    let (_, memos) = profile(3).start_from_invite(&invite2, &address(3), &[b'x'; 319], T0).unwrap();
    assert_eq!(memos.len(), 6);
    // later messages: 362 bytes of text fit one memo
    let invite3 = a.create_invite(&address(1), T0).unwrap();
    let (_, memos) = profile(4).start_from_invite(&invite3, &address(4), b"hi", T0).unwrap();
    let first = deliver(&mut a, &memos, T0);
    let b_id = first[0].peer.clone();
    assert_eq!(a.send_text(&b_id, &[b'y'; 362], T0).unwrap().len(), 1);
    assert_eq!(a.send_text(&b_id, &[b'y'; 363], T0).unwrap().len(), 2);
}

#[test]
fn a_long_message_arrives_whole_in_any_order() {
    let (mut a, mut b, a_id, b_id) = chat();
    let text: Vec<u8> = (0..3000u32).map(|i| (i % 251) as u8).collect();
    let mut memos = b.send_text(&a_id, &text, T0 + 300).unwrap();
    assert_eq!(memos.len(), 7);
    memos.reverse();
    let (last, rest) = memos.split_last().unwrap();
    assert!(deliver(&mut a, rest, T0 + 400).is_empty(), "a message was shown before all its memos arrived");
    assert_eq!(a.receive(last, T0 + 400), Some(Event { kind: EventKind::Message, peer: b_id, data: text }));
}

#[test]
fn an_invite_has_seven_days_and_the_sender_stops_an_hour_early() {
    let (mut a, mut b) = (profile(1), profile(2));
    let invite = a.create_invite(&address(1), T0).unwrap();
    let end = T0 + INVITE_LIFE_S;
    assert_eq!(INVITE_LIFE_S, 7 * 86_400);
    assert!(b.start_from_invite(&invite, &address(2), b"late", end - 59 * 60).is_err(), "used with 59 minutes left");
    assert!(b.start_from_invite(&invite, &address(2), b"late", end + 1).is_err(), "used after its end");
    assert!(b.contacts().is_empty(), "a refused start left a chat behind");
    let (_, memos) = b.start_from_invite(&invite, &address(2), b"in time", end - 61 * 60).unwrap();
    // mined in the invite's last second: read
    assert_eq!(deliver(&mut a, &memos, end).len(), 1);

    // mined a second after the end: not read, and the invite's keys are gone
    let (mut c, mut d) = (profile(3), profile(4));
    let invite = c.create_invite(&address(3), T0).unwrap();
    let (_, memos) = d.start_from_invite(&invite, &address(4), b"in time", T0 + 100).unwrap();
    assert!(deliver(&mut c, &memos, T0 + INVITE_LIFE_S + 1).is_empty());
    assert_eq!(c.open_invites(), 0);
    assert!(c.contacts().is_empty());

    // an unused invite goes at its end too, on a sync with nothing in it
    let mut e = profile(5);
    e.create_invite(&address(5), T0).unwrap();
    e.expire(T0 + INVITE_LIFE_S);
    assert_eq!(e.open_invites(), 1);
    e.expire(T0 + INVITE_LIFE_S + 1);
    assert_eq!(e.open_invites(), 0);
}

#[test]
fn one_invite_makes_one_contact() {
    let (mut a, mut b, mut c) = (profile(1), profile(2), profile(3));
    let invite = a.create_invite(&address(1), T0).unwrap();
    let (_, from_b) = b.start_from_invite(&invite, &address(2), b"first", T0 + 10).unwrap();
    let (_, from_c) = c.start_from_invite(&invite, &address(3), b"second", T0 + 20).unwrap();
    assert_eq!(deliver(&mut a, &from_b, T0 + 30).len(), 1);
    assert!(deliver(&mut a, &from_c, T0 + 40).is_empty(), "an invite was used twice");
    assert!(deliver(&mut a, &from_b, T0 + 50).is_empty(), "a first message was shown twice");
    assert_eq!(a.contacts().len(), 1);
    // a profile can't use its own invite
    let own = a.create_invite(&address(1), T0).unwrap();
    assert!(a.start_from_invite(&own, &address(1), b"me", T0 + 10).is_err());
}

#[test]
fn both_people_using_each_others_invite_end_on_one_chat() {
    let (mut a, mut b) = (profile(1), profile(2));
    let (a_invite, b_invite) = (a.create_invite(&address(1), T0).unwrap(), b.create_invite(&address(2), T0).unwrap());
    let (b_id, to_b) = a.start_from_invite(&b_invite, &address(1), b"from a", T0 + 10).unwrap();
    let (a_id, to_a) = b.start_from_invite(&a_invite, &address(2), b"from b", T0 + 10).unwrap();
    assert_eq!(deliver(&mut b, &to_b, T0 + 20)[0].data, b"from a".to_vec());
    assert_eq!(deliver(&mut a, &to_a, T0 + 20)[0].data, b"from b".to_vec());
    assert_eq!((a.sessions_with(&b_id), b.sessions_with(&a_id)), (2, 2));
    assert_eq!((a.contacts().len(), b.contacts().len()), (1, 1));

    let talk = |a: &mut Inbox, b: &mut Inbox, start: u64, rounds: u64| {
        for i in 0..rounds {
            let now = start + i * 30;
            let text = format!("turn {i}").into_bytes();
            let memos = if i % 2 == 0 { a.send_text(&b_id, &text, now) } else { b.send_text(&a_id, &text, now) }.unwrap();
            let got = if i % 2 == 0 { deliver(b, &memos, now) } else { deliver(a, &memos, now) };
            assert_eq!(got.len(), 1, "a message was not read at turn {i}");
            assert_eq!(got[0].data, text);
        }
    };
    talk(&mut a, &mut b, T0 + 100, 12);
    assert_eq!((a.sessions_with(&b_id), b.sessions_with(&a_id)), (2, 2), "the second chat went before its 7 days");

    // the unused chat is erased after 7 days; the other carries on
    let later = T0 + 20 + SPARE_SESSION_TTL_S + 60;
    talk(&mut a, &mut b, later, 6);
    assert_eq!((a.sessions_with(&b_id), b.sessions_with(&a_id)), (1, 1));
    assert_eq!(a.active(&b_id).unwrap().safety_number(), b.active(&a_id).unwrap().safety_number());
}

#[test]
fn delete_erases_the_chat_and_sends_nothing() {
    let (mut a, mut b, a_id, b_id) = chat();
    assert!(a.remove_contact(&b_id));
    assert!(a.contacts().is_empty());
    assert!(!a.remove_contact(&b_id), "a contact was removed twice");
    assert!(a.send_text(&b_id, b"after", T0 + 500).is_err());
    // what the other person sends afterwards is not read
    let memos = b.send_text(&a_id, b"are you there", T0 + 600).unwrap();
    assert!(deliver(&mut a, &memos, T0 + 600).is_empty());
    assert!(a.contacts().is_empty());
    // the other phone was told nothing
    assert_eq!(b.contacts().len(), 1);
}

#[test]
fn delete_and_tell_them_shows_closed_on_the_other_phone() {
    let (mut a, mut b, a_id, b_id) = chat();
    let memos = a.close_chat(&b_id, T0 + 500).unwrap();
    assert_eq!(memos.len(), 1, "the notice should cost one memo");
    assert!(a.contacts().is_empty());
    assert_eq!(deliver(&mut b, &memos, T0 + 510), vec![Event { kind: EventKind::Closed, peer: a_id.clone(), data: Vec::new() }]);
    // a reply after that is not read by the one who deleted
    let memos = b.send_text(&a_id, b"ok", T0 + 600).unwrap();
    assert!(deliver(&mut a, &memos, T0 + 600).is_empty());
    assert!(a.close_chat(&b_id, T0 + 700).is_err());
}

#[test]
fn memos_that_are_not_build_8_are_ignored() {
    let (mut a, mut b, a_id, _b_id) = chat();
    let good = b.send_text(&a_id, b"hello again", T0 + 300).unwrap().remove(0);
    let mut todays = good.clone();
    todays[3] = 2; // today's protocol version
    assert!(a.receive(&todays, T0 + 300).is_none());
    assert!(a.receive(&[0u8; 512], T0 + 300).is_none());
    assert!(a.receive(&good[..511], T0 + 300).is_none());
    assert!(a.receive(&[], T0 + 300).is_none());
    let mut other_kind = good.clone();
    other_kind[4] = 0x01; // the removed cold-contact request
    assert!(a.receive(&other_kind, T0 + 300).is_none());
    assert_eq!(a.receive(&good, T0 + 300).map(|e| e.data), Some(b"hello again".to_vec()));
}

#[test]
fn a_refused_send_changes_nothing() {
    let (mut a, mut b, a_id, b_id) = chat();
    assert!(a.send_text(&[9u8; 67], b"nobody", T0 + 300).is_err());
    assert!(b.send_text(&a_id, &vec![b'z'; 15 * 487], T0 + 300).is_err(), "a text too long for 15 memos was accepted");
    let memos = b.send_text(&a_id, b"still fine", T0 + 310).unwrap();
    assert_eq!(deliver(&mut a, &memos, T0 + 320)[0].data, b"still fine".to_vec());
    let back = a.send_text(&b_id, b"yes", T0 + 330).unwrap();
    assert_eq!(deliver(&mut b, &back, T0 + 340)[0].data, b"yes".to_vec());

    // an address that is empty or too long is refused before anything is made
    let mut c = profile(3);
    let invite = a.create_invite(&address(1), T0).unwrap();
    assert!(c.start_from_invite(&invite, &[], b"hi", T0 + 10).is_err());
    assert!(c.start_from_invite(&invite, &[b'q'; 257], b"hi", T0 + 10).is_err());
    assert!(c.create_invite(&[], T0).is_err());
    assert!(c.create_invite(&[b'q'; 257], T0).is_err());
    assert_eq!(c.open_invites(), 0);
    let (_, memos) = c.start_from_invite(&invite, &address(3), b"hi", T0 + 10).unwrap();
    assert_eq!(deliver(&mut a, &memos, T0 + 20).len(), 1);
}
