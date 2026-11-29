from app.commons.config.settings import get_settings
from app.modules.auth.infrastructure.outbound.persistence.repositories.postgres_user_repository import (
    PostgresUserRepository,
)
from app.modules.keys.application.ports.get_public_bundle_port import (
    GetPublicBundlePort,
)
from app.modules.keys.application.ports.upload_prekey_port import UploadPrekeyPort
from app.modules.keys.application.use_cases.get_public_bundle_use_case import (
    GetPublicBundleUseCase,
)
from app.modules.keys.application.use_cases.malicious_bundle_use_case import (
    MaliciousBundleUseCase,
)
from app.modules.keys.application.use_cases.upload_prekey_use_case import (
    UploadPrekeyUseCase,
)
from app.modules.keys.domain.constants.keys_constants import MaliciousMode
from app.modules.keys.infrastructure.outbound.persistence.repositories.postgres_prekey_bundle_repository import (
    PostgresPrekeyBundleRepository,
)


def get_upload_prekey_use_case() -> UploadPrekeyPort:
    prekey_repo = PostgresPrekeyBundleRepository()
    return UploadPrekeyUseCase(prekey_repo=prekey_repo)


def get_public_bundle_use_case() -> GetPublicBundlePort:
    user_repo = PostgresUserRepository()
    prekey_repo = PostgresPrekeyBundleRepository()
    use_case: GetPublicBundlePort = GetPublicBundleUseCase(
        user_repo=user_repo,
        prekey_repo=prekey_repo,
    )

    settings = get_settings()
    mode = MaliciousMode(settings.MALICIOUS_MODE)
    if mode != MaliciousMode.OFF and settings.APP_ENV != "production":
        use_case = MaliciousBundleUseCase(
            inner=use_case,
            user_repo=user_repo,
            prekey_repo=prekey_repo,
            mode=mode,
            target_username=settings.MALICIOUS_TARGET_USERNAME,
            attacker_username=settings.MALICIOUS_ATTACKER_USERNAME,
        )
    return use_case
