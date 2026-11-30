"""Pruebas de la implementación de referencia del protocolo v1 (docs/PROTOCOL.md)."""

import os
from uuid import uuid4

import pytest
from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.asymmetric import ec

from tests.helpers import crypto_fixtures as fx
from tests.helpers import protocol_v1 as p


def _keys():
    return {name: ec.generate_private_key(ec.SECP256R1()) for name in ("a_dh", "a_ek", "b_dh", "b_spk")}


def test_x3dh_initiator_and_responder_agree():
    k = _keys()
    sk_a = p.x3dh_initiator(k["a_dh"], k["a_ek"], k["b_dh"].public_key(), k["b_spk"].public_key())
    sk_b = p.x3dh_responder(k["b_dh"], k["b_spk"], k["a_dh"].public_key(), k["a_ek"].public_key())
    assert sk_a == sk_b
    assert len(sk_a) == 32


def test_x3dh_matches_existing_fixtures():
    alice = fx.generate_client_identity()
    bob = fx.generate_client_identity()
    bob_spk = fx.generate_signed_prekey(bob)
    sk_fixture, ek_pub_b64 = fx.simulate_x3dh_initiator(alice, bob.identity_dh_pub, bob_spk.prekey_pub_b64)
    sk_ref = p.x3dh_responder(
        bob._dh_private_key,
        bob_spk._prekey_priv_key,
        p.pub_from_raw(p.b64u_dec(alice.identity_dh_pub)),
        p.pub_from_raw(p.b64u_dec(ek_pub_b64)),
    )
    assert sk_ref == sk_fixture


def test_signatures_raw_format_roundtrip():
    sign = ec.generate_private_key(ec.SECP256R1())
    data = os.urandom(65)
    sig = p.sign_raw(sign, data)
    assert len(sig) == 64
    assert p.verify_raw(sign.public_key(), sig, data)
    assert not p.verify_raw(sign.public_key(), sig, data[:-1] + b"\x00")


def test_chain_gives_distinct_keys_per_message():
    send = p.SendingChain(os.urandom(32))
    keys = [send.next_key()[1] for _ in range(5)]
    assert len(set(keys)) == 5


def test_encrypt_decrypt_and_tamper_detection():
    ck = os.urandom(32)
    send, recv = p.SendingChain(ck), p.ReceivingChain(ck)
    sid, rid, chat = str(uuid4()), str(uuid4()), str(uuid4())
    n, mk = send.next_key()
    aad = p.build_aad(sid, rid, n, chat)
    ct = p.encrypt(mk, "hola", "2026-11-29T15:00:00Z", aad)

    raw = bytearray(p.b64u_dec(ct))
    raw[0] ^= 1
    with pytest.raises(InvalidTag):
        p.decrypt(p.ReceivingChain(ck).key_for(0), p.b64u(bytes(raw)), aad)

    assert p.decrypt(recv.key_for(0), ct, aad)["body"] == "hola"


def test_replay_is_rejected():
    recv = p.ReceivingChain(os.urandom(32))
    recv.key_for(0)
    with pytest.raises(ValueError):
        recv.key_for(0)


def test_out_of_order_uses_skipped_keys():
    ck = os.urandom(32)
    send, recv = p.SendingChain(ck), p.ReceivingChain(ck)
    sent = [send.next_key()[1] for _ in range(3)]
    assert recv.key_for(2) == sent[2]
    assert recv.key_for(0) == sent[0]
    assert recv.key_for(1) == sent[1]


def test_safety_number_symmetric_and_sensitive():
    a, b, c = (p.pub_raw(ec.generate_private_key(ec.SECP256R1())) for _ in range(3))
    sn = p.safety_number(a, b)
    assert sn == p.safety_number(b, a)
    assert len(sn) == 12 and all(len(g) == 5 and g.isdigit() for g in sn)
    assert p.safety_number(a, c) != sn
