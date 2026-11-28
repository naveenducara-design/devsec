"""Runtime configuration — all values come from the environment (12-factor).

Secrets (JWT_SECRET, DATABASE_URL) are injected by Kubernetes Secrets, never baked
into the image or committed to git.
"""
import os
from functools import lru_cache


def _secret(name: str, default: str = "") -> str:
    """Read NAME_FILE (a mounted secret file) if set, else env var NAME.
    Files are preferred: env vars leak via /proc, crash dumps and `kubectl describe`."""
    path = os.environ.get(f"{name}_FILE")
    if path:
        with open(path, encoding="utf-8") as fh:
            return fh.read().strip()
    return os.environ.get(name, default)


class Settings:
    def __init__(self) -> None:
        self.database_url: str = _secret("DATABASE_URL", "sqlite:///./payments.db")
        self.jwt_secret: str = _secret("JWT_SECRET")
        self.jwt_algorithm: str = "HS256"
        self.jwt_ttl_minutes: int = int(os.environ.get("JWT_TTL_MINUTES", "15"))
        self.env: str = os.environ.get("APP_ENV", "dev")

        if self.env != "dev" and len(self.jwt_secret) < 32:
            raise RuntimeError("JWT_SECRET must be set (>=32 chars) outside dev")
        if not self.jwt_secret:
            # dev-only ephemeral secret; tokens die with the process
            self.jwt_secret = os.urandom(32).hex()


@lru_cache
def get_settings() -> Settings:
    return Settings()
