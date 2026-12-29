"""Shared test fixtures: a controllable fake bridge and an in-process relay."""

from __future__ import annotations

import asyncio
import inspect
import json
from typing import Any

from aiohttp import ClientSession, WSMsgType
from aiohttp.test_utils import TestServer

from relay.app import create_app
from relay.config import Settings

DEFAULT_USERNAME = "admin"
DEFAULT_PASSWORD = "admin123"
DEVICE_1 = "ha_demo_001"
DEVICE_2 = "ha_demo_002"
DEFAULT_LIST_ENTITIES = [
    {
        "entity_id": "light.demo_kitchen",
        "state": "off",
        "attributes": {"friendly_name": "厨房灯"},
        "last_changed": "2026-01-01T00:00:00Z",
        "last_updated": "2026-01-01T00:00:00Z",
    },
    {
        "entity_id": "switch.demo_plug",
        "state": "off",
        "attributes": {"friendly_name": "插座"},
        "last_changed": "2026-01-01T00:00:00Z",
        "last_updated": "2026-01-01T00:00:00Z",
    },
    {
        "entity_id": "sensor.demo_temperature",
        "state": "23.5",
        "attributes": {"unit_of_measurement": "°C", "friendly_name": "演示温度"},
        "last_changed": "2026-01-01T00:00:00Z",
        "last_updated": "2026-01-01T00:00:00Z",
    },
]

_DEFAULT_TOKEN = object()


def state_data(
    entity_id: str, state: str = "on", attributes: dict[str, Any] | None = None
) -> dict[str, Any]:
    return {
        "entity_id": entity_id,
        "state": state,
        "attributes": dict(attributes or {}),
        "last_changed": "2026-01-01T00:00:00Z",
        "last_updated": "2026-01-01T00:00:00Z",
    }


def default_response_data(request: dict[str, Any]) -> dict[str, Any]:
    action = request.get("action")
    entity_id = request.get("entity_id", "")
    if action == "states.list":
        return {"entities": [dict(item) for item in DEFAULT_LIST_ENTITIES], "count": 3}
    if action in ("light.turn_on", "switch.turn_on", "fan.turn_on", "homeassistant.turn_on"):
        attributes = {"friendly_name": "演示设备"}
        if action == "light.turn_on" and isinstance(request.get("brightness"), int):
            attributes["brightness"] = request["brightness"]
        return state_data(entity_id, "on", attributes)
    if action in ("light.turn_off", "switch.turn_off", "fan.turn_off", "homeassistant.turn_off"):
        return state_data(entity_id, "off", {"friendly_name": "演示设备"})
    if entity_id.startswith("sensor."):
        return state_data(
            entity_id, "23.5", {"unit_of_measurement": "°C", "friendly_name": "演示温度"}
        )
    if action in ("number.set_value", "input_number.set_value") and "value" in request:
        return state_data(entity_id, str(request["value"]), {"friendly_name": "演示设备"})
    if action in ("select.select_option", "input_select.select_option") and "option" in request:
        return state_data(entity_id, str(request["option"]), {"friendly_name": "演示设备"})
    return state_data(entity_id, "on", {"friendly_name": "演示设备"})


class FakeBridge:
    """A minimal protocol-speaking bridge used to drive the real relay server.

    Set `responder` to None to leave requests unanswered, or to a sync/async
    function returning {"ok": True, "data": ...} or {"ok": False, "error": ...}.
    """

    def __init__(self, ws: Any) -> None:
        self.ws = ws
        self.requests: list[dict[str, Any]] = []
        self.request_queue: asyncio.Queue[dict[str, Any]] = asyncio.Queue()
        self.messages: list[dict[str, Any]] = []
        self.responder: Any = lambda request: {
            "ok": True,
            "data": default_response_data(request),
        }
        self._tasks: set[asyncio.Task[None]] = set()
        self._reader = asyncio.create_task(self._read_loop())

    async def _read_loop(self) -> None:
        try:
            async for message in self.ws:
                if message.type != WSMsgType.TEXT:
                    continue
                try:
                    data = json.loads(message.data)
                except (ValueError, TypeError):
                    continue
                if not isinstance(data, dict):
                    continue
                self.messages.append(data)
                if data.get("type") != "request":
                    continue
                self.requests.append(data)
                self.request_queue.put_nowait(data)
                task = asyncio.create_task(self._respond(data))
                self._tasks.add(task)
                task.add_done_callback(self._tasks.discard)
        except (asyncio.CancelledError, ConnectionError, RuntimeError):
            pass

    async def _respond(self, request: dict[str, Any]) -> None:
        responder = self.responder
        if responder is None:
            return
        try:
            result = responder(request)
            if inspect.isawaitable(result):
                result = await result
        except asyncio.CancelledError:
            raise
        except Exception:
            return
        if result is None:
            return

        message: dict[str, Any] = {
            "type": "response",
            "request_id": request["request_id"],
            "ok": bool(result.get("ok", True)),
        }
        if message["ok"]:
            message["data"] = result.get("data", default_response_data(request))
        else:
            message["error"] = result.get(
                "error", {"code": "device_error", "message": "fake device failed"}
            )
        try:
            if not self.ws.closed:
                await self.ws.send_json(message)
        except (ConnectionError, RuntimeError):
            pass

    async def close(self) -> None:
        self._reader.cancel()
        for task in list(self._tasks):
            task.cancel()
        await asyncio.gather(self._reader, *self._tasks, return_exceptions=True)
        if not self.ws.closed:
            try:
                await self.ws.close()
            except (ConnectionError, RuntimeError):
                pass


