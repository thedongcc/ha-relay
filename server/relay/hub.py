"""In-memory registry of HAOS bridge connections and pending commands.

The registry is intentionally process-local: for the first demo a single relay
process owns every WebSocket.  Multi-instance routing is a later roadmap item.
"""

from __future__ import annotations

import asyncio
import logging
from dataclasses import dataclass, field
from typing import Any

from aiohttp import web

from .errors import DeviceOfflineError, EntityNotAllowedError, RequestTimeoutError

logger = logging.getLogger("relay.hub")


@dataclass(eq=False)
class DeviceSession:
    device_id: str
    ws: web.WebSocketResponse
    allowed_entities: frozenset[str]
    connected_at: str
    last_seen_at: str
    pending: dict[str, asyncio.Future[dict[str, Any]]] = field(default_factory=dict)
    send_lock: asyncio.Lock = field(default_factory=asyncio.Lock)
    state_lock: asyncio.Lock = field(default_factory=asyncio.Lock)
    closed: bool = False


class Hub:
    def __init__(self) -> None:
        self._sessions: dict[str, DeviceSession] = {}
        self._lock = asyncio.Lock()
        self._background: set[asyncio.Task[None]] = set()

    def get(self, device_id: str) -> DeviceSession | None:
        session = self._sessions.get(device_id)
        if session is None or session.closed:
            return None
        return session

    async def register(self, session: DeviceSession) -> DeviceSession | None:
        """Install a new session and supersede any old connection for the id."""

        async with self._lock:
            old = self._sessions.get(session.device_id)
            self._sessions[session.device_id] = session
        if old is not None and old is not session:
            old.closed = True
            self._fail_pending(old, "设备连接已被新的连接替换")
            self._spawn_close(old.ws, code=4001, message=b"replaced")
        return old

    async def unregister(self, session: DeviceSession) -> bool:
        """Remove a session if it is still current.

        Returns True only for the current session, so a stale handler cannot
        update presence for a newer connection with the same device_id.
        """

        async with self._lock:
            is_current = self._sessions.get(session.device_id) is session
            if is_current:
                del self._sessions[session.device_id]
        session.closed = True
        if is_current:
            self._fail_pending(session, "设备连接已断开")
        return is_current

    async def dispatch(
        self,
        device_id: str,
        *,
        action: str,
        entity_id: str,
        timeout_s: float,
    ) -> dict[str, Any]:
        """Send one request to a device and await its correlated response."""

        session = self.get(device_id)
        if session is None:
            raise DeviceOfflineError("设备当前不在线")
        # Re-check against the exact session that will receive the request: a
        # reconnect may have replaced it with a narrower allowlist since the
        # caller looked at the device.
        if entity_id not in session.allowed_entities:
            raise EntityNotAllowedError("该实体不在设备的允许列表中")

        bridge_request_id = __import__("uuid").uuid4().hex
        loop = asyncio.get_running_loop()
        future: asyncio.Future[dict[str, Any]] = loop.create_future()

        async with session.state_lock:
            if session.closed or session.ws.closed:
                raise DeviceOfflineError("设备当前不在线")
            session.pending[bridge_request_id] = future

        try:
            async with session.send_lock:
                if session.closed or session.ws.closed:
                    raise DeviceOfflineError("设备当前不在线")
                await session.ws.send_json(
                    {
                        "type": "request",
                        "request_id": bridge_request_id,
                        "action": action,
                        "entity_id": entity_id,
                    }
                )
        except DeviceOfflineError:
            session.pending.pop(bridge_request_id, None)
            if not future.done():
                future.cancel()
            raise
        except Exception as exc:  # closed socket / reset connection
            session.pending.pop(bridge_request_id, None)
            if not future.done():
                future.cancel()
            logger.warning("send to device %s failed: %r", device_id, exc)
            raise DeviceOfflineError("设备当前不在线") from exc

        try:
            return await asyncio.wait_for(future, timeout=timeout_s)
        except asyncio.TimeoutError as exc:
            raise RequestTimeoutError("设备未在限定时间内响应") from exc
        finally:
            session.pending.pop(bridge_request_id, None)

    async def close_all(self) -> None:
        sessions = list(self._sessions.values())
        self._sessions.clear()
        for session in sessions:
            session.closed = True
            self._fail_pending(session, "服务正在关闭")
        await asyncio.gather(
            *(self._close_quietly(session.ws, code=1001, message=b"server shutdown") for session in sessions),
            return_exceptions=True,
        )

    def _fail_pending(self, session: DeviceSession, message: str) -> None:
        pending = list(session.pending.values())
        session.pending.clear()
        for future in pending:
            if not future.done():
                future.set_exception(DeviceOfflineError(message))

    @staticmethod
    async def _close_quietly(
        ws: web.WebSocketResponse, *, code: int, message: bytes
    ) -> None:
        try:
            await ws.close(code=code, message=message)
        except asyncio.CancelledError:
            raise
        except Exception:  # already closed
            pass

    def _spawn_close(
        self, ws: web.WebSocketResponse, *, code: int, message: bytes
    ) -> None:
        task = asyncio.create_task(self._close_quietly(ws, code=code, message=message))
        self._background.add(task)
        task.add_done_callback(self._background.discard)
