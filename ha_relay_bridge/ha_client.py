"""Minimal Home Assistant Core API client used by the bridge."""

from __future__ import annotations

import asyncio
import json
import urllib.error
import urllib.request
from collections.abc import Mapping
from typing import Any
from urllib.parse import quote

MAX_ENTITIES = 2_000
# Keep the full state list small enough to cross the WebSocket comfortably.
_KEEP_ATTRIBUTES = frozenset(
    {
        "friendly_name",
        "unit_of_measurement",
        "device_class",
        "icon",
        "brightness",
        "rgb_color",
        "color_temp_kelvin",
        "current_position",
        "percentage",
        "temperature",
        "hvac_action",
        "media_title",
    }
)


class HAError(Exception):
    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message


def normalize_state(payload: object) -> dict[str, Any]:
    if not isinstance(payload, Mapping):
        raise HAError("ha_invalid_response", "Home Assistant 返回的状态格式不正确")
    entity_id = payload.get("entity_id")
    state = payload.get("state")
    if not isinstance(entity_id, str) or not isinstance(state, str):
        raise HAError("ha_invalid_response", "Home Assistant 返回的状态缺少 entity_id 或 state")
    attributes = payload.get("attributes", {})
    if not isinstance(attributes, Mapping):
        attributes = {}

    def optional_string(name: str) -> str | None:
        value = payload.get(name)
        return value if isinstance(value, str) else None

    return {
        "entity_id": entity_id,
        "state": state,
        "attributes": dict(attributes),
        "last_changed": optional_string("last_changed"),
        "last_updated": optional_string("last_updated"),
    }


def _compact_state(item: object) -> dict[str, Any]:
    state = normalize_state(item)
    state["attributes"] = {
        key: value
        for key, value in state["attributes"].items()
        if key in _KEEP_ATTRIBUTES
    }
    return state


class HAClient:
    """Calls Supervisor-injected Home Assistant API endpoints over HTTP.

    `HOMEASSISTANT_API_URL` (or the local-fake URL in tests) is expected to be
    the API root, including `/api`.  No long-lived Home Assistant token belongs
    in the Android app or on the relay server; inside HAOS the Supervisor
    injects `SUPERVISOR_TOKEN` into this add-on only.
    """

    def __init__(self, base_url: str, token: str, *, timeout_s: float = 10.0) -> None:
        self._base_url = base_url.rstrip("/")
        self._token = token
        self._timeout_s = timeout_s

    async def get_state(self, entity_id: str) -> dict[str, Any]:
        payload = await self._request("GET", f"/states/{quote(entity_id, safe='')}")
        return normalize_state(payload)

    async def list_states(self) -> dict[str, Any]:
        payload = await self._request("GET", "/states")
        if not isinstance(payload, list):
            raise HAError("ha_invalid_response", "Home Assistant 返回的状态列表格式不正确")
        if len(payload) > MAX_ENTITIES:
            raise HAError("too_many_entities", f"Home Assistant 实体数量超过 {MAX_ENTITIES} 个上限")
        entities = [_compact_state(item) for item in payload]
        return {"entities": entities, "count": len(entities)}

    async def call_service(
        self,
        action: str,
        entity_id: str,
        *,
        extra_data: Mapping[str, Any] | None = None,
    ) -> None:
        domain, service = action.split(".", 1)
        payload: dict[str, Any] = {"entity_id": entity_id}
        if extra_data:
            payload.update(extra_data)
        await self._request(
            "POST",
            f"/services/{quote(domain, safe='')}/{quote(service, safe='')}",
            payload,
        )

    async def _request(
        self, method: str, path: str, payload: Mapping[str, Any] | None = None
    ) -> Any:
        return await asyncio.to_thread(self._request_sync, method, path, payload)

    def _request_sync(
        self, method: str, path: str, payload: Mapping[str, Any] | None
    ) -> Any:
        body = None if payload is None else json.dumps(payload).encode("utf-8")
        headers = {"Accept": "application/json"}
        if body is not None:
            headers["Content-Type"] = "application/json"
        if self._token:
            headers["Authorization"] = f"Bearer {self._token}"
        request = urllib.request.Request(
            f"{self._base_url}{path}", data=body, method=method, headers=headers
        )
        try:
            with urllib.request.urlopen(request, timeout=self._timeout_s) as response:
                raw = response.read()
        except urllib.error.HTTPError as exc:
            # Deliberately do not surface response bodies or tokens: they may
            # contain details the App does not need.  Keep only the status.
            if exc.code == 404:
                raise HAError("entity_not_found", "Home Assistant 中找不到该实体或服务") from exc
            if exc.code in (401, 403):
                raise HAError("ha_unauthorized", "本加载项无权调用 Home Assistant API") from exc
            if exc.code == 400:
                raise HAError("ha_bad_request", "Home Assistant API 拒绝了该请求")
            raise HAError("ha_http_error", f"Home Assistant API 返回 HTTP {exc.code}") from exc
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            raise HAError("ha_unreachable", "无法连接本机 Home Assistant API") from exc

        if not raw:
            return None
        try:
            return json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError) as exc:
            raise HAError("ha_invalid_response", "Home Assistant API 返回了非 JSON 响应") from exc
