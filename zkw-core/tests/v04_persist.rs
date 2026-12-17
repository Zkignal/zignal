//! Saving and loading the build 8 inbox: a loaded inbox carries on exactly where the saved one
//! was, and anything that is not a state this code wrote is refused without a crash.

use serde_json::{json, Value};
use zkw_core::v04::invite::Identity;
use zkw_core::v04::session::{Event, EventKind, Inbox};

const T0: u64 = 1_800_000_000;

fn identity(n: u8) -> Identity {
    Identity::from_seed(&[n; 32]).unwrap()
}
fn address(n: u8) -> Vec<u8> {
    vec![b'a' + n; 106]
}
fn deliver(to: &mut Inbox, memos: &[Vec<u8>], now: u64) -> Vec<Event> {
    memos.iter().filter_map(|m| to.receive(m, now)).collect()
}
/// Saves an inbox the way the app will (as text) and loads it again.
fn reload(inbox: &Inbox, n: u8) -> Inbox {
    let text = serde_json::to_string(&inbox.export_value().unwrap()).unwrap();
    Inbox::import_value(identity(n), &serde_json::from_str(&text).unwrap()).unwrap()
}
fn text(peer: &[u8], s: &str) -> Event {
    Event { kind: EventKind::Message, peer: peer.to_vec(), data: s.as_bytes().to_vec() }
}

/// A chat in the middle of everything: key renewal part-way, two messages still on their way to
/// `b`, and an invite of `a`'s that nobody has used yet.
/// Returns (a, b, a's id, b's id, the two late memo sets, the open invite).
fn busy() -> (Inbox, Inbox, Vec<u8>, Vec<u8>, Vec<Vec<Vec<u8>>>, Vec<u8>) {
    let (mut a, mut b) = (Inbox::new(identity(1), true), Inbox::new(identity(2), true));
    let invite = a.create_invite(&address(1), T0).unwrap();
    let (a_id, memos) = b.start_from_invite(&invite, &address(2), b"hello", T0 + 60).unwrap();
    let b_id = deliver(&mut a, &memos, T0 + 120)[0].peer.clone();
    for i in 0..7u64 {
        let now = T0 + 200 + i * 60;
        let (from, to, to_id) = if i % 2 == 0 { (&mut a, &mut b, &b_id) } else { (&mut b, &mut a, &a_id) };
        let memos = from.send_text(to_id, format!("m{i}").as_bytes(), now).unwrap();
        assert_eq!(deliver(to, &memos, now).len(), 1);
    }
    let late = vec![a.send_text(&b_id, b"late one", T0 + 900).unwrap(), a.send_text(&b_id, b"late two", T0 + 960).unwrap()];
    let third = a.send_text(&b_id, b"on time", T0 + 1020).unwrap();
    assert_eq!(deliver(&mut b, &third, T0 + 1080), vec![text(&a_id, "on time")]);
    let open = a.create_invite(&address(3), T0 + 1100).unwrap();
    (a, b, a_id, b_id, late, open)
}

#[test]
fn a_loaded_inbox_carries_on_exactly_where_the_saved_one_was() {
    let (a, mut b, a_id, b_id, late, open) = busy();
    let (mut a2, mut b2) = (reload(&a, 1), reload(&b, 2));
    // nothing is lost or changed by saving and loading
    assert_eq!(a2.export_value().unwrap(), a.export_value().unwrap());
    assert_eq!(b2.export_value().unwrap(), b.export_value().unwrap());
    assert_eq!((a2.contacts(), a2.open_invites()), (vec![b_id.clone()], 1));
    assert_eq!(a2.active(&b_id).unwrap().safety_number(), a.active(&b_id).unwrap().safety_number());

    // the two late messages are read by the loaded copy exactly as by the one that never stopped
    for (memos, words) in late.iter().zip(["late one", "late two"]) {
        assert_eq!(deliver(&mut b, memos, T0 + 2000), vec![text(&a_id, words)]);
        assert_eq!(deliver(&mut b2, memos, T0 + 2000), vec![text(&a_id, words)]);
        assert!(deliver(&mut b2, memos, T0 + 2001).is_empty(), "a repeat was shown after loading");
        assert!(deliver(&mut b, memos, T0 + 2001).is_empty());
    }
    // Reading them completed a's new key on both copies, and each copy then made its own fresh
    // secret for it (random by design). Everything else is the same.
    let (mut x, mut y) = (b2.export_value().unwrap(), b.export_value().unwrap());
    for state in [&mut x, &mut y] {
        let ratchet = &mut state["sessions"][0]["ratchet"];
        assert!(ratchet["th_ct"].is_string() && ratchet["th_pending"][0][1].is_string());
        ratchet["th_ct"] = Value::Null;
        ratchet["th_pending"] = Value::Null;
    }
    assert_eq!(x, y);

    // the loaded copies talk to each other, through more saves, and keys keep being renewed
    let before = b2.active(&a_id).unwrap().mixes();
    for i in 0..60u64 {
        let now = T0 + 3000 + i * 60;
        let words = format!("after loading {i}");
        let (from, to, to_id, from_id) = if i % 2 == 0 { (&mut b2, &mut a2, &a_id, &b_id) } else { (&mut a2, &mut b2, &b_id, &a_id) };
        let memos = from.send_text(to_id, words.as_bytes(), now).unwrap();
        assert_eq!(deliver(to, &memos, now), vec![text(from_id, &words)]);
        if i % 7 == 3 {
            a2 = reload(&a2, 1);
            b2 = reload(&b2, 2);
        }
    }
    assert!(b2.active(&a_id).unwrap().mixes() > before, "no new secret was mixed in after loading");

    // the invite made before saving still starts a chat with the loaded copy, once
    let mut c = Inbox::new(identity(3), true);
    let (_, memos) = c.start_from_invite(&open, &address(4), b"hi from c", T0 + 9000).unwrap();
    let c_id = c.my_id().unwrap().to_vec();
    assert_eq!(deliver(&mut a2, &memos, T0 + 9060), vec![Event { kind: EventKind::NewSession, peer: c_id.clone(), data: b"hi from c".to_vec() }]);
    assert_eq!(a2.open_invites(), 0);
    let a2 = reload(&a2, 1);
    assert_eq!((a2.contacts().len(), a2.open_invites()), (2, 0));
    // the copy that never stopped is still in step with its own saved form
    assert_eq!(reload(&a, 1).export_value().unwrap(), a.export_value().unwrap());
}

