"""Tests for the reference model of build 8's protocol (`zkw/v04.py`).

They pin down what the model does where the Rust core has a test of the same behaviour. The
byte-for-byte checks between the two are the vectors (`vectors/generate_v04.py`).
"""
import unittest

from zkw import v04 as M

NOW = 1_800_000_000
DAY = M.DAY
A_ADDR = b"u1" + b"a" * 104      # 106 characters, the length of an Orchard-only address
B_ADDR = b"u1" + b"b" * 104
ONE_MEMO_TEXT = M.MAX_BODY - M.ENC_HEADER_LEN - M.TAG - 2   # 362 bytes
MOST_TEXT = M.MAX_CHUNKS * M.MAX_BODY - M.ENC_HEADER_LEN - M.TAG - 2


def inbox(seed: bytes) -> M.Inbox:
    return M.Inbox(M.Identity.from_seed(seed * 32))


def deliver(to: M.Inbox, memos, now=NOW):
    return [e for e in (to.receive(m, now) for m in memos) if e is not None]


def pair(text="hello"):
    """bob starts a chat from alice's invite. Returns (alice, bob, alice's id, bob's id)."""
    alice, bob = inbox(b"A"), inbox(b"B")
    a_id, memos = bob.start_from_invite(alice.create_invite(A_ADDR, NOW), B_ADDR, text, NOW + 60)
    (event,) = deliver(alice, memos, NOW + 120)
    assert (event.kind, event.data) == ("new_session", text.encode())
    return alice, bob, a_id, event.peer_id


class Sizes(unittest.TestCase):
    def test_sizes_of_an_invite_a_first_message_and_a_message(self):
        alice, bob = inbox(b"A"), inbox(b"B")
        invite = alice.create_invite(A_ADDR, NOW)
        self.assertEqual(len(invite), 1870)
        a_id, memos = bob.start_from_invite(invite, B_ADDR, "x" * 318, NOW)
        self.assertEqual([len(m) for m in memos], [512] * 5)
        self.assertEqual(ONE_MEMO_TEXT, 362)
        self.assertEqual(len(bob.send_text(a_id, "y" * 362, NOW)), 1)
        self.assertEqual(len(bob.send_text(a_id, "y" * 363, NOW)), 2)


class Chat(unittest.TestCase):
    def test_messages_go_both_ways_and_new_secrets_are_mixed_in(self):
        alice, bob, a_id, b_id = pair()
        for i in range(40):
            src, dst, to, frm = (alice, bob, b_id, a_id) if i % 2 == 0 else (bob, alice, a_id, b_id)
            memos = src.send_text(to, f"message {i}", NOW + 200 + i)
            (event,) = deliver(dst, memos, NOW + 200 + i)
            self.assertEqual((event.kind, event.peer_id, event.data), ("message", frm, f"message {i}".encode()))
            self.assertEqual(deliver(dst, memos, NOW + 200 + i), [], "a repeat was shown")
        self.assertGreater(alice.active(b_id).ratchet.mixes, 0)
        self.assertGreater(bob.active(a_id).ratchet.mixes, 0)
        self.assertEqual(M.safety_number(alice.active(b_id).th), M.safety_number(bob.active(a_id).th))

    def test_messages_that_arrive_late_or_in_another_order_are_read_once(self):
        alice, bob, a_id, b_id = pair()
        sent = [bob.send_text(a_id, f"n{i}", NOW + 300 + i) for i in range(6)]
        for i in (5, 0, 3, 1, 4, 2):
            (event,) = deliver(alice, sent[i], NOW + 400)
            self.assertEqual(event.data, f"n{i}".encode())
        for memos in sent:
            self.assertEqual(deliver(alice, memos, NOW + 500), [])

    def test_a_damaged_message_is_refused_and_does_not_use_up_the_real_one(self):
        alice, bob, a_id, b_id = pair()
        (memo,) = bob.send_text(a_id, "intact", NOW + 300)
        for at in (4, 5, 13, 14, 23, 24, 25, 60, 131, 132, 400):
            damaged = bytearray(memo)
            damaged[at] ^= 1
            self.assertIsNone(alice.receive(bytes(damaged), NOW + 310), f"byte {at}")
        self.assertEqual(alice.receive(memo, NOW + 320).data, b"intact")

    def test_a_message_too_long_is_refused_before_any_key_moves(self):
        alice, bob, a_id, b_id = pair()
        with self.assertRaises(M.CryptoError):
            bob.send_text(a_id, "z" * (MOST_TEXT + 1), NOW + 300)
        memos = bob.send_text(a_id, "z" * MOST_TEXT, NOW + 310)
        self.assertEqual(len(memos), M.MAX_CHUNKS)
        self.assertEqual(deliver(alice, memos, NOW + 320)[0].data, b"z" * MOST_TEXT)
        self.assertEqual(deliver(alice, bob.send_text(a_id, "next", NOW + 330), NOW + 340)[0].data, b"next")


