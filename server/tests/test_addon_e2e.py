from __future__ import annotations

import asyncio
import sys
import unittest
from pathlib import Path
from typing import Any

from aiohttp import web
from aiohttp.test_utils import TestServer

from support import (
    DEFAULT_ENTITIES,
    DEMO_USER_TOKEN,
    DEVICE_1,
    DEVICE_TOKENS,
    RelayTestCase,
)

ADDON_ROOT = Path(__file__).resolve().parents[2]
if str(ADDON_ROOT) not in sys.path:
    sys.path.insert(0, str(ADDON_ROOT))

from ha_relay_bridge.bridge import RelayBridge  # noqa: E402
from ha_relay_bridge.config import BridgeSettings  # noqa: E402
from ha_relay_bridge.ha_client import HAClient  # noqa: E402

FAKE_SUPERVISOR_TOKEN = "fake-supervisor-token-for-e2e"


def _state_record(entity_id: str, state: str, attributes: dict[str, Any]) -> dict[str, Any]:
    return {
        "entity_id": entity_id,
        "state": state,
        "attributes": dict(attributes),
        "last_changed": "2026-01-01T00:00:00Z",
        "last_updated": "2026-01-01T00:00:00Z",
    }


class FakeHomeAssistant:
    """Just enough of the Home Assistant Core API to test the real add-on."""

    def __init__(self) -> None:
        self.states: dict[str, dict[str, Any]] = {
            "light.demo_kitchen": _state_record(
                "light.demo_kitchen", "off", {"friendly_name": "厨房灯"}
            ),
            "switch.demo_plug": _state_record(
                "switch.demo_plug", "off", {"friendly_name": "插座"}
            ),
        }
        self.service_calls: list[dict[str, str]] = []
        self.auth_ok_count = 0
        self.auth_failures = 0
        app = web.Application(middlewares=[self._auth_middleware])
        app.router.add_get("/api/states/{entity_id}", self.get_state)
        app.router.add_post("/api/services/{domain}/{service}", self.call_service)
        self.server = TestServer(app)

    @web.middleware
    async def _auth_middleware(self, request: web.Request, handler: Any) -> web.StreamResponse:
        if request.headers.get("Authorization") != f"Bearer {FAKE_SUPERVISOR_TOKEN}":
            self.auth_failures += 1
            return web.json_response({"message": "Unauthorized"}, status=401)
        self.auth_ok_count += 1
        return await handler(request)

    async def get_state(self, request: web.Request) -> web.Response:
        entity_id = request.match_info["entity_id"]
        if entity_id not in self.states:
            return web.json_response({"message": "Entity not found"}, status=404)
        return web.json_response(self.states[entity_id])

    async def call_service(self, request: web.Request) -> web.Response:
        domain = request.match_info["domain"]
        service = request.match_info["service"]
        try:
            body = await request.json()
        except ValueError:
            return web.json_response({"message": "Invalid JSON"}, status=400)
        entity_id = body.get("entity_id") if isinstance(body, dict) else None
        if (
            domain not in ("light", "switch")
            or service not in ("turn_on", "turn_off")
            or not isinstance(entity_id, str)
            or not entity_id.startswith(domain + ".")
            or entity_id not in self.states
        ):
            return web.json_response({"message": "Not found"}, status=404)
        self.states[entity_id]["state"] = "on" if service == "turn_on" else "off"
        self.service_calls.append(
            {"domain": domain, "service": service, "entity_id": entity_id}
        )
        return web.json_response([self.states[entity_id]])


