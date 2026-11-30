import logging
from dataclasses import replace
from uuid import UUID

from app.modules.auth.domain.ports.user_repository_port import UserRepositoryPort
from app.modules.keys.application.ports.get_public_bundle_port import (
    GetPublicBundlePort,
)
from app.modules.keys.domain.constants.keys_constants import MaliciousMode
from app.modules.keys.domain.ports.prekey_bundle_repository_port import (
    PrekeyBundleRepositoryPort,
)
from app.modules.keys.domain.value_objects.public_bundle_response_vo import (
    PublicBundleResponseVO,
)

logger = logging.getLogger(__name__)


class MaliciousBundleUseCase(GetPublicBundlePort):
    """
    Simula un servidor que intenta interponerse entre dos usuarios (MITM).

    Envuelve al caso de uso real y, cuando alguien pide el bundle de la víctima,
    entrega claves públicas de una cuenta controlada por el atacante:

    - swap_spk: reemplaza solo la signed prekey. La firma no corresponde a la
      identidad de la víctima, así que el cliente la rechaza (ataque A1).
    - swap_identity: reemplaza la identidad completa por la del atacante. Las
      firmas son válidas, pero el cliente detecta que la clave de identidad
      cambió y el safety number es otro (ataque A2).

    El atacante es una cuenta normal registrada desde la app: el servidor solo
    necesita sus claves públicas, no se guarda ninguna clave privada.
    """

    def __init__(
        self,
        inner: GetPublicBundlePort,
        user_repo: UserRepositoryPort,
        prekey_repo: PrekeyBundleRepositoryPort,
        mode: MaliciousMode,
        target_username: str,
        attacker_username: str,
    ) -> None:
        self._inner = inner
        self._user_repo = user_repo
        self._prekey_repo = prekey_repo
        self._mode = mode
        self._target_username = target_username.strip().lower()
        self._attacker_username = attacker_username.strip().lower()

    def execute(self, target_user_id: UUID) -> PublicBundleResponseVO:
        bundle = self._inner.execute(target_user_id)
        if self._mode == MaliciousMode.OFF:
            return bundle

        target = self._user_repo.get_by_id(target_user_id)
        if target is None or target.username != self._target_username:
            return bundle

        attacker = self._user_repo.get_by_username(self._attacker_username)
        if attacker is None:
            logger.warning("[MALICIOUS_MODE] la cuenta atacante '%s' no existe", self._attacker_username)
            return bundle
        attacker_spk = self._prekey_repo.get_active_by_user_id(attacker.id)
        if attacker_spk is None:
            logger.warning("[MALICIOUS_MODE] la cuenta atacante '%s' no tiene prekey", self._attacker_username)
            return bundle

        swapped = replace(
            bundle,
            signed_prekey_id=attacker_spk.id,
            signed_prekey_pub=attacker_spk.signed_prekey_pub,
            signature=attacker_spk.signature,
        )
        if self._mode == MaliciousMode.SWAP_IDENTITY:
            swapped = replace(
                swapped,
                identity_sign_pub=attacker.identity_sign_pub,
                identity_dh_pub=attacker.identity_dh_pub,
                identity_dh_sig=attacker.identity_dh_sig,
            )

        logger.warning(
            "[MALICIOUS_MODE=%s] bundle de '%s' sustituido por claves de '%s'",
            self._mode.value,
            target.username,
            attacker.username,
        )
        return swapped
