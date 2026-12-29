"""Runtime settings, all read from RELAY_* environment variables."""

from __future__ import annotations

import os
from dataclasses import dataclass, field

DEFAULT_USERNAME = "admin"
DEFAULT_PASSWORD = "admin123"


def _env_float(name: str, default: float) -> float:
    raw = os.getenv(name)
    if raw is None or raw == "":
        return default
    try:
        value = float(raw)
    except ValueError as exc:
        raise ValueError(f"{name} must be a number") from exc
    if value <= 0:
        raise ValueError(f"{name} must be greater than zero")
    return value


def _env_int(name: str, default: int) -> int:
    raw = os.getenv(name)
    if raw is None or raw == "":
        return default
    try:
        return int(raw)
    except ValueError as exc:
        raise ValueError(f"{name} must be an integer") from exc


@dataclass(frozen=True)
class Settings:
    host: str = "0.0.0.0"
    port: int = 8080
    database_path: str = "./data/relay.db"
    username: str = DEFAULT_USERNAME
    password: str = field(default=DEFAULT_PASSWORD, repr=False)
    session_ttl_s: float = 30 * 24 * 3600
    request_timeout_s: float = 15.0
    heartbeat_interval_s: float = 20.0
    heartbeat_timeout_s: float = 60.0
    hello_timeout_s: float = 10.0
    idempotency_ttl_s: float = 60.0
    idempotency_cache_size: int = 5_000
    max_entities_per_response: int = 2_000
    log_level: str = "INFO"

    def __post_init__(self) -> None:
        if not 1 <= self.port <= 65535:
            raise ValueError("port must be in 1..65535")
        if self.heartbeat_timeout_s <= self.heartbeat_interval_s:
            raise ValueError("heartbeat_timeout_s must be greater than heartbeat_interval_s")
        if not self.username or not self.password:
            raise ValueError("username and password must not be empty")
        if self.session_ttl_s <= 0:
            raise ValueError("session_ttl_s must be greater than zero")
        if self.max_entities_per_response < 1:
            raise ValueError("max_entities_per_response must be at least 1")
        if self.idempotency_cache_size < 1:
            raise ValueError("idempotency_cache_size must be at least 1")

    @classmethod
    def from_env(cls) -> "Settings":
        return cls(
            host=os.getenv("RELAY_HOST", "0.0.0.0"),
            port=_env_int("RELAY_PORT", 8080),
            database_path=os.getenv("RELAY_DB_PATH", "./data/relay.db"),
            username=os.getenv("RELAY_USERNAME", DEFAULT_USERNAME).strip() or DEFAULT_USERNAME,
            password=os.getenv("RELAY_PASSWORD", DEFAULT_PASSWORD) or DEFAULT_PASSWORD,
            session_ttl_s=_env_float("RELAY_SESSION_TTL_S", 30 * 24 * 3600),
            request_timeout_s=_env_float("RELAY_REQUEST_TIMEOUT_S", 15.0),
            heartbeat_interval_s=_env_float("RELAY_HEARTBEAT_INTERVAL_S", 20.0),
            heartbeat_timeout_s=_env_float("RELAY_HEARTBEAT_TIMEOUT_S", 60.0),
            hello_timeout_s=_env_float("RELAY_HELLO_TIMEOUT_S", 10.0),
            idempotency_ttl_s=_env_float("RELAY_IDEMPOTENCY_TTL_S", 60.0),
            idempotency_cache_size=_env_int("RELAY_IDEMPOTENCY_CACHE_SIZE", 5_000),
            max_entities_per_response=_env_int("RELAY_MAX_ENTITIES_PER_RESPONSE", 2_000),
            log_level=os.getenv("RELAY_LOG_LEVEL", "INFO").upper(),
        )
