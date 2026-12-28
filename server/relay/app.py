"""aiohttp application: REST for the Android app, WebSocket for HAOS bridges."""

from __future__ import annotations

import asyncio
import hmac
import json
import logging
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from aiohttp import WSMsgType, web

from . import __version__
from .config import Settings
from .errors import ApiError
from .gateway import CommandGateway
from .hub import DeviceSession, Hub
from .protocol import (
    PROTOCOL_VERSION,
    validate_allowed_entities,
)
from .store import Device, Store, User, utc_now_iso

logger = logging.getLogger("relay.app")


@dataclass
class RelayState:
    settings: Settings
    store: Store
    hub: Hub
    gateway: CommandGateway


STATE_KEY: web.AppKey[RelayState] = web.AppKey("relay_state", RelayState)


def _state(request: web.Request) -> RelayState:
    return request.app[STATE_KEY]


def _error_response(
    status: int,
    code: str,
    message: str,
    *,
    headers: dict[str, str] | None = None,
    request_id: str | None = None,
    extra: dict[str, Any] | None = None,
) -> web.Response:
    error: dict[str, Any] = {"code": code, "message": message}
    if request_id:
        error["request_id"] = request_id
    if extra:
        error.update(extra)
    return web.json_response({"ok": False, "error": error}, status=status, headers=headers)


@web.middleware
async def _error_middleware(request: web.Request, handler: Any) -> web.StreamResponse:
    try:
        return await handler(request)
    except ApiError as exc:
        return _error_response(
            exc.status,
            exc.code,
            exc.message,
            headers=exc.headers,
            request_id=exc.request_id,
            extra=exc.extra,
        )
    except web.HTTPRequestEntityTooLarge:
        return _error_response(413, "payload_too_large", "请求体过大")
    except web.HTTPException as exc:
        return _error_response(exc.status, "http_error", exc.reason or "HTTP 请求失败")
    except asyncio.CancelledError:
        raise
    except Exception:
        logger.exception("unhandled error while serving %s %s", request.method, request.path)
        return _error_response(500, "internal_error", "服务器内部错误")


def _bearer_token(request: web.Request, *, label: str = "用户令牌") -> str:
    header = request.headers.get("Authorization", "")
    parts = header.split(None, 1)
    if len(parts) != 2 or parts[0].lower() != "bearer" or not parts[1].strip():
        raise ApiError(
            401,
            "missing_token",
            f"缺少 Authorization: Bearer <{label}>",
            headers={"WWW-Authenticate": "Bearer"},
        )
    return parts[1].strip()


def _authenticated_user(request: web.Request) -> User:
    state = _state(request)
    user = state.store.authenticate_user(_bearer_token(request))
    if user is None:
        raise ApiError(
            401,
            "invalid_token",
            "用户令牌无效",
            headers={"WWW-Authenticate": "Bearer"},
        )
    return user


def _authenticated_admin(request: web.Request) -> None:
    settings = _state(request).settings
    if not settings.admin_token:
        raise ApiError(
            503,
            "dashboard_disabled",
            "未配置 RELAY_ADMIN_TOKEN，设备网页仪表盘未启用",
        )
    token = _bearer_token(request, label="管理员令牌")
    if not hmac.compare_digest(
        token.encode("utf-8"), settings.admin_token.encode("utf-8")
    ):
        raise ApiError(
            401,
            "invalid_admin_token",
            "管理员令牌无效",
            headers={"WWW-Authenticate": "Bearer"},
        )


async def _read_json(request: web.Request) -> Any:
    try:
        return await request.json()
    except (ValueError, UnicodeDecodeError) as exc:
        raise ApiError(400, "invalid_json", "请求体不是合法的 JSON") from exc


# ------------------------------------------------------------------ REST API
async def health(_: web.Request) -> web.Response:
    return web.json_response(
        {
            "ok": True,
            "service": "ha-relay-demo",
            "version": __version__,
            "protocol": PROTOCOL_VERSION,
        }
    )


def _device_status(
    device: Device, session: DeviceSession | None
) -> dict[str, Any]:
    """Build the public device view shared by the app API and dashboard."""

    connected = session is not None
    return {
        "device_id": device.device_id,
        "name": device.name,
        "online": connected,
        "connected_at": session.connected_at if session is not None else None,
        "last_seen_at": (
            session.last_seen_at if session is not None else device.last_seen_at
        ),
        "allowed_entities": (
            sorted(session.allowed_entities)
            if session is not None
            else sorted(device.allowed_entities)
        ),
    }


async def list_devices(request: web.Request) -> web.Response:
    state = _state(request)
    user = _authenticated_user(request)
    items = [
        _device_status(device, state.hub.get(device.device_id))
        for device in state.store.list_devices_for_user(user.user_id)
    ]
    return web.json_response(
        {"user": {"user_id": user.user_id, "display_name": user.display_name}, "devices": items}
    )


