"""Long-lived outbound WebSocket bridge between one HAOS add-on and the relay."""

from __future__ import annotations

import asyncio
import json
import logging
from collections.abc import Callable
from typing import Any

import websockets
from websockets.exceptions import ConnectionClosed

from .config import BridgeSettings
from .ha_client import HAClient, HAError

logger = logging.getLogger("ha_relay_bridge")

PROTOCOL_VERSION = 1
STATE_GET_ACTION = "state.get"
SERVICE_ACTIONS = frozenset(
    {"light.turn_on", "light.turn_off", "switch.turn_on", "switch.turn_off"}
)
SUPPORTED_ACTIONS = SERVICE_ACTIONS | {STATE_GET_ACTION}


class FatalBridgeError(Exception):
    """The relay rejected this bridge; reconnecting cannot fix it by itself."""


class BridgeRequestError(Exception):
    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message


async def _send_json(
    ws: Any, send_lock: asyncio.Lock, payload: dict[str, Any]
) -> None:
    async with send_lock:
        await ws.send(json.dumps(payload, ensure_ascii=False, separators=(",", ":")))


class RelayBridge:
    def __init__(
        self,
        settings: BridgeSettings,
        ha_client: HAClient,
        *,
        connect_factory: Callable[..., Any] | None = None,
        hello_timeout_s: float = 10.0,
    ) -> None:
        self.settings = settings
        self._ha = ha_client
        self._connect = connect_factory or websockets.connect
        self._allowed = frozenset(settings.allowed_entities)
        self._hello_timeout_s = hello_timeout_s

    async def run_forever(self) -> None:
        backoff = self.settings.reconnect_min_s
        while True:
            progress: dict[str, bool] = {"handshook": False}
            try:
                async with self._connect(
                    self.settings.relay_url,
                    ping_interval=None,
                    open_timeout=10.0,
                    close_timeout=5.0,
                    max_size=64 * 1024,
                ) as ws:
                    await self._serve(ws, progress)
            except asyncio.CancelledError:
                raise
            except FatalBridgeError:
                raise
            except Exception as exc:
                logger.warning(
                    "relay connection error (%s): %s", type(exc).__name__, exc
                )

            if progress["handshook"]:
                backoff = self.settings.reconnect_min_s
            logger.info("reconnecting to relay in %.1fs", backoff)
            await asyncio.sleep(backoff)
            backoff = min(backoff * 2, self.settings.reconnect_max_s)

    async def _serve(self, ws: Any, progress: dict[str, bool]) -> None:
        hello = {
            "type": "hello",
            "protocol": PROTOCOL_VERSION,
            "device_id": self.settings.device_id,
            "device_token": self.settings.device_token,
            "allowed_entities": sorted(self._allowed),
        }
        await ws.send(json.dumps(hello, ensure_ascii=False, separators=(",", ":")))

        try:
            raw = await asyncio.wait_for(ws.recv(), timeout=self._hello_timeout_s)
            first = json.loads(raw)
        except asyncio.TimeoutError as exc:
            raise ConnectionError("timed out waiting for relay hello response") from exc
        except (ValueError, TypeError) as exc:
            raise FatalBridgeError("relay sent a non-JSON handshake response") from exc

        if not isinstance(first, dict):
            raise FatalBridgeError("relay sent an invalid handshake response")
        if first.get("type") == "hello_error":
            error = first.get("error") if isinstance(first.get("error"), dict) else {}
            code = error.get("code", "rejected")
            message = error.get("message", "relay rejected the bridge")
            raise FatalBridgeError(f"{code}: {message}")
        if first.get("type") != "hello_ok":
            raise FatalBridgeError(f"unexpected handshake message: {first.get('type')!r}")
        if first.get("protocol") != PROTOCOL_VERSION:
            raise FatalBridgeError("relay does not speak protocol version 1")
        if first.get("device_id") != self.settings.device_id:
            raise FatalBridgeError("relay acknowledged a different device_id")

        interval_raw = first.get("heartbeat_interval_s")
        if (
            isinstance(interval_raw, bool)
            or not isinstance(interval_raw, (int, float))
            or interval_raw <= 0
        ):
            raise FatalBridgeError("relay sent an invalid heartbeat interval")
        interval = float(interval_raw)
        progress["handshook"] = True
        logger.info(
            "connected to relay device_id=%s allowed_entities=%d heartbeat=%.1fs",
            self.settings.device_id,
            len(self._allowed),
            interval,
        )

        send_lock = asyncio.Lock()
        heartbeat_task = asyncio.create_task(
            self._heartbeat_loop(ws, send_lock, interval)
        )
        request_tasks: set[asyncio.Task[None]] = set()
        try:
            while True:
                try:
                    raw = await ws.recv()
                except ConnectionClosed as exc:
                    logger.info("relay connection closed: %s", exc)
                    return
                if isinstance(raw, bytes):
                    try:
                        raw = raw.decode("utf-8")
                    except UnicodeDecodeError:
                        continue
                try:
                    data = json.loads(raw)
                except (ValueError, TypeError):
                    continue
                if not isinstance(data, dict):
                    continue

                message_type = data.get("type")
                if message_type == "request":
                    task = asyncio.create_task(
                        self._handle_request(ws, send_lock, data)
                    )
                    request_tasks.add(task)
                    task.add_done_callback(request_tasks.discard)
                elif message_type == "ping":
                    try:
                        await _send_json(ws, send_lock, {"type": "pong"})
                    except ConnectionClosed:
                        return
                # "pong" and unknown message types need no action.
        finally:
            heartbeat_task.cancel()
            for task in request_tasks:
                task.cancel()
            await asyncio.gather(
                heartbeat_task, *request_tasks, return_exceptions=True
            )

    async def _heartbeat_loop(
        self, ws: Any, send_lock: asyncio.Lock, interval: float
    ) -> None:
        while True:
            await asyncio.sleep(interval)
            await _send_json(ws, send_lock, {"type": "ping"})

    async def _handle_request(
        self, ws: Any, send_lock: asyncio.Lock, request: dict[str, Any]
    ) -> None:
        request_id = request.get("request_id")
        if not isinstance(request_id, str) or not request_id:
            logger.warning("ignoring relay request without a valid request_id")
            return
        try:
            data = await self._execute(request.get("action"), request.get("entity_id"))
            response: dict[str, Any] = {
                "type": "response",
                "request_id": request_id,
                "ok": True,
                "data": data,
            }
        except asyncio.CancelledError:
            raise
        except (BridgeRequestError, HAError) as exc:
            response = {
                "type": "response",
                "request_id": request_id,
                "ok": False,
                "error": {"code": exc.code, "message": exc.message},
            }
        except Exception:
            logger.exception("unexpected bridge error request_id=%s", request_id)
            response = {
                "type": "response",
                "request_id": request_id,
                "ok": False,
                "error": {
                    "code": "bridge_internal_error",
                    "message": "桥接处理请求时发生内部错误",
                },
            }
        try:
            await _send_json(ws, send_lock, response)
        except ConnectionClosed:
            logger.info("relay disconnected before response could be sent")

    async def _execute(self, action: Any, entity_id: Any) -> dict[str, Any]:
        if not isinstance(action, str) or action not in SUPPORTED_ACTIONS:
            raise BridgeRequestError("action_not_allowed", "该动作不在允许列表中")
        if not isinstance(entity_id, str) or entity_id not in self._allowed:
            raise BridgeRequestError("entity_not_allowed", "该实体不在加载项的允许列表中")
        if action != STATE_GET_ACTION and action.split(".", 1)[0] != entity_id.split(".", 1)[0]:
            raise BridgeRequestError("action_entity_mismatch", "动作与实体的域不匹配")

        if action == STATE_GET_ACTION:
            return await self._ha.get_state(entity_id)

        await self._ha.call_service(action, entity_id)
        # Read back instead of trusting a possibly empty service response.
        return await self._ha.get_state(entity_id)
