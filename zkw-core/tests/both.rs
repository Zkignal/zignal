//! One profile holding chats of both protocols. The saved state in `build7_state.json` was
//! written by the build 7 core as released (commit c225c56), and so were the memos in it that
//! build 7 phones sent after that state was saved. Test seeds only.

use serde_json::{json, Value};
use zkw_core::both::{invite_info, Both, Event, Status};
use zkw_core::session::Event as OldEvent;
use zkw_core::v04::session::{Event as NewEvent, EventKind};
use zkw_core::{Identity, Inbox};

const DAY: u64 = 86_400;

fn fixture() -> Value {
    serde_json::from_str(include_str!("build7_state.json")).unwrap()
}
fn bytes(v: &Value) -> Vec<u8> {
    hex::decode(v.as_str().unwrap()).unwrap()
}
fn memos(v: &Value) -> Vec<Vec<u8>> {
    v.as_array().unwrap().iter().map(bytes).collect()
}
fn load(f: &Value, who: &str) -> Both {
    Both::import(&bytes(&f[who]["seed"]), f[who]["state"].as_str().unwrap()).unwrap()
}
/// Saves the way the app will and loads again.
fn reload(inbox: &Both, seed: &[u8]) -> Both {
    Both::import(seed, &inbox.export().unwrap()).unwrap()
}
fn deliver(to: &mut Both, memos: &[Vec<u8>], now: u64) -> Vec<Event> {
    memos.iter().filter_map(|m| to.receive(m, now)).collect()
}
fn old_text(peer: &[u8], text: &str) -> Event {
    Event::Old(OldEvent::Message { peer: peer.try_into().unwrap(), data: text.as_bytes().to_vec() })
}
fn new_event(kind: EventKind, peer: &[u8], text: &str) -> Event {
    Event::New(NewEvent { kind, peer: peer.to_vec(), data: text.as_bytes().to_vec() })
}
fn addr(c: u8) -> Vec<u8> {
    let mut a = b"u1".to_vec();
    a.extend(std::iter::repeat_n(c, 104));
    a
}

#[test]
fn state_saved_by_build_7_loads_and_reads_what_build_7_phones_send_next() {
    let f = fixture();
    let seed = bytes(&f["alice"]["seed"]);
    let mut alice = load(&f, "alice");
    // the same contacts, addresses and safety numbers that build 7 showed
    assert_eq!(alice.my_old_id(), bytes(&f["alice"]["id"]));
    assert_eq!(alice.my_id().unwrap().len(), 67);
    let known = f["alice"]["contacts"].as_array().unwrap();
    assert_eq!(alice.contacts(), known.iter().map(|c| bytes(&c["id"])).collect::<Vec<_>>());
    for c in known {
        let id = bytes(&c["id"]);
        assert_eq!(alice.contact_address(&id).unwrap(), bytes(&c["address"]));
        assert_eq!(alice.safety_number(&id).unwrap(), c["safety"].as_str().unwrap());
        assert_eq!((alice.status(&id).unwrap(), alice.is_old_chat(&id).unwrap()), (Status::Open, true));
    }

    // what build 7 phones sent after the save: messages in both chats, a three-memo message, and
    // two people using invites alice made before updating (one from before her keys rotated)
    for (i, item) in f["after"].as_array().unwrap().iter().enumerate() {
        let (peer, text, now) = (bytes(&item["peer"]), item["text"].as_str().unwrap(), item["now"].as_u64().unwrap());
        let want = match item["kind"].as_str().unwrap() {
            "message" => old_text(&peer, text),
            _ => Event::Old(OldEvent::NewSession { peer: peer.clone().try_into().unwrap(), data: text.as_bytes().to_vec() }),
        };
        assert_eq!(deliver(&mut alice, &memos(&item["memos"]), now), vec![want], "item {i} from {}", item["from"]);
        assert!(deliver(&mut alice, &memos(&item["memos"]), now + 1).is_empty(), "item {i} was shown twice");
        if item["kind"] == "new" {
            assert_eq!(alice.contact_address(&peer).unwrap(), bytes(&item["address"]));
        }
        // saved as version 2 and loaded again between every step
        alice = reload(&alice, &seed);
    }
    assert_eq!(alice.contacts().len(), 4);

    // alice answers each of them in the old chat, and her old keys still rotate
    let t = f["t_saved"].as_u64().unwrap();
    for id in alice.contacts() {
        let out = alice.send_text(&id, "still here after updating", t + 2 * DAY).unwrap();
        assert_eq!((out.to_address, out.memos.len()), (alice.contact_address(&id).unwrap(), 1));
    }
    assert!(alice.rotate_prekeys_if_due(t + 9 * DAY));
    assert_eq!(reload(&alice, &seed).contacts().len(), 4);
}