async def admin_overview(request: web.Request) -> web.Response:
    state = _state(request)
    _authenticated_admin(request)
    devices = [
        _device_status(device, state.hub.get(device.device_id))
        for device in state.store.list_all_devices()
    ]
    online = sum(1 for device in devices if device["online"])
    return web.json_response(
        {
            "ok": True,
            "server_time": utc_now_iso(),
            "summary": {
                "total_devices": len(devices),
                "online_devices": online,
                "offline_devices": len(devices) - online,
            },
            "devices": devices,
        }
    )


_DASHBOARD_PAGE = Path(__file__).with_name("dashboard.html")
_DASHBOARD_HEADERS = {
    "Cache-Control": "no-store",
    "Content-Security-Policy": (
        "default-src 'none'; "
        "style-src 'unsafe-inline'; "
        "script-src 'unsafe-inline'; "
        "connect-src 'self'; "
        "img-src 'self' data:; "
        "base-uri 'none'; "
        "form-action 'none'; "
        "frame-ancestors 'none'"
    ),
    "Referrer-Policy": "no-referrer",
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY",
}


async def dashboard_page(_: web.Request) -> web.Response:
    try:
        html = _DASHBOARD_PAGE.read_text(encoding="utf-8")
    except OSError as exc:
        logger.exception("unable to read dashboard page")
        raise ApiError(500, "dashboard_unavailable", "网页仪表盘文件缺失") from exc
    return web.Response(text=html, content_type="text/html", headers=_DASHBOARD_HEADERS)


async def create_command(request: web.Request) -> web.Response:
    state = _state(request)
    user = _authenticated_user(request)
    body = await _read_json(request)
    result = await state.gateway.execute(
        user=user, device_id=request.match_info["device_id"], body=body
    )
    return web.json_response(result)


async def _receive_dict(ws: web.WebSocketResponse, timeout_s: float) -> dict[str, Any] | None:
    """Read one JSON-object text frame, or return None on any other event."""

    try:
        msg = await asyncio.wait_for(ws.receive(), timeout=timeout_s)
    except asyncio.TimeoutError:
        return None
    if msg.type != WSMsgType.TEXT:
        return None
    try:
        value = json.loads(msg.data)
    except (ValueError, TypeError):
        return None
    return value if isinstance(value, dict) else None


async def _reject_bridge(
    ws: web.WebSocketResponse, code: str, message: str, close_code: int
) -> None:
    try:
        await ws.send_json({"type": "hello_error", "error": {"code": code, "message": message}})
        await ws.close(code=close_code, message=b"bridge rejected")
    except (ConnectionError, RuntimeError):
        pass


async def bridge_ws(request: web.Request) -> web.StreamResponse:
    state = _state(request)
    settings = state.settings
    # Application-level JSON ping/pong is handled below; disable aiohttp's
    # transport-level heartbeat so only our explicit protocol keeps it alive.
    ws = web.WebSocketResponse(heartbeat=None, compress=False)
    await ws.prepare(request)

    hello = await _receive_dict(ws, settings.hello_timeout_s)
    if hello is None or hello.get("type") != "hello":
        await _reject_bridge(ws, "invalid_hello", "首条消息必须是 hello 对象", 4400)
        return ws
    if hello.get("protocol") != PROTOCOL_VERSION:
        await _reject_bridge(ws, "unsupported_protocol", "仅支持协议版本 1", 4400)
        return ws

    device_id = hello.get("device_id")
    device_token = hello.get("device_token")
    if not isinstance(device_id, str) or not isinstance(device_token, str) or not device_id:
        await _reject_bridge(ws, "invalid_hello", "hello 缺少 device_id 或 device_token", 4400)
        return ws

    device = state.store.authenticate_device(device_id, device_token)
    if device is None:
        logger.warning("bridge authentication failed device_id=%r", device_id[:80])
        await _reject_bridge(ws, "unauthorized", "设备身份验证失败", 4401)
        return ws

    try:
        allowed = validate_allowed_entities(
            hello.get("allowed_entities"), max_count=settings.max_entities_per_device
        )
    except ValueError as exc:
        await _reject_bridge(ws, "invalid_entities", str(exc), 4400)
        return ws

    now = utc_now_iso()
    session = DeviceSession(
        device_id=device.device_id,
        ws=ws,
        allowed_entities=frozenset(allowed),
        connected_at=now,
        last_seen_at=now,
    )
    # Send hello_ok before registering the session.  That guarantees the
    # bridge always sees hello_ok before any command request on this socket.
    try:
        await ws.send_json(
            {
                "type": "hello_ok",
                "protocol": PROTOCOL_VERSION,
                "device_id": device.device_id,
                "heartbeat_interval_s": settings.heartbeat_interval_s,
                "request_timeout_s": settings.request_timeout_s,
            }
        )
    except (ConnectionError, RuntimeError):
        return ws

    old = await state.hub.register(session)
    state.store.mark_device_connected(device.device_id, allowed, now)
    logger.info(
        "bridge connected device_id=%s entities=%d replaced_old=%s",
        device.device_id,
        len(allowed),
        old is not None,
    )

    try:
        await _bridge_read_loop(state, session)
    except asyncio.CancelledError:
        raise
    except Exception:
        logger.exception("bridge loop failed device_id=%s", device.device_id)
    finally:
        was_current = await state.hub.unregister(session)
        if was_current:
            state.store.mark_device_seen(device.device_id, utc_now_iso())
        if not ws.closed:
            try:
                await ws.close()
            except (ConnectionError, RuntimeError):
                pass
        logger.info(
            "bridge disconnected device_id=%s current=%s", device.device_id, was_current
        )
    return ws


