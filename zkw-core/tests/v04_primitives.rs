//! The build 8 primitives against the Python model, byte for byte (tests/v04_vectors.json),
//! and today's ML-KEM-768 functions on the library they now share with build 8.

use serde_json::Value;
use zkw_core::primitives as today;
use zkw_core::v04::primitives as p;

fn v() -> Value {
    serde_json::from_str(include_str!("v04_vectors.json")).unwrap()
}
fn h(x: &Value) -> Vec<u8> {
    hex::decode(x.as_str().unwrap()).unwrap()
}
fn list<'a>(v: &'a Value, key: &str) -> &'a Vec<Value> {
    let l = v[key].as_array().unwrap();
    assert!(!l.is_empty(), "no vectors for {key}");
    l
}

#[test]
fn hashing_matches_the_model() {
    let v = v();
    for c in list(&v, "hkdf") {
        let salt = if c["salt"].is_null() { None } else { Some(h(&c["salt"])) };
        let okm = p::hkdf(&h(&c["ikm"]), salt.as_deref(), &h(&c["info"]), c["len"].as_u64().unwrap() as usize).unwrap();
        assert_eq!(&okm[..], &h(&c["okm"])[..]);
    }
    for c in list(&v, "hmac32") {
        assert_eq!(p::hmac32(&h(&c["key"]), &h(&c["data"])).to_vec(), h(&c["mac"]));
    }
    for c in list(&v, "sha512") {
        let parts: Vec<Vec<u8>> = c["parts"].as_array().unwrap().iter().map(h).collect();
        let refs: Vec<&[u8]> = parts.iter().map(|x| x.as_slice()).collect();
        assert_eq!(p::sha512(&refs).to_vec(), h(&c["hash"]));
    }
    for c in list(&v, "lp") {
        assert_eq!(p::lp(&h(&c["b"])).unwrap(), h(&c["out"]));
    }
}

#[test]
fn p521_keys_and_exchanges_match_the_model() {
    let v = v();
    for c in list(&v, "p521") {
        let key = p::p521_from_seed(&h(&c["seed"]), &h(&c["label"])).unwrap();
        assert_eq!(key.to_vec(), h(&c["priv"]));
        assert_eq!(p::p521_pub(&key[..]).unwrap().to_vec(), h(&c["pub"]));
    }
    for c in list(&v, "dh") {
        let (a, b, ss) = (h(&c["a_priv"]), h(&c["b_priv"]), h(&c["ss"]));
        assert_eq!(p::p521_pub(&a).unwrap().to_vec(), h(&c["a_pub"]));
        assert_eq!(p::dh(&a, &h(&c["b_pub"])).unwrap().to_vec(), ss);
        assert_eq!(p::dh(&b, &h(&c["a_pub"])).unwrap().to_vec(), ss);
    }
}

#[test]
fn p521_refuses_what_the_model_refuses() {
    let v = v();
    let good_priv = h(&v["dh"][0]["a_priv"]);
    let good_pub = h(&v["dh"][0]["b_pub"]);
    for c in list(&v, "p521_bad_pub") {
        let what = c["what"].as_str().unwrap();
        assert!(p::p521_check(&h(&c["pub"])).is_err(), "accepted as a public key: {what}");
        assert!(p::dh(&good_priv, &h(&c["pub"])).is_err(), "exchanged with: {what}");
    }
    for c in list(&v, "p521_bad_priv") {
        let what = c["what"].as_str().unwrap();
        assert!(p::p521_pub(&h(&c["priv"])).is_err(), "accepted as a private key: {what}");
        assert!(p::dh(&h(&c["priv"]), &good_pub).is_err(), "exchanged with private key: {what}");
    }
}