#[test]
fn an_old_chat_carries_on_between_two_updated_phones_through_saves() {
    let f = fixture();
    let (a_seed, b_seed) = (bytes(&f["alice"]["seed"]), bytes(&f["bob"]["seed"]));
    let (mut alice, mut bob) = (load(&f, "alice"), load(&f, "bob"));
    let (a_id, b_id) = (bytes(&f["alice"]["id"]), bytes(&f["bob"]["id"]));
    let t = f["t_saved"].as_u64().unwrap();
    for i in 0..30u64 {
        let now = t + 1000 + i * 60;
        let words = format!("updated phones {i}");
        let (from, to, to_id, from_id) = if i % 3 == 0 { (&mut bob, &mut alice, &a_id, &b_id) } else { (&mut alice, &mut bob, &b_id, &a_id) };
        let out = from.send_text(to_id, &words, now).unwrap();
        assert_eq!(deliver(to, &out.memos, now), vec![old_text(from_id, &words)]);
        if i % 4 == 1 {
            alice = reload(&alice, &a_seed);
            bob = reload(&bob, &b_seed);
        }
    }
}

#[test]
fn what_is_saved_is_version_2_and_older_builds_refuse_it() {
    let f = fixture();
    let seed = bytes(&f["alice"]["seed"]);
    let alice = load(&f, "alice");
    let saved = alice.export().unwrap();
    let v: Value = serde_json::from_str(&saved).unwrap();
    assert_eq!(v["v"], 2);
    assert_eq!(v["old"]["v"], 1);
    assert!(v["closed"].as_array().unwrap().is_empty() && v["new"]["sessions"].as_array().unwrap().is_empty());
    // build 7's loader (unchanged in this code) refuses version 2 instead of opening half of it
    assert!(Inbox::import(Identity::from_seed(&seed).unwrap(), &saved).is_err());
    // another profile's seed opens neither version
    let other = bytes(&f["bob"]["seed"]);
    assert!(Both::import(&other, &saved).is_err());
    assert!(Both::import(&other, f["alice"]["state"].as_str().unwrap()).is_err());
    // a profile that never had an old chat
    let fresh = Both::new(&[7u8; 32], 1_797_000_000).unwrap();
    let again = reload(&fresh, &[7u8; 32]);
    assert_eq!((again.my_id().unwrap(), again.my_old_id(), again.contacts().len()), (fresh.my_id().unwrap(), fresh.my_old_id(), 0));
}

#[test]
fn damaged_or_foreign_state_is_refused() {
    let f = fixture();
    let seed = bytes(&f["alice"]["seed"]);
    let alice = load(&f, "alice");
    let good: Value = serde_json::from_str(&alice.export().unwrap()).unwrap();
    let known = hex::encode(&alice.contacts()[0]);
    let new_id = "02".to_string() + &"11".repeat(66);
    let changes: Vec<(&str, Box<dyn Fn(&mut Value)>)> = vec![
        ("no version", Box::new(|v| v["v"] = Value::Null)),
        ("a later version", Box::new(|v| v["v"] = json!(3))),
        ("version 0", Box::new(|v| v["v"] = json!(0))),
        ("no old part", Box::new(|v| v["old"] = Value::Null)),
        ("no new part", Box::new(|v| v["new"] = Value::Null)),
        ("no list of marks", Box::new(|v| v["closed"] = Value::Null)),
        ("a mark for nobody", Box::new(|v| v["closed"] = json!([["ab".repeat(32), "ended"]]))),
        ("an unknown mark", Box::new({ let k = known.clone(); move |v| v["closed"] = json!([[k, "muted"]]) })),
        ("a mark twice", Box::new({ let k = known.clone(); move |v| v["closed"] = json!([[k, "ended"], [k, "ended"]]) })),
        ("replaced by nothing", Box::new({ let k = known.clone(); move |v| v["closed"] = json!([[k, "replaced"]]) })),
        ("replaced by an old chat", Box::new({ let k = known.clone(); move |v| v["closed"] = json!([[k, "replaced", k]]) })),
        ("ended with extra", Box::new({ let k = known.clone(); let n = new_id.clone(); move |v| v["closed"] = json!([[k, "ended", n]]) })),
        ("the old part of another version", Box::new(|v| v["old"]["v"] = json!(2))),
        ("the new part of another profile", Box::new(|v| v["new"]["id"] = json!("02".to_string() + &"22".repeat(66)))),
    ];
    for (what, change) in changes {
        let mut v = good.clone();
        change(&mut v);
        assert!(Both::import(&seed, &v.to_string()).is_err(), "loaded a state with {what}");
    }
    for text in ["", "{", "[]", "null", "7", "\"v\""] {
        assert!(Both::import(&seed, text).is_err());
    }
    // a well-formed mark does load
    let mut v = good.clone();
    v["closed"] = json!([[known, "replaced", new_id]]);
    assert!(Both::import(&seed, &v.to_string()).is_ok());
}