class RelayTestCase:
    """Mixin for IsolatedAsyncioTestCase subclasses."""

    settings: Settings
    server: TestServer
    session: ClientSession
    base_url: str
    ws_url: str
    app: Any
    _bridges: list[FakeBridge]
    token: str

    async def start_relay(self, **overrides: Any) -> None:
        import os
        import tempfile

        self._tmp = tempfile.TemporaryDirectory(prefix="relay-test-")
        options: dict[str, Any] = dict(
            database_path=os.path.join(self._tmp.name, "relay.db"),
            username=DEFAULT_USERNAME,
            password=DEFAULT_PASSWORD,
            host="127.0.0.1",
            port=8080,
            request_timeout_s=0.45,
            heartbeat_interval_s=0.15,
            heartbeat_timeout_s=1.5,
            hello_timeout_s=0.4,
            idempotency_ttl_s=0.5,
            idempotency_cache_size=100,
        )
        options.update(overrides)
        self.settings = Settings(**options)
        self.app = create_app(self.settings)
        self.server = TestServer(self.app)
        await self.server.start_server()
        self.base_url = str(self.server.make_url("")).rstrip("/")
        self.ws_url = self.base_url.replace("http://", "ws://")
        self.session = ClientSession()
        self._bridges = []
        self.token = await self.login()

    async def stop_relay(self) -> None:
        for bridge in getattr(self, "_bridges", []):
            await bridge.close()
        if getattr(self, "session", None) is not None:
            await self.session.close()
        if getattr(self, "server", None) is not None:
            await self.server.close()
        if getattr(self, "_tmp", None) is not None:
            self._tmp.cleanup()

    async def login(
        self,
        *,
        username: str = DEFAULT_USERNAME,
        password: str = DEFAULT_PASSWORD,
    ) -> str:
        async with self.session.post(
            self.base_url + "/api/v1/login",
            json={"username": username, "password": password},
        ) as response:
            data = await response.json()
            assert response.status == 200, (response.status, data)
            return data["token"]

    async def http(
        self,
        method: str,
        path: str,
        *,
        token: Any = _DEFAULT_TOKEN,
        json_body: Any = None,
    ) -> tuple[int, Any, Any]:
        headers = {}
        if token is _DEFAULT_TOKEN:
            headers["Authorization"] = f"Bearer {self.token}"
        elif token is not None:
            headers["Authorization"] = f"Bearer {token}"
        async with self.session.request(
            method, self.base_url + path, headers=headers, json=json_body
        ) as response:
            data = await response.json()
            return response.status, data, response

    async def raw_http(
        self,
        method: str,
        path: str,
        *,
        token: Any = _DEFAULT_TOKEN,
        data: Any = None,
        headers: dict[str, str] | None = None,
    ) -> tuple[int, Any]:
        request_headers = dict(headers or {})
        if token is _DEFAULT_TOKEN:
            request_headers.setdefault("Authorization", f"Bearer {self.token}")
        elif token is not None:
            request_headers.setdefault("Authorization", f"Bearer {token}")
        async with self.session.request(
            method, self.base_url + path, headers=request_headers, data=data
        ) as response:
            return response.status, await response.json()

    async def list_devices(self) -> dict[str, Any]:
        status, data, _ = await self.http("GET", "/api/v1/devices")
        assert status == 200, (status, data)
        return data

    async def wait_until(self, predicate: Any, *, timeout: float = 2.0) -> None:
        loop = asyncio.get_running_loop()
        deadline = loop.time() + timeout
        while not await self._maybe_await(predicate()):
            if loop.time() > deadline:
                raise AssertionError("condition was not met before timeout")
            await asyncio.sleep(0.02)

    @staticmethod
    async def _maybe_await(value: Any) -> Any:
        return await value if inspect.isawaitable(value) else value

    async def device_info(self, device_id: str) -> dict[str, Any]:
        data = await self.list_devices()
        return next(item for item in data["devices"] if item["device_id"] == device_id)

    async def wait_online(self, device_id: str, online: bool = True) -> dict[str, Any]:
        result: dict[str, Any] = {}

        async def check() -> bool:
            nonlocal result
            data = await self.list_devices()
            item = next(
                (entry for entry in data["devices"] if entry["device_id"] == device_id),
                None,
            )
            if item is None:
                return False
            result = item
            return result["online"] is online

        await self.wait_until(check)
        return result

    async def hello_raw(
        self,
        *,
        device_id: Any = DEVICE_1,
        name: Any = "测试 Home Assistant",
        protocol: Any = 2,
        extra: dict[str, Any] | None = None,
    ) -> Any:
        ws = await self.session.ws_connect(self.ws_url + "/ws/bridge")
        hello: dict[str, Any] = {
            "type": "hello",
            "protocol": protocol,
            "device_id": device_id,
            "name": name,
        }
        if extra:
            hello.update(extra)
        await ws.send_json(hello)
        return ws

    async def connect_bridge(
        self,
        *,
        device_id: str = DEVICE_1,
        name: str = "测试 Home Assistant",
    ) -> FakeBridge:
        ws = await self.hello_raw(device_id=device_id, name=name)
        message = await ws.receive(timeout=1.5)
        assert message.type == WSMsgType.TEXT, message
        ack = json.loads(message.data)
        assert ack.get("type") == "hello_ok", ack
        assert ack.get("protocol") == 2, ack
        assert ack.get("device_id") == device_id, ack
        bridge = FakeBridge(ws)
        self._bridges.append(bridge)
        await self.wait_online(device_id, True)
        return bridge