#[test]
fn a_second_chat_with_the_same_contact_is_saved_too() {
    let (mut a, mut b, a_id, b_id, _late, _open) = busy();
    let invite = b.create_invite(&address(5), T0 + 5000).unwrap();
    let (_, memos) = a.start_from_invite(&invite, &address(6), b"second chat", T0 + 5060).unwrap();
    assert_eq!(deliver(&mut b, &memos, T0 + 5120).len(), 1);
    assert_eq!((a.sessions_with(&b_id), b.sessions_with(&a_id)), (2, 2));
    let (mut a2, mut b2) = (reload(&a, 1), reload(&b, 2));
    assert_eq!((a2.sessions_with(&b_id), b2.sessions_with(&a_id)), (2, 2));
    // the loaded copy sends in the newer chat, as the saved one would
    assert_eq!(a2.active(&b_id).unwrap().my_address(), address(6).as_slice());
    let memos = a2.send_text(&b_id, b"in the new chat", T0 + 5200).unwrap();
    assert_eq!(deliver(&mut b2, &memos, T0 + 5260), vec![text(&a_id, "in the new chat")]);
}

#[test]
fn state_of_another_profile_or_another_kind_is_refused() {
    let (a, _b, _a_id, _b_id, _late, _open) = busy();
    let saved = a.export_value().unwrap();
    assert!(Inbox::import_value(identity(1), &saved).is_ok());
    assert!(Inbox::import_value(identity(2), &saved).is_err(), "another profile's state was loaded");
    for other in [json!(null), json!([]), json!({}), json!("state"), json!(7)] {
        assert!(Inbox::import_value(identity(1), &other).is_err());
    }
    // an empty inbox saves and loads
    let empty = Inbox::new(identity(9), true);
    let loaded = reload(&empty, 9);
    assert_eq!((loaded.contacts().len(), loaded.open_invites()), (0, 0));
}

#[test]
fn a_kept_invite_must_match_its_own_secret_halves() {
    let (a, _b, _a_id, _b_id, _late, _open) = busy();
    let saved = a.export_value().unwrap();
    let other = Inbox::new(identity(7), true).create_invite_for_test();
    for (field, value) in [
        ("otk", other["otk"].clone()),
        ("pq_seed", other["pq_seed"].clone()),
        ("secret", other["secret"].clone()),
        ("my_addr", json!(hex::encode(address(9)))),
        ("expiry", json!(saved["invites"][0]["expiry"].as_u64().unwrap() + 1)),
    ] {
        let mut changed = saved.clone();
        changed["invites"][0][field] = value;
        assert!(Inbox::import_value(identity(1), &changed).is_err(), "an invite with a foreign {field} was loaded");
    }
    // three chats with one contact, or a chat newer than the inbox's own counter
    let mut changed = saved.clone();
    let chat = changed["sessions"][0].clone();
    changed["sessions"] = json!([chat.clone(), chat.clone(), chat]);
    assert!(Inbox::import_value(identity(1), &changed).is_err());
    let mut changed = saved.clone();
    changed["sessions"][0]["activity"] = json!(saved["tick"].as_u64().unwrap() + 1);
    assert!(Inbox::import_value(identity(1), &changed).is_err());
}

trait TestInvite {
    fn create_invite_for_test(self) -> Value;
}
impl TestInvite for Inbox {
    /// The saved record of one fresh invite of this inbox.
    fn create_invite_for_test(mut self) -> Value {
        self.create_invite(&address(8), T0).unwrap();
        self.export_value().unwrap()["invites"][0].clone()
    }
}