class AddonEndToEndTests(RelayTestCase, unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self) -> None:
        await self.start_relay()
        self.fake_ha = FakeHomeAssistant()
        await self.fake_ha.server.start_server()
        self.ha_base_url = str(self.fake_ha.server.make_url("")).rstrip("/")

    async def asyncTearDown(self) -> None:
        await self.fake_ha.server.close()
        await self.stop_relay()

    async def test_real_addon_bridge_controls_fake_home_assistant(self) -> None:
        allowed = ["light.demo_kitchen", "switch.demo_plug"]
        bridge_settings = BridgeSettings(
            relay_url=self.ws_url + "/ws/bridge",
            device_id=DEVICE_1,
            device_token=DEVICE_TOKENS[DEVICE_1],
            allowed_entities=tuple(allowed),
            ha_url=self.ha_base_url + "/api",
            supervisor_token=FAKE_SUPERVISOR_TOKEN,
            ha_timeout_s=2.0,
            reconnect_min_s=0.05,
            reconnect_max_s=0.2,
            default_ping_interval_s=0.1,
        )
        ha_client = HAClient(
            bridge_settings.ha_url,
            bridge_settings.supervisor_token,
            timeout_s=bridge_settings.ha_timeout_s,
        )
        bridge = RelayBridge(bridge_settings, ha_client)
        bridge_task = asyncio.create_task(bridge.run_forever())
        try:
            await self.wait_online(DEVICE_1, True)
            info = await self.device_info(DEVICE_1)
            self.assertEqual(info["allowed_entities"], sorted(allowed))
            self.assertNotIn("sensor.demo_temperature", info["allowed_entities"])

            async def post(body: dict[str, Any]) -> tuple[int, dict[str, Any]]:
                status, data, _ = await self.http(
                    "POST",
                    f"/api/v1/devices/{DEVICE_1}/commands",
                    token=DEMO_USER_TOKEN,
                    json_body=body,
                )
                return status, data

            status, data = await post(
                {
                    "request_id": "req-e2e-state-0001",
                    "action": "state.get",
                    "entity_id": "light.demo_kitchen",
                }
            )
            self.assertEqual(status, 200, data)
            self.assertEqual(data["data"]["state"], "off")
            self.assertEqual(data["data"]["attributes"]["friendly_name"], "厨房灯")

            for request_id, action, entity_id, expected_state in [
                ("req-e2e-light-on-0001", "light.turn_on", "light.demo_kitchen", "on"),
                ("req-e2e-light-off-0001", "light.turn_off", "light.demo_kitchen", "off"),
                ("req-e2e-switch-on-0001", "switch.turn_on", "switch.demo_plug", "on"),
                ("req-e2e-switch-off-0001", "switch.turn_off", "switch.demo_plug", "off"),
            ]:
                with self.subTest(action=action):
                    status, data = await post(
                        {
                            "request_id": request_id,
                            "action": action,
                            "entity_id": entity_id,
                        }
                    )
                    self.assertEqual(status, 200, data)
                    self.assertEqual(data["data"]["state"], expected_state)
                    self.assertEqual(data["data"]["entity_id"], entity_id)
                    self.assertEqual(self.fake_ha.states[entity_id]["state"], expected_state)
                    self.assertEqual(
                        self.fake_ha.service_calls[-1],
                        {
                            "domain": action.split(".")[0],
                            "service": action.split(".")[1],
                            "entity_id": entity_id,
                        },
                    )

            self.assertEqual(len(self.fake_ha.service_calls), 4)
            # The real bridge's allowlist blocks an entity that the demo
            # account's device row knows about but the add-on did not allow.
            status, data = await post(
                {
                    "request_id": "req-e2e-not-allowed-0001",
                    "action": "state.get",
                    "entity_id": "sensor.demo_temperature",
                }
            )
            self.assertEqual(status, 422, data)
            self.assertEqual(data["error"]["code"], "entity_not_allowed")
            self.assertEqual(len(self.fake_ha.service_calls), 4)

            # Several concurrent REST calls share one WebSocket and each gets
            # back its own request_id/result.
            results = await asyncio.gather(
                *[
                    post(
                        {
                            "request_id": f"req-e2e-concurrent-{index:04d}",
                            "action": "state.get",
                            "entity_id": "switch.demo_plug",
                        }
                    )
                    for index in range(4)
                ]
            )
            for index, (status, data) in enumerate(results):
                self.assertEqual(status, 200, data)
                self.assertEqual(data["request_id"], f"req-e2e-concurrent-{index:04d}")
                self.assertEqual(data["data"]["entity_id"], "switch.demo_plug")
                self.assertEqual(data["data"]["state"], "off")

            # Inside HAOS the Supervisor injects this token; the fake HA above
            # verifies the real bridge always sent it as a Bearer token.
            self.assertGreater(self.fake_ha.auth_ok_count, 0)
            self.assertEqual(self.fake_ha.auth_failures, 0)
        finally:
            bridge_task.cancel()
            await asyncio.gather(bridge_task, return_exceptions=True)

    async def test_real_addon_bridge_is_offline_when_socket_is_down(self) -> None:
        # A valid device row exists, but no bridge is connected yet.
        status, data, _ = await self.http(
            "POST",
            f"/api/v1/devices/{DEVICE_1}/commands",
            token=DEMO_USER_TOKEN,
            json_body={
                "request_id": "req-e2e-offline-0001",
                "action": "state.get",
                "entity_id": DEFAULT_ENTITIES[DEVICE_1][0],
            },
        )
        self.assertEqual(status, 503, data)
        self.assertEqual(data["error"]["code"], "device_offline")


if __name__ == "__main__":
    unittest.main()
