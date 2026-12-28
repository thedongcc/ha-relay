"""Bridge configuration from environment variables or Supervisor options.json."""

from __future__ import annotations

import json
import os
import re
from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlparse

ENTITY_ID_RE = re.compile(r"^[a-z_][a-z0-9_]*\.[a-z0-9_]+$")


@dataclass(frozen=True)
class BridgeSettings:
    relay_url: str
    device_id: str
    device_token: str
    allowed_entities: tuple[str, ...]
    ha_url: str = "http://supervisor/core/api"
    supervisor_token: str = ""
    ha_timeout_s: float = 10.0
    reconnect_min_s: float = 1.0
    reconnect_max_s: float = 30.0
    default_ping_interval_s: float = 20.0

    def __post_init__(self) -> None:
        if not self.device_id or not self.device_token:
            raise ValueError("device_id and device_token are required")
        parsed = urlparse(self.relay_url)
        if parsed.scheme not in ("ws", "wss") or not parsed.hostname:
            raise ValueError("relay_url must be a ws:// or wss:// URL")
        # A device token must never cross the network in clear text.  Plain ws
        # is allowed only for local loopback development / tests.
        if parsed.scheme == "ws" and parsed.hostname not in ("localhost", "127.0.0.1", "::1"):
            raise ValueError("refusing cleartext ws:// for a non-loopback relay; use wss://")
        if not self.allowed_entities:
            raise ValueError("allowed_entities must contain at least one entity id")
        for entity_id in self.allowed_entities:
            if not ENTITY_ID_RE.fullmatch(entity_id):
                raise ValueError(f"invalid entity id in allowed_entities: {entity_id!r}")
        if len(set(self.allowed_entities)) != len(self.allowed_entities):
            raise ValueError("allowed_entities contains duplicates")
        if self.ha_timeout_s <= 0 or self.reconnect_min_s <= 0 or self.reconnect_max_s < self.reconnect_min_s:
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


def _parse_entities(raw: object) -> tuple[str, ...]:
    if isinstance(raw, str):
        items = [item.strip() for item in raw.split(",") if item.strip()]
    elif isinstance(raw, (list, tuple)) and all(isinstance(item, str) for item in raw):
        items = [item.strip() for item in raw if item.strip()]
    else:
        raise ValueError("allowed_entities must be a list of strings or a comma-separated string")
    # De-duplicate while preserving deterministic order.
    return tuple(dict.fromkeys(items))


def load_settings(
    environ: Mapping[str, str] | None = None, *, options_path: str | None = None
) -> BridgeSettings:
    env = os.environ if environ is None else environ
    path_value = options_path or env.get("RELAY_OPTIONS_FILE", "/data/options.json")
    options = _read_options(Path(path_value))

    def pick(env_name: str, option_name: str, default: object = None) -> object:
        value = env.get(env_name)
        if value is not None and value != "":
            return value
        if option_name in options:
            return options[option_name]
        return default

    relay_url = pick("RELAY_URL", "relay_url")
    device_id = pick("DEVICE_ID", "device_id")
    device_token = pick("DEVICE_TOKEN", "device_token")
    entities_raw = pick("ALLOWED_ENTITIES", "allowed_entities")
    if not isinstance(relay_url, str) or not isinstance(device_id, str) or not isinstance(device_token, str):
        raise ValueError("RELAY_URL, DEVICE_ID and DEVICE_TOKEN are required strings")
    if entities_raw is None:
        raise ValueError("ALLOWED_ENTITIES / allowed_entities is required")
    if not device_token:
        raise ValueError("device_token is empty; configure it in the add-on options")

    ha_url = str(pick("HA_URL", "ha_url", "http://supervisor/core/api"))
    supervisor_token = str(pick("SUPERVISOR_TOKEN", "supervisor_token", ""))
    if ha_url.rstrip("/") == "http://supervisor/core/api" and not supervisor_token:
        raise ValueError("SUPERVISOR_TOKEN is required when using the default Supervisor API URL")

    return BridgeSettings(
        relay_url=relay_url,
        device_id=device_id,
        device_token=device_token,
        allowed_entities=_parse_entities(entities_raw),
        ha_url=ha_url.rstrip("/"),
        supervisor_token=supervisor_token,
        ha_timeout_s=_positive_float(pick("HA_TIMEOUT_S", "ha_timeout_s", 10.0), "ha_timeout_s"),
        reconnect_min_s=_positive_float(pick("RECONNECT_MIN_S", "reconnect_min_s", 1.0), "reconnect_min_s"),
        reconnect_max_s=_positive_float(pick("RECONNECT_MAX_S", "reconnect_max_s", 30.0), "reconnect_max_s"),
        default_ping_interval_s=_positive_float(
            pick("PING_INTERVAL_S", "ping_interval_s", 20.0), "ping_interval_s"
        ),
    )