class Invites(unittest.TestCase):
    def test_an_invite_works_once(self):
        alice, bob, carol = inbox(b"A"), inbox(b"B"), inbox(b"C")
        invite = alice.create_invite(A_ADDR, NOW)
        _, first = bob.start_from_invite(invite, B_ADDR, "bob", NOW + 60)
        _, second = carol.start_from_invite(invite, b"u1" + b"c" * 104, "carol", NOW + 60)
        self.assertEqual(len(deliver(alice, first, NOW + 120)), 1)
        self.assertEqual(deliver(alice, second, NOW + 130), [])
        self.assertEqual(deliver(alice, first, NOW + 140), [])
        self.assertEqual((len(alice.sessions), len(alice.invites)), (1, 0))

    def test_an_invite_ends_after_seven_days_and_the_sender_stops_an_hour_before(self):
        alice, bob = inbox(b"A"), inbox(b"B")
        invite = alice.create_invite(A_ADDR, NOW)
        end = NOW + 7 * DAY
        with self.assertRaises(M.CryptoError):
            bob.start_from_invite(invite, B_ADDR, "late", end - 59 * 60)
        _, memos = bob.start_from_invite(invite, B_ADDR, "in time", end - 61 * 60)
        self.assertEqual(deliver(alice, memos, end + 1), [], "read after the invite ended")
        self.assertEqual(len(alice.invites), 0, "an ended invite's keys were kept")

    def test_an_empty_or_too_long_address_is_refused_before_anything_is_made(self):
        alice, bob = inbox(b"A"), inbox(b"B")
        for bad in (b"", b"u" * 257):
            with self.assertRaises(M.CryptoError):
                alice.create_invite(bad, NOW)
            with self.assertRaises(M.CryptoError):
                bob.start_from_invite(alice.create_invite(A_ADDR, NOW), bad, "hi", NOW)
        self.assertEqual(bob.sessions, {})
        alice.create_invite(b"u" * 256, NOW)

    def test_an_older_second_chat_with_the_same_contact_goes_after_seven_days_unused(self):
        alice, bob, a_id, b_id = pair()
        a_id2, memos = bob.start_from_invite(alice.create_invite(A_ADDR, NOW + 1000), B_ADDR, "again", NOW + 1060)
        self.assertEqual(a_id2, a_id)
        self.assertEqual(len(deliver(alice, memos, NOW + 1120)), 1)
        self.assertEqual((len(alice.sessions[b_id]), len(bob.sessions[a_id])), (2, 2))
        alice.expire(NOW + 1120 + 7 * DAY - 1000)
        self.assertEqual(len(alice.sessions[b_id]), 2)
        alice.expire(NOW + 1120 + 7 * DAY + 1)
        self.assertEqual(len(alice.sessions[b_id]), 1)


class DeletingAChat(unittest.TestCase):
    def test_deleting_a_chat_erases_its_keys_and_nothing_brings_it_back(self):
        alice = inbox(b"A")
        bob = inbox(b"B")
        invite = alice.create_invite(A_ADDR, NOW)
        a_id, first = bob.start_from_invite(invite, B_ADDR, "hello", NOW + 60)
        b_id = deliver(alice, first, NOW + 120)[0].peer_id
        self.assertTrue(alice.remove_contact(b_id))
        self.assertEqual(alice.sessions, {})
        self.assertFalse(alice.remove_contact(b_id))                     # already gone
        self.assertEqual(deliver(alice, bob.send_text(a_id, "are you there", NOW + 200), NOW + 200), [])
        self.assertEqual(deliver(alice, first, NOW + 300), [])           # the old first message, again
        self.assertEqual(alice.sessions, {})
        _, again = bob.start_from_invite(alice.create_invite(A_ADDR, NOW + 400), B_ADDR, "hello again", NOW + 460)
        (event,) = deliver(alice, again, NOW + 520)
        self.assertEqual((event.kind, event.peer_id), ("new_session", b_id))

    def test_ending_a_chat_tells_the_contact_once_and_only_the_contact_can(self):
        alice, bob, a_id, b_id = pair()
        closing = alice.close_chat(b_id, NOW + 200)
        self.assertEqual(len(closing), 1)                                 # one memo, one fee
        self.assertEqual(alice.sessions, {})
        self.assertEqual([(e.kind, e.peer_id) for e in deliver(bob, closing, NOW + 210)], [("closed", a_id)])
        self.assertEqual(deliver(bob, closing, NOW + 220), [])
        self.assertEqual(deliver(alice, bob.send_text(a_id, "ok", NOW + 230), NOW + 230), [])
        with self.assertRaises(KeyError):
            alice.close_chat(b_id, NOW + 240)
        # someone else's close ends only their own chat
        carol = inbox(b"C")
        b_id2, memos = carol.start_from_invite(bob.create_invite(B_ADDR, NOW + 300), b"u1" + b"c" * 104, "hi", NOW + 360)
        c_id = deliver(bob, memos, NOW + 420)[0].peer_id
        self.assertEqual([(e.kind, e.peer_id) for e in deliver(bob, carol.close_chat(b_id2, NOW + 500), NOW + 510)], [("closed", c_id)])
        self.assertEqual(sorted(bob.sessions), sorted([a_id, c_id]))


if __name__ == "__main__":
    unittest.main()
