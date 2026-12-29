"""Bridge configuration from environment variables or Supervisor options.json."""

from __future__ import annotations

import json
import os
import re
import secrets
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlparse, urlunparse

ENTITY_ID_RE = re.compile(r"^[a-z_][a-z0-9_]*\.[a-z0-9_]+$")
DEVICE_ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")
DOMAIN_RE = re.compile(r"^[a-z][a-z0-9_]*$")
DEFAULT_DEVICE_NAME = "Home Assistant"


def normalize_relay_url(raw: str) -> str:
    """Turn a bare server address into the bridge WebSocket URL.

    Accepted inputs: ``192.168.1.10:8080``, ``relay.example.com``,
    ``http://host:8080``, ``https://host``, ``ws://host:8080/ws/bridge`` and
    ``wss://host/ws/bridge``.  Plain HTTP addresses map to ``ws://`` so the
    server works without any TLS certificate.
    """

    value = raw.strip()
    if not value:
        raise ValueError("relay_url is required (for example 192.168.1.10:8080)")
    if "://" not in value:
        value = "ws://" + value
    parsed = urlparse(value)
    scheme = parsed.scheme.lower()
    if scheme not in ("http", "https", "ws", "wss") or not parsed.hostname:
        raise ValueError("relay_url must be a server address such as 192.168.1.10:8080")
    ws_scheme = {"http": "ws", "https": "wss", "ws": "ws", "wss": "wss"}[scheme]
    path = parsed.path.rstrip("/")
    if not path.endswith("/ws/bridge"):
        path = path + "/ws/bridge"
    try:
        port = parsed.port
    except ValueError as exc:
        raise ValueError("relay_url has an invalid port") from exc
    host = parsed.hostname
    if ":" in host and not host.startswith("["):
        host = f"[{host}]"
    netloc = f"{host}:{port}" if port is not None else host
    return urlunparse((ws_scheme, netloc, path, "", "", ""))


def _parse_bool(value: object, name: str) -> bool:
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)) and value in (0, 1):
        return bool(value)
    if isinstance(value, str):
        lowered = value.strip().lower()
        if lowered in ("1", "true", "yes", "on"):
            return True
        if lowered in ("0", "false", "no", "off", ""):
            return False
    raise ValueError(f"{name} must be a boolean")


def parse_allowed_domains(raw: object) -> tuple[str, ...]:
    """Parse an optional comma-separated list / list of allowed domains.

    Empty means all domains are allowed (backwards compatible default).
    """

    if raw is None or raw == "":
        return ()
    if isinstance(raw, str):
        items = [item.strip().lower() for item in raw.split(",") if item.strip()]
    elif isinstance(raw, Sequence) and not isinstance(raw, (bytes, bytearray)):
        items = []
        for item in raw:
            if not isinstance(item, str):
                raise ValueError("allowed_domains must contain strings")
            if item.strip():
                items.append(item.strip().lower())
    else:
        raise ValueError("allowed_domains must be a comma-separated string or a list")
    for domain in items:
        if not DOMAIN_RE.fullmatch(domain):
            raise ValueError(f"invalid domain in allowed_domains: {domain!r}")
    return tuple(dict.fromkeys(items))


@dataclass(frozen=True)
class BridgeSettings:
    relay_url: str
    device_id: str
    device_name: str = DEFAULT_DEVICE_NAME
    read_only: bool = False
    allowed_domains: tuple[str, ...] = ()
    ha_url: str = "http://supervisor/core/api"
    supervisor_token: str = ""
    ha_timeout_s: float = 10.0
    reconnect_min_s: float = 1.0
    reconnect_max_s: float = 30.0
    default_ping_interval_s: float = 20.0
    heartbeat_timeout_s: float = 60.0

    def __post_init__(self) -> None:
        if not self.device_id or not DEVICE_ID_RE.fullmatch(self.device_id):
            raise ValueError("device_id must be 1-64 characters of [A-Za-z0-9_-]")
        parsed = urlparse(self.relay_url)
        if parsed.scheme not in ("ws", "wss") or not parsed.hostname:
            raise ValueError("relay_url must resolve to a ws:// or wss:// URL")
        if not self.device_name.strip():
            raise ValueError("device_name must not be empty")
        for domain in self.allowed_domains:
            if not DOMAIN_RE.fullmatch(domain):
                raise ValueError(f"invalid domain in allowed_domains: {domain!r}")
        if (
            self.ha_timeout_s <= 0
            or self.reconnect_min_s <= 0
            or self.reconnect_max_s < self.reconnect_min_s
            or self.heartbeat_timeout_s <= 0
        ):
            raise ValueError("timeouts and reconnect delays must be positive")
        if not self.ha_url.startswith(("http://", "https://")):
            raise ValueError("ha_url must start with http:// or https://")