#[test]
fn every_new_invite_is_build_8_and_an_older_invite_is_refused() {
    let f = fixture();
    let (mut alice, mut bob) = (load(&f, "alice"), load(&f, "bob"));
    let t = f["t_saved"].as_u64().unwrap() + DAY;

    let invite = alice.create_invite(&addr(b'n'), t).unwrap();
    let info = invite_info(&invite).unwrap();
    assert_eq!(&invite[..4], b"ZWI2");
    assert_eq!((info.older_version, info.inviter, info.address, info.expiry), (false, alice.my_id().unwrap(), addr(b'n'), Some(t + 7 * DAY)));

    // the invites alice made on build 7 are read, and refused, and refusing changes nothing
    for old in f["unused_invites"].as_array().unwrap() {
        let old = bytes(old);
        let info = invite_info(&old).unwrap();
        assert_eq!((info.older_version, info.inviter, info.expiry), (true, alice.my_old_id(), None));
        let before = bob.export().unwrap();
        assert!(bob.start_from_invite(&old, &addr(b'm'), "hello", t).is_err());
        assert_eq!(bob.export().unwrap(), before);
    }
    for junk in [&b""[..], b"ZWI", b"ZWI3rest", &invite[..invite.len() - 1], &[invite.clone(), vec![0]].concat()] {
        assert!(invite_info(junk).is_err());
        assert!(bob.start_from_invite(junk, &addr(b'm'), "hello", t).is_err());
    }

    // bob scans alice's new invite: a build 8 chat beside their old one
    let (a_new, out) = bob.start_from_invite(&invite, &addr(b'm'), "hello on build 8", t + 60).unwrap();
    assert_eq!((a_new.clone(), out.to_address.clone(), out.memos.len()), (alice.my_id().unwrap(), addr(b'n'), 5));
    let b_new = bob.my_id().unwrap();
    assert_eq!(deliver(&mut alice, &out.memos, t + 120), vec![new_event(EventKind::NewSession, &b_new, "hello on build 8")]);
    assert_eq!(alice.contacts().len(), 3, "carol and bob from before, and bob's new chat");
    assert!(!alice.is_old_chat(&b_new).unwrap());
    assert_eq!(alice.safety_number(&b_new).unwrap(), bob.safety_number(&a_new).unwrap());
    assert_ne!(alice.safety_number(&b_new).unwrap(), alice.safety_number(&bob.my_old_id()).unwrap());
}

/// alice and bob with their old chat and a build 8 chat. Returns (alice, bob, the time).
fn both_chats() -> (Both, Both, u64) {
    let f = fixture();
    let (mut alice, mut bob) = (load(&f, "alice"), load(&f, "bob"));
    let t = f["t_saved"].as_u64().unwrap() + DAY;
    let invite = alice.create_invite(&addr(b'n'), t).unwrap();
    let (_, out) = bob.start_from_invite(&invite, &addr(b'm'), "hello on build 8", t + 60).unwrap();
    assert_eq!(deliver(&mut alice, &out.memos, t + 120).len(), 1);
    (alice, bob, t + 200)
}

