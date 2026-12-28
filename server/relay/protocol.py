"""Wire-level constants and validation shared by REST and WebSocket code."""

from __future__ import annotations

import re
from collections.abc import Iterable
from typing import Any

PROTOCOL_VERSION = 1

STATE_GET_ACTION = "state.get"
SERVICE_ACTIONS = frozenset(
    {
        "light.turn_on",
        "light.turn_off",
        "switch.turn_on",
        "switch.turn_off",
    }
)
SUPPORTED_ACTIONS = SERVICE_ACTIONS | {STATE_GET_ACTION}

ENTITY_ID_RE = re.compile(r"^[a-z_][a-z0-9_]*\.[a-z0-9_]+$")
REQUEST_ID_RE = re.compile(r"^[A-Za-z0-9_-]{8,64}$")


def validate_entity_id(value: Any) -> str:
    """Return a canonical entity id or raise ValueError.

    This intentionally accepts only the shape Home Assistant uses for entity
    ids.  It is not a general URL or path validator.
    """

    if not isinstance(value, str) or not value or len(value) > 128:
        raise ValueError("entity_id must be a short string")
    if not ENTITY_ID_RE.fullmatch(value):
        raise ValueError("entity_id has an invalid format")
    return value


def validate_allowed_entities(values: Any, *, max_count: int) -> tuple[str, ...]:
    """Validate a bridge's entity allowlist and return a sorted unique tuple."""

    if not isinstance(values, list):
        raise ValueError("allowed_entities must be a list")
    if len(values) > max_count:
        raise ValueError(f"at most {max_count} allowed entities are supported")
    unique: set[str] = set()
    for value in values:
        unique.add(validate_entity_id(value))
    return tuple(sorted(unique))


def validate_request_id(value: Any) -> str:
    if not isinstance(value, str) or not REQUEST_ID_RE.fullmatch(value):
        raise ValueError("request_id must be 8-64 characters of [A-Za-z0-9_-]")
    return value


def validate_allowed_actions(values: Iterable[str]) -> tuple[str, ...]:
    unknown = sorted(set(values) - SUPPORTED_ACTIONS)
    if unknown:
        raise ValueError(f"unsupported actions: {', '.join(unknown)}")
    return tuple(sorted(set(values)))