async def _bridge_read_loop(state: RelayState, session: DeviceSession) -> None:
    ws = session.ws
    settings = state.settings
    while True:
        try:
            msg = await asyncio.wait_for(ws.receive(), timeout=settings.heartbeat_timeout_s)
        except asyncio.TimeoutError:
            logger.warning("bridge heartbeat timeout device_id=%s", session.device_id)
            if not ws.closed:
                await ws.close(code=4008, message=b"heartbeat timeout")
            return

        if msg.type == WSMsgType.TEXT:
            session.last_seen_at = utc_now_iso()
            try:
                data = json.loads(msg.data)
            except (ValueError, TypeError):
                logger.debug("ignoring non-JSON frame device_id=%s", session.device_id)
                continue
            if not isinstance(data, dict):
                continue
            message_type = data.get("type")
            if message_type == "ping":
                async with session.send_lock:
                    if ws.closed:
                        return
                    await ws.send_json({"type": "pong"})
            elif message_type == "response":
                request_id = data.get("request_id")
                future = session.pending.get(request_id) if isinstance(request_id, str) else None
                if future is not None and not future.done():
                    future.set_result(data)
                else:
                    logger.debug(
                        "ignoring unknown or late response device_id=%s", session.device_id
                    )
            # "pong" and unknown message types are ignored for forwards
            # compatibility.  Unknown responses never create new work.
        elif msg.type in (WSMsgType.CLOSE, WSMsgType.CLOSING, WSMsgType.CLOSED):
            return
        elif msg.type == WSMsgType.ERROR:
            logger.warning(
                "bridge transport error device_id=%s error=%r",
                session.device_id,
                ws.exception(),
            )
            return
        # WSMsgType.PING/PONG are handled by aiohttp; ignore them here.


# ------------------------------------------------------------- app lifecycle
async def _on_shutdown(app: web.Application) -> None:
    await app[STATE_KEY].hub.close_all()


async def _on_cleanup(app: web.Application) -> None:
    app[STATE_KEY].store.close()


def create_app(settings: Settings) -> web.Application:
    store = Store(settings.database_path)
    try:
        if settings.bootstrap_file:
            path = Path(settings.bootstrap_file)
            try:
                payload = json.loads(path.read_text(encoding="utf-8"))
            except (OSError, ValueError) as exc:
                raise ValueError(f"无法读取 bootstrap 文件 {path}: {exc}") from exc
            seeded = store.seed_if_empty(payload)
            if seeded:
                logger.info(
                    "demo database seeded from bootstrap file (%d devices)",
                    len(payload.get("devices", [])) if isinstance(payload, dict) else 0,
                )
            else:
                logger.info("bootstrap skipped: database already contains users or devices")
    except Exception:
        store.close()
        raise

    hub = Hub()
    gateway = CommandGateway(hub, store, settings)
    app = web.Application(client_max_size=16 * 1024, middlewares=[_error_middleware])
    app[STATE_KEY] = RelayState(settings=settings, store=store, hub=hub, gateway=gateway)
    app.router.add_get("/healthz", health)
    app.router.add_get("/", dashboard_page)
    app.router.add_get("/dashboard", dashboard_page)
    app.router.add_get("/api/v1/admin/overview", admin_overview)
    app.router.add_get("/api/v1/devices", list_devices)
    app.router.add_post("/api/v1/devices/{device_id}/commands", create_command)
    app.router.add_get("/ws/bridge", bridge_ws)
    app.on_shutdown.append(_on_shutdown)
    app.on_cleanup.append(_on_cleanup)
    return app
