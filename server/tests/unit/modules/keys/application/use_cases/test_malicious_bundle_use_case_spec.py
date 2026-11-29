from datetime import datetime, timedelta, timezone
from uuid import uuid4

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import encode_dss_signature

from app.modules.auth.domain.entities.user_entity import UserEntity
from app.modules.keys.application.ports.get_public_bundle_port import (
    GetPublicBundlePort,
)
from app.modules.keys.application.use_cases.malicious_bundle_use_case import (
    MaliciousBundleUseCase,
)
from app.modules.keys.domain.constants.keys_constants import MaliciousMode
from app.modules.keys.domain.entities.prekey_bundle_entity import (
    PrekeyBundleEntity,
)
from app.modules.keys.domain.ports.prekey_bundle_repository_port import (
    PrekeyBundleRepositoryPort,
)
from app.modules.keys.domain.value_objects.public_bundle_response_vo import (
    PublicBundleResponseVO,
)
from tests.helpers.crypto_fixtures import (
    _b64url_decode,
    generate_client_identity,
    generate_signed_prekey,
)


class _Account:
    """Usuario con claves reales, como lo registraría el cliente."""

    def __init__(self, username: str) -> None:
        self.keys = generate_client_identity()
        spk = generate_signed_prekey(self.keys)
        now = datetime.now(timezone.utc)
        self.user = UserEntity(
            id=uuid4(),
            username=username,
            display_name=username,
            password_hash="hash",
            identity_sign_pub=self.keys.identity_sign_pub,
            identity_dh_pub=self.keys.identity_dh_pub,
            identity_dh_sig=self.keys.identity_dh_sig,
            created_at=now,
            updated_at=now,
        )
        self.spk = PrekeyBundleEntity(
            id=uuid4(),
            user_id=self.user.id,
            signed_prekey_pub=spk.prekey_pub_b64,
            signature=spk.signature_b64,
            is_active=True,
            created_at=now,
            expires_at=now + timedelta(days=7),
        )

    def bundle(self) -> PublicBundleResponseVO:
        return PublicBundleResponseVO(
            user_id=self.user.id,
            identity_sign_pub=self.user.identity_sign_pub,
            identity_dh_pub=self.user.identity_dh_pub,
            identity_dh_sig=self.user.identity_dh_sig,
            signed_prekey_id=self.spk.id,
            signed_prekey_pub=self.spk.signed_prekey_pub,
            signature=self.spk.signature,
            expires_at=self.spk.expires_at,
        )


class FakeUserRepo:
    def __init__(self, *accounts: _Account) -> None:
        self.users = {a.user.id: a.user for a in accounts}

    def get_by_id(self, user_id):
        return self.users.get(user_id)

    def get_by_username(self, username):
        return next((u for u in self.users.values() if u.username == username), None)

    def save(self, user):
        return user


class FakePrekeyRepo(PrekeyBundleRepositoryPort):
    def __init__(self, *accounts: _Account) -> None:
        self.bundles = {a.user.id: a.spk for a in accounts}

    def save(self, bundle):
        return bundle

    def get_active_by_user_id(self, user_id):
        return self.bundles.get(user_id)

    def deactivate_all_for_user(self, user_id) -> None:
        pass


class RealBundleUseCase(GetPublicBundlePort):
    def __init__(self, *accounts: _Account) -> None:
        self.accounts = {a.user.id: a for a in accounts}

    def execute(self, target_user_id):
        return self.accounts[target_user_id].bundle()


def _verify(sign_pub_b64: str, sig_b64: str, data_b64: str) -> bool:
    """Misma verificación que hace el cliente: ECDSA P-256 con firma raw r||s."""
    pub = ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), _b64url_decode(sign_pub_b64))
    sig = _b64url_decode(sig_b64)
    der = encode_dss_signature(int.from_bytes(sig[:32], "big"), int.from_bytes(sig[32:], "big"))
    try:
        pub.verify(der, _b64url_decode(data_b64), ec.ECDSA(hashes.SHA256()))
        return True
    except Exception:
        return False


