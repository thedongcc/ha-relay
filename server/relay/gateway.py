"""Application-layer command routing, idempotency and dispatch."""

from __future__ import annotations

import json
import logging
import math
import time
from collections.abc import Mapping
from typing import Any

from .config import Settings
from .errors import (
    ApiError,
    DeviceOfflineError,
    RequestTimeoutError,
)
from .hub import Hub
from .protocol import (
    STATE_GET_ACTION,
    STATES_LIST_ACTION,
    validate_action,
    validate_entity_id,
    validate_request_id,
)
from .store import Store, User

logger = logging.getLogger("relay.gateway")


class CommandGateway:
    def __init__(self, hub: Hub, store: Store, settings: Settings) -> None:
        self._hub = hub
        self._store = store
        self._settings = settings
        # Insertion order is also expiry order because the TTL is constant.
        self._cache: dict[
            tuple[str, str, str], tuple[float, dict[str, Any]]
        ] = {}
        self._inflight: set[tuple[str, str, str]] = set()

    @property
    def cache_size(self) -> int:
        return len(self._cache)

    async def execute(self, *, user: User, device_id: str, body: Any) -> dict[str, Any]:
        if not self._store.device_exists(device_id):
            raise ApiError(404, "device_not_found", "设备不存在或尚未连接")

        parsed = self._parse_body(body)
        request_id = parsed["request_id"]
        action = parsed["action"]
        entity_id = parsed["entity_id"]
        params = parsed.get("params", {})

        now = time.monotonic()
        self._prune_cache(now)
        key = (user.user_id, device_id, request_id)
        if key in self._cache:
            return self._cache[key][1]
        if key in self._inflight:
            raise ApiError(
                409,
                "request_in_progress",
                "相同 request_id 的请求仍在执行，请稍后重试",
                request_id=request_id,
            )

        session = self._hub.get(device_id)
        if session is None:
            raise ApiError(
                503,
                "device_offline",
                "设备当前不在线",
                headers={"Retry-After": "5"},
                request_id=request_id,
            )

        self._inflight.add(key)
        try:
            try:
                response = await self._hub.dispatch(
                    device_id,
                    action=action,
                    entity_id=entity_id,
                    timeout_s=self._settings.request_timeout_s,
                    params=params,
                )
            except DeviceOfflineError as exc:
                raise ApiError(
                    503,
                    "device_offline",
                    str(exc) or "设备当前不在线",
                    headers={"Retry-After": "5"},
                    request_id=request_id,
                ) from exc
            except RequestTimeoutError as exc:
                raise ApiError(
                    504,
                    "device_timeout",
                    "设备未在限定时间内响应，请稍后重试",
                    request_id=request_id,
                ) from exc

            normalized = self._interpret_response(response, request_id, action)
            result = {"request_id": request_id, "ok": True, "data": normalized}
            self._remember(key, result)
            return result
        finally:
            self._inflight.discard(key)

    def _parse_body(self, body: Any) -> dict[str, Any]:
        if not isinstance(body, Mapping):
            raise ApiError(400, "invalid_request", "请求体必须是 JSON 对象")

        request_id = body.get("request_id")
        try:
            request_id = validate_request_id(request_id)
        except ValueError as exc:
            raise ApiError(422, "invalid_request_id", "request_id 必须是 8-64 位字母、数字、下划线或连字符") from exc

        action = body.get("action")
        try:
            action = validate_action(action)
        except ValueError as exc:
            raise ApiError(
                422,
                "unsupported_action",
                "不支持该动作，动作格式应为 <域>.<服务>，例如 light.turn_on",
                request_id=request_id,
            ) from exc

        if action == STATES_LIST_ACTION:
            return {"request_id": request_id, "action": action, "entity_id": None}

        entity_id = body.get("entity_id")
        try:
            entity_id = validate_entity_id(entity_id)
        except ValueError as exc:
            raise ApiError(
                422, "invalid_entity_id", "entity_id 格式不正确", request_id=request_id
            ) from exc

        params: dict[str, Any] = {}
        if "brightness" in body:
            brightness = body["brightness"]
            if action != "light.turn_on":
                raise ApiError(
                    422,
                    "unsupported_parameter",
                    "brightness 仅适用于 light.turn_on",
                    request_id=request_id,
                )
            if (
                isinstance(brightness, bool)
                or not isinstance(brightness, int)
                or not 1 <= brightness <= 255
            ):
                raise ApiError(
                    422,
                    "invalid_brightness",
                    "brightness 必须是 1 到 255 之间的整数",
                    request_id=request_id,
                ) from None
            params["brightness"] = brightness

        if "value" in body:
            value = body["value"]
            if action not in ("number.set_value", "input_number.set_value"):
                raise ApiError(
                    422,
                    "unsupported_parameter",
                    "value 仅适用于 number.set_value 或 input_number.set_value",
                    request_id=request_id,
                )
            if (
                isinstance(value, bool)
                or not isinstance(value, (int, float))
                or not math.isfinite(value)
                or abs(value) > 1_000_000
            ):
                raise ApiError(
                    422,
                    "invalid_value",
                    "value 必须是有限数值",
                    request_id=request_id,
                ) from None
            params["value"] = value

        if "option" in body:
            option = body["option"]
            if action not in ("select.select_option", "input_select.select_option"):
                raise ApiError(
                    422,
                    "unsupported_parameter",
                    "option 仅适用于 select.select_option 或 input_select.select_option",
                    request_id=request_id,
                )
            if not isinstance(option, str) or not option.strip() or len(option) > 255:
                raise ApiError(
                    422,
                    "invalid_option",
                    "option 必须是长度不超过 255 的非空字符串",
                    request_id=request_id,
                ) from None
            params["option"] = option

        return {
            "request_id": request_id,
            "action": action,
            "entity_id": entity_id,
            "params": params,
        }

    def _interpret_response(
        self, response: Any, request_id: str, action: str
    ) -> dict[str, Any]:
        """Validate the bridge response and return the public data object."""

        if not isinstance(response, Mapping) or not isinstance(response.get("ok"), bool):
            raise ApiError(
                502,
                "bridge_protocol_error",
                "设备桥接返回了无法识别的响应",
                request_id=request_id,
            )

        if response["ok"] is False:
            raw_error = response.get("error")
            device_code = "device_error"
            message = "设备执行失败"
            if isinstance(raw_error, Mapping):
                if isinstance(raw_error.get("code"), str) and raw_error["code"]:
                    device_code = raw_error["code"][:64]
                if isinstance(raw_error.get("message"), str) and raw_error["message"]:
                    message = raw_error["message"][:500]
            raise ApiError(
                502,
                "device_error",
                message,
                request_id=request_id,
                extra={"device_code": device_code},
            )

        data = response.get("data")
        if not isinstance(data, Mapping):
            raise ApiError(
                502, "bridge_protocol_error", "设备桥接响应缺少 data", request_id=request_id
            )

        if action == STATES_LIST_ACTION:
            raw_entities = data.get("entities")
            if not isinstance(raw_entities, list):
                raise ApiError(
                    502,
                    "bridge_protocol_error",
                    "设备桥接响应缺少 entities 列表",
                    request_id=request_id,
                )
            if len(raw_entities) > self._settings.max_entities_per_response:
                raise ApiError(
                    502,
                    "bridge_protocol_error",
                    "设备返回的实体数量超过上限",
                    request_id=request_id,
                )
            entities = [
                self._normalize_state(item, request_id) for item in raw_entities
            ]
            return {"entities": entities, "count": len(entities)}

        return self._normalize_state(data, request_id)

    @staticmethod
    def _normalize_state(data: Mapping[str, Any], request_id: str) -> dict[str, Any]:
        entity_id = data.get("entity_id")
        state = data.get("state")
        attributes = data.get("attributes", {})
        if not isinstance(entity_id, str) or not isinstance(state, str) or not isinstance(attributes, Mapping):
            raise ApiError(
                502,
                "bridge_protocol_error",
                "设备桥接响应字段不完整",
                request_id=request_id,
            )

        def optional_string(name: str) -> str | None:
            value = data.get(name)
            return value if isinstance(value, str) else None

        try:
            # Round-trip the attributes through JSON so the REST layer can
            # always serialize exactly what the gateway promised to accept.
            attributes_dict = dict(attributes)
            json.dumps(attributes_dict)
        except (TypeError, ValueError) as exc:
            raise ApiError(
                502,
                "bridge_protocol_error",
                "设备桥接响应包含无法序列化的数据",
                request_id=request_id,
            ) from exc

        return {
            "entity_id": entity_id,
            "state": state,
            "attributes": attributes_dict,
            "last_changed": optional_string("last_changed"),
            "last_updated": optional_string("last_updated"),
        }

    def _remember(
        self, key: tuple[str, str, str], result: dict[str, Any]
    ) -> None:
        now = time.monotonic()
        self._prune_cache(now)
        self._cache[key] = (now + self._settings.idempotency_ttl_s, result)
        while len(self._cache) > self._settings.idempotency_cache_size:
            self._cache.pop(next(iter(self._cache)))

    def _prune_cache(self, now: float) -> None:
        while self._cache:
            key, (expires, _) = next(iter(self._cache.items()))
            if expires > now:
                break
            self._cache.pop(key, None)
