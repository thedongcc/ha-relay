from __future__ import annotations

import asyncio
import sys
import unittest
from pathlib import Path
from typing import Any

from aiohttp import web
from aiohttp.test_utils import TestServer

from support import (
    DEVICE_1,
    RelayTestCase,
)

ADDON_ROOT = Path(__file__).resolve().parents[2]
if str(ADDON_ROOT) not in sys.path:
    sys.path.insert(0, str(ADDON_ROOT))

from ha_relay_bridge.bridge import RelayBridge  # noqa: E402
from ha_relay_bridge.config import BridgeSettings, normalize_relay_url  # noqa: E402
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
            "fan.demo_fan": _state_record("fan.demo_fan", "off", {"friendly_name": "风扇"}),
            "sensor.demo_temperature": _state_record(
                "sensor.demo_temperature",
                "23.5",
                {"friendly_name": "室内温度", "unit_of_measurement": "°C", "unused_blob": "x" * 50},
            ),
            "number.demo_level": _state_record(
                "number.demo_level",
                "50",
                {"friendly_name": "亮度步进", "min": 0, "max": 100, "step": 1},
            ),
            "select.demo_mode": _state_record(
                "select.demo_mode",
                "normal",
                {"friendly_name": "场景模式", "options": ["normal", "sleep"]},
            ),
        }
        self.service_calls: list[dict[str, Any]] = []
        self.auth_ok_count = 0
        self.auth_failures = 0
        app = web.Application(middlewares=[self._auth_middleware])
        app.router.add_get("/api/states", self.list_states)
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

    async def list_states(self, _: web.Request) -> web.Response:
        return web.json_response(list(self.states.values()))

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
        if not isinstance(entity_id, str) or entity_id not in self.states:
            return web.json_response({"message": "Not found"}, status=404)
        state = self.states[entity_id]["state"]
        if service == "turn_on":
            state = "on"
        elif service == "turn_off":
            state = "off"
        elif service == "toggle":
            state = "off" if state == "on" else "on"
        elif service == "set_value" and domain in ("number", "input_number"):
            state = str(body["value"])
            self.states[entity_id]["attributes"]["value"] = body["value"]
        elif service == "select_option" and domain in ("select", "input_select"):
            state = str(body["option"])
            self.states[entity_id]["attributes"]["current_option"] = body["option"]
        if domain == "light" and isinstance(body.get("brightness"), int):
            self.states[entity_id]["attributes"]["brightness"] = body["brightness"]
        self.states[entity_id]["state"] = state
        call = {"domain": domain, "service": service, "entity_id": entity_id}
        for key in ("brightness", "value", "option"):
            if key in body:
                call[key] = body[key]
        self.service_calls.append(call)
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

    def make_bridge(self, *, device_name: str = "我的家") -> tuple[RelayBridge, asyncio.Task[None]]:
        bridge_settings = BridgeSettings(
            relay_url=normalize_relay_url(self.base_url),
            device_id=DEVICE_1,
            device_name=device_name,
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
        return bridge, asyncio.create_task(bridge.run_forever())

    async def post(self, body: dict[str, Any]) -> tuple[int, dict[str, Any]]:
        status, data, _ = await self.http(
            "POST", f"/api/v1/devices/{DEVICE_1}/commands", json_body=body
        )
        return status, data

    async def test_real_addon_bridge_controls_fake_home_assistant(self) -> None:
        _, bridge_task = self.make_bridge()
        try:
            await self.wait_online(DEVICE_1, True)
            info = await self.device_info(DEVICE_1)
            self.assertEqual(info["name"], "我的家")
            self.assertNotIn("allowed_entities", info)

            # No allowlist: states.list returns every entity from Home Assistant.
            status, data = await self.post(
                {"request_id": "req-e2e-list-0001", "action": "states.list"}
            )
            self.assertEqual(status, 200, data)
            self.assertEqual(data["data"]["count"], 6)
            by_id = {item["entity_id"]: item for item in data["data"]["entities"]}
            self.assertEqual(set(by_id), set(self.fake_ha.states))
            self.assertEqual(by_id["sensor.demo_temperature"]["state"], "23.5")
            self.assertEqual(
                by_id["sensor.demo_temperature"]["attributes"]["unit_of_measurement"], "°C"
            )
            self.assertNotIn(
                "unused_blob", by_id["sensor.demo_temperature"]["attributes"]
            )

            status, data = await self.post(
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
                ("req-e2e-fan-on-0001", "fan.turn_on", "fan.demo_fan", "on"),
                ("req-e2e-cross-on-0001", "homeassistant.turn_on", "switch.demo_plug", "on"),
            ]:
                with self.subTest(action=action):
                    status, data = await self.post(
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

            self.assertEqual(len(self.fake_ha.service_calls), 6)

            # Light brightness, number values and select options travel through
            # the same relay/add-on path as plain on/off service calls.
            extended_cases = [
                (
                    "req-e2e-brightness-0001",
                    "light.turn_on",
                    "light.demo_kitchen",
                    {"brightness": 96},
                ),
                (
                    "req-e2e-number-0001",
                    "number.set_value",
                    "number.demo_level",
                    {"value": 75},
                ),
                (
                    "req-e2e-select-0001",
                    "select.select_option",
                    "select.demo_mode",
                    {"option": "sleep"},
                ),
            ]
            for request_id, action, entity_id, extra in extended_cases:
                with self.subTest(action=action):
                    status, data = await self.post(
                        {
                            "request_id": request_id,
                            "action": action,
                            "entity_id": entity_id,
                            **extra,
                        }
                    )
                    self.assertEqual(status, 200, data)
                    self.assertEqual(data["data"]["entity_id"], entity_id)
                    self.assertEqual(self.fake_ha.service_calls[-1]["entity_id"], entity_id)
                    for key, value in extra.items():
                        self.assertEqual(self.fake_ha.service_calls[-1][key], value)
            self.assertEqual(self.fake_ha.states["light.demo_kitchen"]["attributes"]["brightness"], 96)
            self.assertEqual(self.fake_ha.states["number.demo_level"]["state"], "75")
            self.assertEqual(self.fake_ha.states["select.demo_mode"]["state"], "sleep")
            self.assertEqual(len(self.fake_ha.service_calls), 9)

            # Several concurrent REST calls share one WebSocket and each gets
            # back its own request_id/result.
            results = await asyncio.gather(
                *[
                    self.post(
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
                self.assertEqual(data["data"]["state"], "on")

            # Inside HAOS the Supervisor injects this token; the fake HA above
            # verifies the real bridge always sent it as a Bearer token.
            self.assertGreater(self.fake_ha.auth_ok_count, 0)
            self.assertEqual(self.fake_ha.auth_failures, 0)
        finally:
            bridge_task.cancel()
            await asyncio.gather(bridge_task, return_exceptions=True)

    async def test_real_addon_bridge_is_offline_when_socket_is_down(self) -> None:
        _, bridge_task = self.make_bridge()
        await self.wait_online(DEVICE_1, True)
        bridge_task.cancel()
        await asyncio.gather(bridge_task, return_exceptions=True)
        await self.wait_online(DEVICE_1, False)

        status, data = await self.post(
            {
                "request_id": "req-e2e-offline-0001",
                "action": "state.get",
                "entity_id": "light.demo_kitchen",
            }
        )
        self.assertEqual(status, 503, data)
        self.assertEqual(data["error"]["code"], "device_offline")


if __name__ == "__main__":
    unittest.main()