def _positive_float(value: object, name: str) -> float:
    try:
        result = float(value)  # type: ignore[arg-type]
    except (TypeError, ValueError) as exc:
        raise ValueError(f"{name} must be a number") from exc
    if result <= 0:
        raise ValueError(f"{name} must be greater than zero")
    return result


def _read_options(path: Path) -> Mapping[str, object]:
    if not path.is_file():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise ValueError(f"cannot read Supervisor options from {path}: {exc}") from exc
    if not isinstance(data, dict):
        raise ValueError("Supervisor options must be a JSON object")
    return data


def load_or_create_device_id(data_dir: Path) -> str:
    """Return a stable device id for this add-on installation."""

    path = data_dir / "device_id"
    try:
        existing = path.read_text(encoding="utf-8").strip()
    except OSError:
        existing = ""
    if existing and DEVICE_ID_RE.fullmatch(existing):
        return existing
    generated = "ha_" + secrets.token_hex(4)
    try:
        data_dir.mkdir(parents=True, exist_ok=True)
        path.write_text(generated + "\n", encoding="utf-8")
    except OSError:
        # A read-only /data still lets the bridge work for this run.
        pass
    return generated


def load_settings_from_options(
    options: Mapping[str, object],
    environ: Mapping[str, str] | None = None,
) -> BridgeSettings:
    env = os.environ if environ is None else environ

    def pick(env_name: str, option_name: str, default: object = None) -> object:
        value = env.get(env_name)
        if value is not None and value != "":
            return value
        if option_name in options and options[option_name] not in (None, ""):
            return options[option_name]
        return default

    relay_url_raw = pick("RELAY_URL", "relay_url")
    if not isinstance(relay_url_raw, str):
        raise ValueError("relay_url is required (for example 192.168.1.10:8080)")
    relay_url = normalize_relay_url(relay_url_raw)

    device_id_raw = pick("DEVICE_ID", "device_id")
    if isinstance(device_id_raw, str) and device_id_raw.strip():
        device_id = device_id_raw.strip()
        if not DEVICE_ID_RE.fullmatch(device_id):
            raise ValueError("device_id must be 1-64 characters of [A-Za-z0-9_-]")
    else:
        data_dir = Path(str(env.get("RELAY_DATA_DIR", "/data")))
        device_id = load_or_create_device_id(data_dir)

    device_name_raw = pick("DEVICE_NAME", "device_name", DEFAULT_DEVICE_NAME)
    device_name = str(device_name_raw).strip()[:80] or DEFAULT_DEVICE_NAME

    read_only_raw = pick("READ_ONLY", "read_only", False)
    read_only = _parse_bool(read_only_raw, "read_only")

    domains_raw = pick("ALLOWED_DOMAINS", "allowed_domains", "")
    allowed_domains = parse_allowed_domains(domains_raw)

    ha_url = str(pick("HA_URL", "ha_url", "http://supervisor/core/api"))
    supervisor_token = str(pick("SUPERVISOR_TOKEN", "supervisor_token", ""))
    if ha_url.rstrip("/") == "http://supervisor/core/api" and not supervisor_token:
        raise ValueError("SUPERVISOR_TOKEN is required when using the default Supervisor API URL")

    return BridgeSettings(
        relay_url=relay_url,
        device_id=device_id,
        device_name=device_name,
        read_only=read_only,
        allowed_domains=allowed_domains,
        ha_url=ha_url.rstrip("/"),
        supervisor_token=supervisor_token,
        ha_timeout_s=_positive_float(pick("HA_TIMEOUT_S", "ha_timeout_s", 10.0), "ha_timeout_s"),
        reconnect_min_s=_positive_float(pick("RECONNECT_MIN_S", "reconnect_min_s", 1.0), "reconnect_min_s"),
        reconnect_max_s=_positive_float(pick("RECONNECT_MAX_S", "reconnect_max_s", 30.0), "reconnect_max_s"),
        default_ping_interval_s=_positive_float(
            pick("PING_INTERVAL_S", "ping_interval_s", 20.0), "ping_interval_s"
        ),
        heartbeat_timeout_s=_positive_float(
            pick("HEARTBEAT_TIMEOUT_S", "heartbeat_timeout_s", 60.0),
            "heartbeat_timeout_s",
        ),
    )


def load_settings(
    environ: Mapping[str, str] | None = None, *, options_path: str | None = None
) -> BridgeSettings:
    env = os.environ if environ is None else environ
    path_value = options_path or env.get("RELAY_OPTIONS_FILE", "/data/options.json")
    options = _read_options(Path(path_value))
    return load_settings_from_options(options, env)