/// Every place in a saved state, as a path of keys and positions.
fn places(v: &Value, here: &mut Vec<String>, out: &mut Vec<Vec<String>>) {
    out.push(here.clone());
    match v {
        Value::Object(m) => {
            for (k, child) in m {
                here.push(k.clone());
                places(child, here, out);
                here.pop();
            }
        }
        // the first entry stands for the rest: entries of one list are all read the same way
        Value::Array(l) => {
            if let Some(child) = l.first() {
                here.push("0".into());
                places(child, here, out);
                here.pop();
            }
        }
        _ => {}
    }
}
fn at<'a>(v: &'a mut Value, path: &[String]) -> &'a mut Value {
    path.iter().fold(v, |v, step| match v {
        Value::Array(l) => &mut l[step.parse::<usize>().unwrap()],
        other => &mut other[step.as_str()],
    })
}
/// Wrong values to put in a place, by what is there now.
fn wrong(v: &Value) -> Vec<Value> {
    let mut out = vec![json!(null), json!({}), json!([]), json!("zz"), json!(""), json!(-1), json!(1.5), json!(true)];
    match v {
        Value::String(s) => {
            out.push(json!(s[..s.len().saturating_sub(2)].to_string()));
            out.push(json!(format!("{s}00")));
            out.push(json!("f".repeat(s.len())));
            out.push(json!("0".repeat(s.len())));
        }
        Value::Number(_) => {
            for n in [0u64, 1, 1567, 1568, 1569, 65_535, 65_536, u32::MAX as u64, u32::MAX as u64 + 1, u64::MAX] {
                out.push(json!(n));
            }
        }
        Value::Bool(b) => out.push(json!(!b)),
        Value::Array(l) => {
            out.push(json!([l.first().cloned().unwrap_or(Value::Null), 7]));
            out.push(json!([[]]));
        }
        _ => {}
    }
    out
}

#[test]
fn damaged_state_is_refused_or_harmless_and_never_crashes() {
    let (a, mut b, a_id, b_id, late, _open) = busy();
    // b also holds an invite, so both kinds of record are in each state
    b.create_invite(&address(5), T0 + 1200).unwrap();
    // Memos that make a loaded copy do every kind of step: one more in the chain it is reading,
    // and one that starts a new chain (new keys from the other side, secrets mixed in).
    let (mut a_live, mut b_live) = (reload(&a, 1), reload(&b, 2));
    let from_a = a_live.send_text(&b_id, b"probe", T0 + 4000).unwrap();
    let new_chain_for_a = b_live.send_text(&a_id, b"new chain", T0 + 4010).unwrap();
    assert_eq!(deliver(&mut a_live, &new_chain_for_a, T0 + 4020).len(), 1);
    let new_chain_for_b = a_live.send_text(&b_id, b"new chain back", T0 + 4030).unwrap();
    assert_eq!(deliver(&mut b_live, &new_chain_for_b, T0 + 4040).len(), 1);
    let (mut tried, mut refused) = (0u32, 0u32);
    for (inbox, n, peer, new_chain) in [(&a, 1u8, &b_id, &new_chain_for_a), (&b, 2u8, &a_id, &new_chain_for_b)] {
        let saved = inbox.export_value().unwrap();
        let mut all = Vec::new();
        places(&saved, &mut Vec::new(), &mut all);
        assert!(all.len() > 60, "the walk found only {} places", all.len());
        for path in all.iter().filter(|p| !p.is_empty()) {
            let now_there = at(&mut saved.clone(), path).clone();
            for value in wrong(&now_there) {
                if value == now_there {
                    continue;
                }
                let mut changed = saved.clone();
                *at(&mut changed, path) = value;
                tried += 1;
                match Inbox::import_value(identity(n), &changed) {
                    Err(_) => refused += 1,
                    // Loaded: a changed number can still be a state this code could have written.
                    // Whatever it is, using it must fail cleanly at worst.
                    Ok(mut loaded) => {
                        let _ = loaded.export_value().unwrap();
                        let _ = loaded.send_text(peer, b"still here", T0 + 4100);
                        for memos in late.iter().chain([&from_a, new_chain]) {
                            let _ = deliver(&mut loaded, memos, T0 + 4200);
                        }
                        let _ = loaded.send_text(peer, b"after the new chain", T0 + 4300);
                        let _ = loaded.export_value().unwrap();
                        loaded.expire(T0 + 40 * 86_400);
                        let _ = loaded.send_text(peer, &[b'x'; 2000], T0 + 40 * 86_400);
                    }
                }
            }
        }
    }
    assert!(tried > 1500, "only {tried} damaged states were tried");
    // Every key, address and record must be refused when damaged; what loads is counters and marks.
    assert!(refused * 10 > tried * 7, "{refused} of {tried} damaged states were refused");
    println!("damaged states tried: {tried}, refused: {refused}, loaded and used without a crash: {}", tried - refused);
}
