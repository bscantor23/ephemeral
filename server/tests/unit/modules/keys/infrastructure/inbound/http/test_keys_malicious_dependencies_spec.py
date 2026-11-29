from app.commons.config.settings import Settings
from app.modules.keys.application.use_cases.get_public_bundle_use_case import (
    GetPublicBundleUseCase,
)
from app.modules.keys.application.use_cases.malicious_bundle_use_case import (
    MaliciousBundleUseCase,
)
from app.modules.keys.infrastructure.inbound.http import dependencies


def _settings(**overrides) -> Settings:
    base = {
        "APP_ENV": "development",
        "API_PORT": 8000,
        "POSTGRES_DB": "db",
        "POSTGRES_USER": "user",
        "POSTGRES_PASSWORD": "test_insecure_local_only",
        "ENABLE_PURGE_WORKER": False,
    }
    return Settings(**{**base, **overrides})


def test_bundle_use_case_is_real_by_default(monkeypatch):
    """
    ↳ Sin MALICIOUS_MODE se usa el caso de uso real
    """
    monkeypatch.setattr(dependencies, "get_settings", lambda: _settings())
    assert isinstance(dependencies.get_public_bundle_use_case(), GetPublicBundleUseCase)


def test_bundle_use_case_is_wrapped_when_malicious_mode_is_on(monkeypatch):
    """
    ↳ Con MALICIOUS_MODE=swap_spk el caso de uso se envuelve con el servidor malicioso
    """
    monkeypatch.setattr(
        dependencies,
        "get_settings",
        lambda: _settings(MALICIOUS_MODE="swap_spk", MALICIOUS_TARGET_USERNAME="bob", MALICIOUS_ATTACKER_USERNAME="mallory"),
    )
    assert isinstance(dependencies.get_public_bundle_use_case(), MaliciousBundleUseCase)


def test_malicious_mode_is_ignored_in_production(monkeypatch):
    """
    ↳ En APP_ENV=production el modo malicioso nunca se activa
    """
    monkeypatch.setattr(
        dependencies,
        "get_settings",
        lambda: _settings(APP_ENV="production", MALICIOUS_MODE="swap_identity"),
    )
    assert isinstance(dependencies.get_public_bundle_use_case(), GetPublicBundleUseCase)