#[test]
fn a_replaced_old_chat_is_read_only_and_can_be_deleted_either_way() {
    let (mut alice, mut bob, t) = both_chats();
    let (a_old, b_old, a_new, b_new) = (alice.my_old_id(), bob.my_old_id(), alice.my_id().unwrap(), bob.my_id().unwrap());
    let a_seed = [b'A'; 32];

    // a link goes from an old chat to a new one, between chats that are held
    for (from, to) in [(&b_new, &b_old), (&b_old, &b_old), (&b_new, &b_new), (&a_old, &b_new), (&b_old, &a_new), (&b_old[..31].to_vec(), &b_new)] {
        assert!(alice.link(from, to).is_err());
    }
    assert_eq!(alice.status(&b_old).unwrap(), Status::Open);
    alice.link(&b_old, &b_new).unwrap();
    assert_eq!(alice.status(&b_old).unwrap(), Status::Replaced { by: b_new.clone() });
    assert_eq!(alice.status(&b_new).unwrap(), Status::Open);

    // nothing more is sent in the old chat; the new one works; the mark survives a save
    let before = alice.export().unwrap();
    assert!(alice.send_text(&b_old, "wrong chat", t).is_err());
    assert_eq!(alice.export().unwrap(), before, "a refused send changed the state");
    alice = reload(&alice, &a_seed);
    assert_eq!(alice.status(&b_old).unwrap(), Status::Replaced { by: b_new.clone() });
    assert!(alice.send_text(&b_old, "wrong chat", t).is_err());
    let out = alice.send_text(&b_new, "right chat", t + 10).unwrap();
    assert_eq!(deliver(&mut bob, &out.memos, t + 20), vec![new_event(EventKind::Message, &a_new, "right chat")]);

    // bob has not linked anything: what he still sends in the old chat is shown
    let out = bob.send_text(&a_old, "old chat, from bob", t + 30).unwrap();
    assert_eq!(deliver(&mut alice, &out.memos, t + 40), vec![old_text(&b_old, "old chat, from bob")]);
    assert_eq!(alice.status(&b_old).unwrap(), Status::Replaced { by: b_new.clone() });

    // "Delete and tell them" on the old chat: one memo, bob is told once, both sides stop
    let out = alice.close_chat(&b_old, t + 50).unwrap();
    assert_eq!((out.memos.len(), out.to_address), (1, bob_address_in(&fixture())));
    assert!(alice.status(&b_old).is_err() && !alice.contacts().contains(&b_old));
    assert!(serde_json::from_str::<Value>(&alice.export().unwrap()).unwrap()["closed"].as_array().unwrap().is_empty());
    assert_eq!(deliver(&mut bob, &out.memos, t + 60), vec![Event::Old(OldEvent::Closed { peer: a_old.clone().try_into().unwrap() })]);
    assert!(deliver(&mut bob, &out.memos, t + 61).is_empty());
    assert_eq!(bob.status(&a_old).unwrap(), Status::EndedByContact);
    let before = bob.export().unwrap();
    assert!(bob.send_text(&a_old, "anyone there", t + 70).is_err());
    assert!(bob.close_chat(&a_old, t + 70).is_err(), "told someone who is gone");
    assert_eq!(bob.export().unwrap(), before);
    bob = reload(&bob, &[b'B'; 32]);
    assert_eq!(bob.status(&a_old).unwrap(), Status::EndedByContact);
    // "Delete" on bob's side: nothing is sent, the mark goes with the chat
    assert!(bob.remove_contact(&a_old));
    assert!(!bob.remove_contact(&a_old));
    assert!(bob.status(&a_old).is_err());
    // their build 8 chat is untouched by all of this
    let out = bob.send_text(&a_new, "still talking", t + 80).unwrap();
    assert_eq!(deliver(&mut alice, &out.memos, t + 90), vec![new_event(EventKind::Message, &b_new, "still talking")]);
}

fn bob_address_in(f: &Value) -> Vec<u8> {
    let bob = &f["bob"]["id"];
    bytes(&f["alice"]["contacts"].as_array().unwrap().iter().find(|c| c["id"] == *bob).unwrap()["address"])
}

