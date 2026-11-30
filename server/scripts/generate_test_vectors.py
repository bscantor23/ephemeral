#!/usr/bin/env python3
"""
Genera los vectores de prueba del protocolo v1 con la implementación de
referencia en Python.

El cliente Flutter (client/test/crypto/vectors_test.dart) carga el archivo y
debe obtener los mismos resultados: si coinciden, la especificación está
implementada igual en ambos lados.

El archivo contiene claves privadas de prueba, así que NO se versiona: se
genera antes de correr las pruebas (ver .gitignore).

Uso (desde server/):
    uv run python scripts/generate_test_vectors.py [ruta_salida]
"""

import hashlib
import json
import sys
from pathlib import Path

from cryptography.hazmat.primitives.asymmetric import ec

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from tests.helpers.protocol_v1 import (  # noqa: E402
    b64u,
    build_aad,
    chain_step,
    encrypt,
    message_key_material,
    private_jwk,
    pub_raw,
    safety_number,
    sign_raw,
    x3dh_initiator,
    x3dh_responder,
)

ALICE_ID = "6a1f0c52-8b1e-4d6f-9a51-0d3c2f7e1a01"
BOB_ID = "b7c2d143-2e5f-4a8b-8c3d-1e4f5a6b7c02"
SESSION_ID = "c3d4e5f6-0718-4293-a4b5-c6d7e8f90a03"
SPK_ID = "d4e5f607-1829-4a3b-b4c5-d6e7f8091a04"
SENT_AT = "2026-11-29T15:00:00Z"
BODIES = ["Hola Bob", "Segundo mensaje", "ñandú, acentos y emojis 🔐"]


def fixed_key(label: str) -> ec.EllipticCurvePrivateKey:
    """Clave determinística SOLO para vectores de prueba."""
    scalar = int.from_bytes(hashlib.sha256(f"ephemeral-test-vector:{label}".encode()).digest(), "big")
    return ec.derive_private_key(scalar, ec.SECP256R1())


def main() -> None:
    a_sign, a_dh = fixed_key("alice-ik-sign"), fixed_key("alice-ik-dh")
    b_sign, b_dh, b_spk = fixed_key("bob-ik-sign"), fixed_key("bob-ik-dh"), fixed_key("bob-spk")
    a_ek = fixed_key("alice-ek")

    sk_a = x3dh_initiator(a_dh, a_ek, b_dh.public_key(), b_spk.public_key())
    sk_b = x3dh_responder(b_dh, b_spk, a_dh.public_key(), a_ek.public_key())
    assert sk_a == sk_b

    chain, ck = [], sk_a
    messages = []
    for n, body in enumerate(BODIES):
        mk, next_ck = chain_step(ck)
        key, iv = message_key_material(mk)
        chain.append({"n": n, "ck": b64u(ck), "mk": b64u(mk), "key": b64u(key), "iv": b64u(iv)})
        aad = build_aad(ALICE_ID, BOB_ID, n, SESSION_ID)
        messages.append({
            "sender_id": ALICE_ID,
            "recipient_id": BOB_ID,
            "chat_session_id": SESSION_ID,
            "msg_num": n,
            "protocol_version": 1,
            "ciphertext": encrypt(mk, body, SENT_AT, aad),
            "ephemeral_pub": b64u(pub_raw(a_ek)) if n == 0 else None,
            "signed_prekey_id": SPK_ID if n == 0 else None,
            "aad": aad.decode(),
            "expected_body": body,
        })
        ck = next_ck

    a_sign_pub, b_sign_pub = pub_raw(a_sign), pub_raw(b_sign)
    vectors = {
        "description": "Vectores del protocolo v1 (docs/PROTOCOL.md). Claves de prueba, no usar en producción.",
        "alice": {
            "user_id": ALICE_ID,
            "identity_sign_pub": b64u(a_sign_pub),
            "identity_dh_pub": b64u(pub_raw(a_dh)),
            "identity_dh_sig": b64u(sign_raw(a_sign, pub_raw(a_dh))),
        },
        "bob": {
            "user_id": BOB_ID,
            "identity": {
                "sign_jwk": private_jwk(b_sign),
                "sign_pub": b64u(b_sign_pub),
                "dh_jwk": private_jwk(b_dh),
                "dh_pub": b64u(pub_raw(b_dh)),
                "dh_sig": b64u(sign_raw(b_sign, pub_raw(b_dh))),
            },
            "signed_prekey": {
                "jwk": private_jwk(b_spk),
                "pub": b64u(pub_raw(b_spk)),
                "sig": b64u(sign_raw(b_sign, pub_raw(b_spk))),
                "id": SPK_ID,
            },
        },
        "x3dh": {"session_key": b64u(sk_a)},
        "chain": chain,
        "messages": messages,
        "safety_number": safety_number(a_sign_pub, b_sign_pub),
    }

    default = ROOT.parent / "client" / "test" / "crypto" / "generated" / "test-vectors.json"
    out = Path(sys.argv[1]) if len(sys.argv) > 1 else default
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(vectors, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"Vectores escritos en {out}")


if __name__ == "__main__":
    main()
