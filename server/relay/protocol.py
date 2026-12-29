"""Wire-level constants and validation shared by REST and WebSocket code."""

from __future__ import annotations

import re
from typing import Any

PROTOCOL_VERSION = 2

STATE_GET_ACTION = "state.get"
STATES_LIST_ACTION = "states.list"

ENTITY_ID_RE = re.compile(r"^[a-z_][a-z0-9_]*\.[a-z0-9_]+$")
# Any Home Assistant service call, e.g. light.turn_on or homeassistant.toggle.
SERVICE_ACTION_RE = re.compile(r"^[a-z][a-z0-9_]*\.[a-z][a-z0-9_]*$")
REQUEST_ID_RE = re.compile(r"^[A-Za-z0-9_-]{8,64}$")
DEVICE_ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")


def validate_device_id(value: Any) -> str:
    if not isinstance(value, str) or not DEVICE_ID_RE.fullmatch(value):
        raise ValueError("device_id must be 1-64 characters of [A-Za-z0-9_-]")
    return value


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


def validate_action(value: Any) -> str:
    if not isinstance(value, str) or not value or len(value) > 128:
        raise ValueError("action must be a short string")
    if value in (STATE_GET_ACTION, STATES_LIST_ACTION):
        return value
    if not SERVICE_ACTION_RE.fullmatch(value):
        raise ValueError("action must look like <domain>.<service>")
    return value


def validate_request_id(value: Any) -> str:
    if not isinstance(value, str) or not REQUEST_ID_RE.fullmatch(value):
        raise ValueError("request_id must be 8-64 characters of [A-Za-z0-9_-]")
    return value
