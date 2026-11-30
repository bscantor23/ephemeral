"""
Implementación de referencia del protocolo v1 (docs/PROTOCOL.md) en Python.

La usan el generador de vectores de prueba y los scripts de ataque para
comprobar que el cliente Flutter y Python producen exactamente lo mismo.
"""

import base64
import hashlib
import hmac
import json
from dataclasses import dataclass, field

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import (
    decode_dss_signature,
    encode_dss_signature,
)
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

PROTOCOL_VERSION = 1
X3DH_INFO = b"Ephemeral-E2EE-X3DH"
MSG_KEYS_INFO = b"Ephemeral-E2EE-MsgKeys"
SAFETY_ITERATIONS = 5200
ZERO_SALT = b"\x00" * 32


def b64u(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).decode().rstrip("=")


def b64u_dec(data: str) -> bytes:
    return base64.urlsafe_b64decode(data + "=" * ((4 - len(data) % 4) % 4))


def pub_raw(key) -> bytes:
    if isinstance(key, ec.EllipticCurvePrivateKey):
        key = key.public_key()
    return key.public_bytes(Encoding.X962, PublicFormat.UncompressedPoint)


def pub_from_raw(raw: bytes) -> ec.EllipticCurvePublicKey:
    return ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), raw)


def private_jwk(key: ec.EllipticCurvePrivateKey) -> dict:
    nums = key.private_numbers()
    return {
        "kty": "EC",
        "crv": "P-256",
        "x": b64u(nums.public_numbers.x.to_bytes(32, "big")),
        "y": b64u(nums.public_numbers.y.to_bytes(32, "big")),
        "d": b64u(nums.private_value.to_bytes(32, "big")),
    }


def sign_raw(key: ec.EllipticCurvePrivateKey, data: bytes) -> bytes:
    r, s = decode_dss_signature(key.sign(data, ec.ECDSA(hashes.SHA256())))
    return r.to_bytes(32, "big") + s.to_bytes(32, "big")


def verify_raw(pub: ec.EllipticCurvePublicKey, sig: bytes, data: bytes) -> bool:
    if len(sig) != 64:
        return False
    der = encode_dss_signature(int.from_bytes(sig[:32], "big"), int.from_bytes(sig[32:], "big"))
    try:
        pub.verify(der, data, ec.ECDSA(hashes.SHA256()))
        return True
    except Exception:
        return False


def hkdf(ikm: bytes, info: bytes, length: int) -> bytes:
    return HKDF(algorithm=hashes.SHA256(), length=length, salt=ZERO_SALT, info=info).derive(ikm)


def x3dh_initiator(ik_dh_a, ek_a, ik_dh_b_pub, spk_b_pub) -> bytes:
    dh1 = ik_dh_a.exchange(ec.ECDH(), spk_b_pub)
    dh2 = ek_a.exchange(ec.ECDH(), ik_dh_b_pub)
    dh3 = ek_a.exchange(ec.ECDH(), spk_b_pub)
    return hkdf(dh1 + dh2 + dh3, X3DH_INFO, 32)


def x3dh_responder(ik_dh_b, spk_b, ik_dh_a_pub, ek_a_pub) -> bytes:
    dh1 = spk_b.exchange(ec.ECDH(), ik_dh_a_pub)
    dh2 = ik_dh_b.exchange(ec.ECDH(), ek_a_pub)
    dh3 = spk_b.exchange(ec.ECDH(), ek_a_pub)
    return hkdf(dh1 + dh2 + dh3, X3DH_INFO, 32)


def chain_step(ck: bytes) -> tuple[bytes, bytes]:
    """Devuelve (MK_n, CK_{n+1})."""
    mk = hmac.new(ck, b"\x01", hashlib.sha256).digest()
    nxt = hmac.new(ck, b"\x02", hashlib.sha256).digest()
    return mk, nxt


def message_key_material(mk: bytes) -> tuple[bytes, bytes]:
    okm = hkdf(mk, MSG_KEYS_INFO, 44)
    return okm[:32], okm[32:]


def build_aad(sender_id: str, recipient_id: str, msg_num: int, chat_session_id: str,
              version: int = PROTOCOL_VERSION) -> bytes:
    return f"{sender_id.lower()}:{recipient_id.lower()}:{version}:{msg_num}:{chat_session_id.lower()}".encode()


def encrypt(mk: bytes, body: str, sent_at: str, aad: bytes) -> str:
    key, iv = message_key_material(mk)
    plaintext = json.dumps({"body": body, "sent_at": sent_at}).encode()
    return b64u(AESGCM(key).encrypt(iv, plaintext, aad))


def decrypt(mk: bytes, ciphertext_b64: str, aad: bytes) -> dict:
    key, iv = message_key_material(mk)
    return json.loads(AESGCM(key).decrypt(iv, b64u_dec(ciphertext_b64), aad))


@dataclass
class SendingChain:
    ck: bytes
    n: int = 0

    def next_key(self) -> tuple[int, bytes]:
        mk, self.ck = chain_step(self.ck)
        n = self.n
        self.n += 1
        return n, mk


@dataclass
class ReceivingChain:
    ck: bytes
    n: int = 0
    skipped: dict = field(default_factory=dict)

    def key_for(self, msg_num: int) -> bytes:
        if msg_num < self.n:
            if msg_num not in self.skipped:
                raise ValueError(f"replay: msg_num={msg_num} ya procesado")
            return self.skipped.pop(msg_num)
        while self.n < msg_num:
            mk, self.ck = chain_step(self.ck)
            self.skipped[self.n] = mk
            self.n += 1
        mk, self.ck = chain_step(self.ck)
        self.n += 1
        return mk


def safety_number(sign_pub_a: bytes, sign_pub_b: bytes) -> list[str]:
    k1, k2 = sorted([sign_pub_a, sign_pub_b])
    h = hashlib.sha512(b"\x00" + k1 + k2).digest()
    for _ in range(1, SAFETY_ITERATIONS):
        h = hashlib.sha512(h + k1 + k2).digest()
    return [f"{int.from_bytes(h[5 * j:5 * j + 5], 'big') % 100000:05d}" for j in range(12)]