def _build(mode, bob, mallory, *others, target="bob", attacker="mallory"):
    accounts = (bob, mallory, *others)
    return MaliciousBundleUseCase(
        inner=RealBundleUseCase(*accounts),
        user_repo=FakeUserRepo(*accounts),
        prekey_repo=FakePrekeyRepo(*accounts),
        mode=mode,
        target_username=target,
        attacker_username=attacker,
    )


def test_off_mode_returns_real_bundle():
    """
    ↳ MALICIOUS_MODE=off: el bundle de la víctima no se modifica
    """
    bob, mallory = _Account("bob"), _Account("mallory")
    result = _build(MaliciousMode.OFF, bob, mallory).execute(bob.user.id)
    assert result == bob.bundle()


def test_swap_spk_injects_attacker_prekey_with_invalid_signature():
    """
    ↳ swap_spk (A1): la signed prekey es la del atacante y su firma no verifica con la identidad de la víctima
    """
    bob, mallory = _Account("bob"), _Account("mallory")
    result = _build(MaliciousMode.SWAP_SPK, bob, mallory).execute(bob.user.id)

    assert result.identity_sign_pub == bob.user.identity_sign_pub
    assert result.signed_prekey_pub == mallory.spk.signed_prekey_pub
    assert result.signed_prekey_id == mallory.spk.id
    # Lo que comprueba el cliente: la firma de la SPK con la identidad de Bob falla.
    assert not _verify(result.identity_sign_pub, result.signature, result.signed_prekey_pub)
    assert _verify(bob.user.identity_sign_pub, bob.spk.signature, bob.spk.signed_prekey_pub)


def test_swap_identity_injects_consistent_attacker_identity():
    """
    ↳ swap_identity (A2): todas las firmas son válidas pero la identidad es la del atacante
    """
    bob, mallory = _Account("bob"), _Account("mallory")
    result = _build(MaliciousMode.SWAP_IDENTITY, bob, mallory).execute(bob.user.id)

    assert result.user_id == bob.user.id
    assert result.identity_sign_pub == mallory.user.identity_sign_pub
    assert result.identity_sign_pub != bob.user.identity_sign_pub
    # Las firmas verifican: solo el TOFU / safety number del cliente lo detecta.
    assert _verify(result.identity_sign_pub, result.identity_dh_sig, result.identity_dh_pub)
    assert _verify(result.identity_sign_pub, result.signature, result.signed_prekey_pub)


def test_other_users_are_not_affected():
    """
    ↳ El ataque solo afecta al bundle de la víctima configurada
    """
    bob, mallory, carol = _Account("bob"), _Account("mallory"), _Account("carol")
    use_case = _build(MaliciousMode.SWAP_IDENTITY, bob, mallory, carol)
    assert use_case.execute(carol.user.id) == carol.bundle()
    assert use_case.execute(mallory.user.id) == mallory.bundle()


def test_missing_attacker_account_returns_real_bundle():
    """
    ↳ Si la cuenta atacante no existe o no tiene prekey, se entrega el bundle real
    """
    bob, mallory = _Account("bob"), _Account("mallory")
    assert _build(MaliciousMode.SWAP_SPK, bob, mallory, attacker="nadie").execute(bob.user.id) == bob.bundle()

    use_case = _build(MaliciousMode.SWAP_SPK, bob, mallory)
    use_case._prekey_repo.bundles.pop(mallory.user.id)
    assert use_case.execute(bob.user.id) == bob.bundle()


def test_target_username_is_case_insensitive():
    """
    ↳ El usuario víctima se compara normalizado (minúsculas, sin espacios)
    """
    bob, mallory = _Account("bob"), _Account("mallory")
    use_case = _build(MaliciousMode.SWAP_SPK, bob, mallory, target=" Bob ", attacker="MALLORY")
    assert use_case.execute(bob.user.id).signed_prekey_pub == mallory.spk.signed_prekey_pub