#[test]
fn p521_new_keys_are_valid_and_agree() {
    for _ in 0..12 {
        let (a, b) = (p::p521_gen(), p::p521_gen());
        assert_eq!(a[0] & 0xFE, 0);
        let (pa, pb) = (p::p521_pub(&a[..]).unwrap(), p::p521_pub(&b[..]).unwrap());
        assert!(pa[0] == 2 || pa[0] == 3);
        p::p521_check(&pa).unwrap();
        assert_eq!(p::dh(&a[..], &pb).unwrap().to_vec(), p::dh(&b[..], &pa).unwrap().to_vec());
        assert_ne!(a.to_vec(), b.to_vec());
    }
}

#[test]
fn kem1024_matches_the_model() {
    let v = v();
    for c in list(&v, "kem1024") {
        let (seed, ek) = (h(&c["seed"]), h(&c["ek"]));
        assert_eq!(p::kem_ek(&seed).unwrap(), ek);
        assert!(p::kem_ek_ok(&ek));
        assert_eq!(p::kem_decaps(&seed, &h(&c["ct"])).unwrap().to_vec(), h(&c["ss"]));
        // A changed ciphertext gives the model's reject secret, never the real one.
        assert_eq!(p::kem_decaps(&seed, &h(&c["bad_ct"])).unwrap().to_vec(), h(&c["bad_ss"]));
        assert_ne!(h(&c["bad_ss"]), h(&c["ss"]));
        let (ct, ss) = p::kem_encaps(&ek).unwrap();
        assert_eq!(ct.len(), p::KEM_CT);
        assert_eq!(p::kem_decaps(&seed, &ct).unwrap().to_vec(), ss.to_vec());
        let (ct2, ss2) = p::kem_encaps(&ek).unwrap();
        assert!(ct2 != ct && ss2.to_vec() != ss.to_vec(), "two encapsulations were the same");
    }
    let (seed, ek) = p::kem_gen().unwrap();
    assert_eq!(ek.len(), p::KEM_EK);
    let (ct, ss) = p::kem_encaps(&ek).unwrap();
    assert_eq!(p::kem_decaps(&seed[..], &ct).unwrap().to_vec(), ss.to_vec());
}

#[test]
fn kem1024_refuses_bad_keys_and_lengths() {
    let v = v();
    for e in list(&v, "kem1024_bad_ek") {
        assert!(!p::kem_ek_ok(&h(e)));
        assert!(p::kem_encaps(&h(e)).is_err());
    }
    let c = &v["kem1024"][0];
    let (seed, ct) = (h(&c["seed"]), h(&c["ct"]));
    assert!(p::kem_decaps(&seed, &ct[..ct.len() - 1]).is_err());
    assert!(p::kem_decaps(&seed, &[ct.as_slice(), &[0u8]].concat()).is_err());
    assert!(p::kem_decaps(&seed[..63], &ct).is_err());
    assert!(p::kem_ek(&seed[..63]).is_err());
}

/// Today's chats: ML-KEM-768 moved from library 0.2.3 to 0.3.8. Keys must come out the same.
#[test]
fn kem768_for_todays_chats_is_unchanged() {
    let v = v();
    for c in list(&v, "kem768") {
        let (dk, ek) = today::mlkem_from_seed(&h(&c["seed"])).unwrap();
        assert_eq!(ek, h(&c["ek"]));
        assert_eq!(today::mlkem_decaps(&dk, &h(&c["ct"])).unwrap().to_vec(), h(&c["ss"]));
        assert_eq!(today::mlkem_decaps(&dk, &h(&c["bad_ct"])).unwrap().to_vec(), h(&c["bad_ss"]));
        let (ct, ss) = today::mlkem_encaps(&ek).unwrap();
        assert_eq!(today::mlkem_decaps(&dk, &ct).unwrap(), ss);
    }
    for e in list(&v, "kem768_bad_ek") {
        assert!(today::mlkem_encaps(&h(e)).is_err());
    }
    let (dk, ek) = today::mlkem_gen();
    let (ct, ss) = today::mlkem_encaps(&ek).unwrap();
    assert_eq!(today::mlkem_decaps(&dk, &ct).unwrap(), ss);
}
