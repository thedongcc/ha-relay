"""Long-lived outbound WebSocket bridge between one HAOS add-on and the relay."""

from __future__ import annotations

import asyncio
import json
import logging
import re
from collections.abc import Callable
from typing import Any

import websockets
from websockets.exceptions import ConnectionClosed

from .config import BridgeSettings
from .ha_client import HAClient, HAError

logger = logging.getLogger("ha_relay_bridge")

PROTOCOL_VERSION = 2
STATE_GET_ACTION = "state.get"
STATES_LIST_ACTION = "states.list"
SERVICE_ACTION_RE = re.compile(r"^[a-z][a-z0-9_]*\.[a-z][a-z0-9_]*$")
ENTITY_ID_RE = re.compile(r"^[a-z_][a-z0-9_]*\.[a-z0-9_]+$")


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
            except FatalBridgeError as exc:
                # Keep retrying even if the relay rejected the handshake (for
                # example while the server is being upgraded or restarted).
                logger.error(
                    "relay rejected the bridge (%s); will retry with backoff", exc
                )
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
            "name": self.settings.device_name,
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
            raise FatalBridgeError(f"relay does not speak protocol version {PROTOCOL_VERSION}")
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
            "connected to relay device_id=%s name=%r heartbeat=%.1fs",
            self.settings.device_id,
            self.settings.device_name,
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
                    raw = await asyncio.wait_for(
                        ws.recv(), timeout=self.settings.heartbeat_timeout_s
                    )
                except asyncio.TimeoutError as exc:
                    # No pong/request from the relay for too long: the TCP
                    # connection is probably half-open. Close and reconnect.
                    logger.warning(
                        "relay heartbeat timeout after %.1fs; reconnecting",
                        self.settings.heartbeat_timeout_s,
                    )
                    raise ConnectionError("relay heartbeat timeout") from exc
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
        try:
            while True:
                await asyncio.sleep(interval)
                await _send_json(ws, send_lock, {"type": "ping"})
        except (ConnectionClosed, OSError, RuntimeError):
            logger.info("heartbeat send failed; waiting for reconnect")
            return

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
        if not isinstance(action, str):
            raise BridgeRequestError("action_not_allowed", "动作格式不正确")
        if action == STATES_LIST_ACTION:
            return await self._ha.list_states()
        if action != STATE_GET_ACTION and not SERVICE_ACTION_RE.fullmatch(action):
            raise BridgeRequestError(
                "action_not_allowed", "动作格式应为 <域>.<服务>，例如 light.turn_on"
            )
        if not isinstance(entity_id, str) or not ENTITY_ID_RE.fullmatch(entity_id):
            raise BridgeRequestError("invalid_entity_id", "entity_id 格式不正确")

        if action == STATE_GET_ACTION:
            return await self._ha.get_state(entity_id)

        await self._ha.call_service(action, entity_id)
        # Read back instead of trusting a possibly empty service response.
        return await self._ha.get_state(entity_id)