#[test]
fn a_build_8_chat_the_contact_ended_stops_until_a_new_invite_starts_one() {
    let (mut alice, mut bob, t) = both_chats();
    let (a_new, b_new) = (alice.my_id().unwrap(), bob.my_id().unwrap());
    // bob deletes the build 8 chat and tells alice
    let out = bob.close_chat(&a_new, t).unwrap();
    assert_eq!(out.memos.len(), 1);
    assert!(bob.status(&a_new).is_err());
    assert_eq!(deliver(&mut alice, &out.memos, t + 10), vec![new_event(EventKind::Closed, &b_new, "")]);
    assert_eq!(alice.status(&b_new).unwrap(), Status::EndedByContact);
    assert!(alice.send_text(&b_new, "hello?", t + 20).is_err());
    assert!(alice.close_chat(&b_new, t + 20).is_err());
    alice = reload(&alice, &[b'A'; 32]);
    assert_eq!(alice.status(&b_new).unwrap(), Status::EndedByContact);
    // their old chat is a different chat and is not touched
    assert_eq!(alice.status(&bob.my_old_id()).unwrap(), Status::Open);

    // bob scans a new invite of alice's: the chat with him is open again on alice's phone
    let invite = alice.create_invite(&addr(b'p'), t + 100).unwrap();
    let (_, out) = bob.start_from_invite(&invite, &addr(b'q'), "back again", t + 160).unwrap();
    assert_eq!(deliver(&mut alice, &out.memos, t + 220), vec![new_event(EventKind::NewSession, &b_new, "back again")]);
    assert_eq!(alice.status(&b_new).unwrap(), Status::Open);
    let out = alice.send_text(&b_new, "welcome back", t + 230).unwrap();
    assert_eq!(out.to_address, addr(b'q'));
    assert_eq!(deliver(&mut bob, &out.memos, t + 240), vec![new_event(EventKind::Message, &a_new, "welcome back")]);

    // the other way round: alice ends it, then it is bob (who was told) who scans her new invite
    let out = alice.close_chat(&b_new, t + 300).unwrap();
    assert_eq!(deliver(&mut bob, &out.memos, t + 310), vec![new_event(EventKind::Closed, &a_new, "")]);
    assert_eq!(bob.status(&a_new).unwrap(), Status::EndedByContact);
    let invite = alice.create_invite(&addr(b'r'), t + 400).unwrap();
    let (_, out) = bob.start_from_invite(&invite, &addr(b's'), "third time", t + 460).unwrap();
    assert_eq!(bob.status(&a_new).unwrap(), Status::Open);
    assert_eq!(deliver(&mut alice, &out.memos, t + 520), vec![new_event(EventKind::NewSession, &b_new, "third time")]);
    // plain "Delete" tells nobody: the other side keeps its chat and its status
    assert!(alice.remove_contact(&b_new));
    assert_eq!(bob.status(&a_new).unwrap(), Status::Open);
    let out = bob.send_text(&a_new, "into the void", t + 600).unwrap();
    assert!(deliver(&mut alice, &out.memos, t + 610).is_empty());
}

#[test]
fn memos_of_other_versions_and_junk_are_ignored() {
    let (mut alice, mut bob, t) = both_chats();
    let before = alice.export().unwrap();
    let good = bob.send_text(&alice.my_id().unwrap(), "fine", t).unwrap().memos.remove(0);
    for version in [0u8, 1, 4, 0xFF] {
        let mut memo = good.clone();
        memo[3] = version;
        assert_eq!(alice.receive(&memo, t), None);
    }
    for junk in [vec![], vec![0xFF], vec![0xFF, b'Z', b'W'], vec![0xFF, b'Z', b'W', 3], vec![0u8; 512], vec![0xFF; 512], good[..511].to_vec(), [good.clone(), vec![0]].concat()] {
        assert_eq!(alice.receive(&junk, t), None);
    }
    // a build 8 memo relabelled as an old one, and an old one relabelled as build 8
    let old = bob.send_text(&alice.my_old_id(), "fine too", t).unwrap().memos.remove(0);
    let (mut as_old, mut as_new) = (good.clone(), old.clone());
    as_old[3] = 2;
    as_new[3] = 3;
    assert_eq!((alice.receive(&as_old, t), alice.receive(&as_new, t)), (None, None));
    assert_eq!(alice.export().unwrap(), before, "junk changed the state");
    assert_eq!(alice.receive(&good, t + 1).map(|e| matches!(e, Event::New(_))), Some(true));
    assert_eq!(alice.receive(&old, t + 1).map(|e| matches!(e, Event::Old(_))), Some(true));
}
