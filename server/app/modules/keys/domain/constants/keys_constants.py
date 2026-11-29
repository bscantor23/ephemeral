from enum import Enum

PREKEY_TTL_DAYS = 7


class MaliciousMode(str, Enum):
    """Modos del servidor malicioso (ataques A1 y A2 del modelo de amenazas)."""

    OFF = "off"
    SWAP_SPK = "swap_spk"
    SWAP_IDENTITY = "swap_identity"
