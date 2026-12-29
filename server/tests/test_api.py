from __future__ import annotations

import asyncio
import json
import os
import sqlite3
import tempfile
import time
import unittest

from aiohttp import WSMsgType

from relay import __version__
from support import (
    DEFAULT_PASSWORD,
    DEFAULT_USERNAME,
    DEVICE_1,
    DEVICE_2,
    RelayTestCase,
    default_response_data,
    state_data,
)


def command_path(device_id: str = DEVICE_1) -> str:
    return f"/api/v1/devices/{device_id}/commands"


class RelayApiTests(RelayTestCase, unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self) -> None:
        await self.start_relay()

    async def asyncTearDown(self) -> None:
        await self.stop_relay()

    async def post_command(
        self,
        body: object,
        *,
        device_id: str = DEVICE_1,
        token: object = ...,
    ) -> tuple[int, dict, object]:
        if token is ...:
            return await self.http(
                "POST", command_path(device_id), json_body=body
            )
        return await self.http(
            "POST", command_path(device_id), token=token, json_body=body
        )

    async def test_health_login_and_auth_required(self) -> None:
        status, data, _ = await self.http("GET", "/healthz", token=None)
        self.assertEqual(status, 200)
        self.assertTrue(data["ok"])
        self.assertEqual(data["version"], __version__)
        self.assertEqual(data["protocol"], 2)

        status, data, response = await self.http(
            "GET", "/api/v1/devices", token=None
        )
        self.assertEqual(status, 401)
        self.assertEqual(data["error"]["code"], "missing_token")
        self.assertEqual(response.headers["WWW-Authenticate"], "Bearer")

        status, data = await self.raw_http(
            "GET",
            "/api/v1/devices",
            token=None,
            headers={"Authorization": "Basic not-a-bearer-token"},
        )
        self.assertEqual(status, 401)
        self.assertEqual(data["error"]["code"], "missing_token")

        status, data = await self.raw_http(
            "GET", "/api/v1/devices", token=None
        )
        self.assertEqual(status, 401)
        self.assertEqual(data["error"]["code"], "missing_token")

        status, data, _ = await self.http(
            "GET", "/api/v1/devices", token=self.token + "tampered"
        )
        self.assertEqual(status, 401)
        self.assertEqual(data["error"]["code"], "invalid_token")

        # Login validation: wrong password, wrong username, malformed bodies.
        for body in (
            {"username": DEFAULT_USERNAME, "password": "wrong-password"},
            {"username": "someone-else", "password": DEFAULT_PASSWORD},
        ):
            status, data, _ = await self.http(
                "POST", "/api/v1/login", token=None, json_body=body
            )
            self.assertEqual(status, 401, data)
            self.assertEqual(data["error"]["code"], "invalid_credentials")

        status, data, _ = await self.http(
            "POST",
            "/api/v1/login",
            token=None,
            json_body={"username": DEFAULT_USERNAME},
        )
        self.assertEqual(status, 422, data)
        self.assertEqual(data["error"]["code"], "invalid_credentials")

        status, data = await self.raw_http(
            "POST",
            "/api/v1/login",
            token=None,
            data="{not json",
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(status, 400)
        self.assertEqual(data["error"]["code"], "invalid_json")

        token = await self.login()
        self.assertTrue(token and token != self.token)
        status, data, _ = await self.http("GET", "/api/v1/devices", token=token)
        self.assertEqual(status, 200, data)
        self.assertTrue(data["ok"])
        self.assertEqual(data["user"]["user_id"], DEFAULT_USERNAME)
        self.assertEqual(data["devices"], [])

        status, data, _ = await self.post_command(
            {
                "request_id": "req-no-token-0001",
                "action": "state.get",
                "entity_id": "light.demo_kitchen",
            },
            token=None,
        )
        self.assertEqual(status, 401)
        self.assertEqual(data["error"]["code"], "missing_token")

    async def test_bridge_connect_heartbeat_and_command_roundtrip(self) -> None:
        bridge = await self.connect_bridge(name="我的家")
        info = await self.device_info(DEVICE_1)
        self.assertTrue(info["online"])
        self.assertEqual(info["name"], "我的家")
        self.assertIsNotNone(info["connected_at"])
        self.assertIsNotNone(info["last_seen_at"])
        self.assertNotIn("allowed_entities", info)
        self.assertNotIn("token", info)
        self.assertEqual(
            [item["device_id"] for item in (await self.list_devices())["devices"]],
            [DEVICE_1],
        )

        # Application-level heartbeat: ping gets pong.
        await bridge.ws.send_json({"type": "ping"})
        await self.wait_until(
            lambda: any(message.get("type") == "pong" for message in bridge.messages)
        )

        app_request_id = "req-state-0001"
        status, data, _ = await self.post_command(
            {
                "request_id": app_request_id,
                "action": "state.get",
                "entity_id": "sensor.demo_temperature",
            }
        )
        self.assertEqual(status, 200, data)
        self.assertTrue(data["ok"])
        self.assertEqual(data["request_id"], app_request_id)
        self.assertEqual(data["data"]["entity_id"], "sensor.demo_temperature")
        self.assertEqual(data["data"]["state"], "23.5")
        self.assertEqual(data["data"]["attributes"]["unit_of_measurement"], "°C")
        wire = bridge.requests[-1]
        self.assertEqual(wire["type"], "request")
        self.assertEqual(wire["action"], "state.get")
        self.assertEqual(wire["entity_id"], "sensor.demo_temperature")
        self.assertEqual(len(wire["request_id"]), 32)
        self.assertNotEqual(wire["request_id"], app_request_id)

        status, data, _ = await self.post_command(
            {
                "request_id": "req-light-on-0001",
                "action": "light.turn_on",
                "entity_id": "light.demo_kitchen",
            }
        )
        self.assertEqual(status, 200, data)
        self.assertEqual(data["data"]["state"], "on")
        self.assertEqual(data["data"]["entity_id"], "light.demo_kitchen")
        self.assertEqual(bridge.requests[-1]["action"], "light.turn_on")

        status, data, _ = await self.post_command(
            {
                "request_id": "req-light-off-0001",
                "action": "light.turn_off",
                "entity_id": "light.demo_kitchen",
            }
        )
        self.assertEqual(status, 200, data)
        self.assertEqual(data["data"]["state"], "off")

        # Any <domain>.<service> action is accepted, even when the service
        # domain differs from the entity domain (e.g. homeassistant.turn_on).
        status, data, _ = await self.post_command(
            {
                "request_id": "req-cross-domain-0001",
                "action": "homeassistant.turn_on",
                "entity_id": "light.demo_kitchen",
            }
        )
        self.assertEqual(status, 200, data)
        self.assertEqual(bridge.requests[-1]["action"], "homeassistant.turn_on")

        # states.list has no entity_id and returns all entities from the device.
        status, data, _ = await self.post_command(
            {"request_id": "req-states-list-0001", "action": "states.list"}
        )
        self.assertEqual(status, 200, data)
        self.assertEqual(data["data"]["count"], 3)
        self.assertEqual(len(data["data"]["entities"]), 3)
        self.assertEqual(
            [item["entity_id"] for item in data["data"]["entities"]],
            ["light.demo_kitchen", "switch.demo_plug", "sensor.demo_temperature"],
        )
        wire = bridge.requests[-1]
        self.assertEqual(wire["action"], "states.list")
        self.assertNotIn("entity_id", wire)

    async def test_request_validation(self) -> None:
        bridge = await self.connect_bridge()

        status, data = await self.raw_http(
            "POST",
            command_path(),
            data="{this is not json",
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(status, 400)
        self.assertEqual(data["error"]["code"], "invalid_json")

        status, data, _ = await self.post_command([])
        self.assertEqual(status, 400)
        self.assertEqual(data["error"]["code"], "invalid_request")

        cases = [
            (
                {"action": "state.get", "entity_id": "light.demo_kitchen"},
                "invalid_request_id",
            ),
            (
                {
                    "request_id": "short",
                    "action": "state.get",
                    "entity_id": "light.demo_kitchen",
                },
                "invalid_request_id",
            ),
            (
                {
                    "request_id": "req-unsupported-0001",
                    "action": "not-an-action",
                    "entity_id": "light.demo_kitchen",
                },
                "unsupported_action",
            ),
            (
                {
                    "request_id": "req-unsupported-0002",
                    "action": "Light.Turn_On",
                    "entity_id": "light.demo_kitchen",
                },
                "unsupported_action",
            ),
            (
                {
                    "request_id": "req-missing-action-0001",
                    "entity_id": "light.demo_kitchen",
                },
                "unsupported_action",
            ),
            (
                {
                    "request_id": "req-invalid-entity-0001",
                    "action": "state.get",
                    "entity_id": "not an entity",
                },
                "invalid_entity_id",
            ),
            (
                {
                    "request_id": "req-missing-entity-0001",
                    "action": "light.turn_on",
                },
                "invalid_entity_id",
            ),
        ]
        for body, expected_code in cases:
            with self.subTest(expected_code=expected_code):
                status, data, _ = await self.post_command(body)
                self.assertEqual(status, 422, data)
                self.assertFalse(data["ok"])
                self.assertEqual(data["error"]["code"], expected_code)
                if isinstance(body, dict) and body.get("request_id") not in ("short", None):
                    self.assertEqual(
                        data["error"].get("request_id"), body["request_id"]
                    )

        # None of the rejected requests should have reached the bridge.
        self.assertEqual(bridge.requests, [])

        status, data, _ = await self.post_command(
            {
                "request_id": "req-valid-0001",
                "action": "light.turn_on",
                "entity_id": "light.demo_kitchen",
            }
        )
        self.assertEqual(status, 200, data)
        self.assertEqual(len(bridge.requests), 1)

    async def test_parameter_validation_and_forwarding(self) -> None:
        bridge = await self.connect_bridge()

        invalid_cases = [
            (
                {"action": "switch.turn_on", "entity_id": "light.demo_kitchen", "brightness": 128},
                "unsupported_parameter",
            ),
            (
                {"action": "light.turn_on", "entity_id": "light.demo_kitchen", "brightness": 0},
                "invalid_brightness",
            ),
            (
                {"action": "light.turn_on", "entity_id": "light.demo_kitchen", "brightness": 256},
                "invalid_brightness",
            ),
            (
                {"action": "light.turn_on", "entity_id": "light.demo_kitchen", "brightness": True},
                "invalid_brightness",
            ),
            (
                {"action": "light.turn_on", "entity_id": "light.demo_kitchen", "brightness": "128"},
                "invalid_brightness",
            ),
            (
                {"action": "number.set_value", "entity_id": "number.level", "value": True},
                "invalid_value",
            ),
            (
                {"action": "select.select_option", "entity_id": "select.mode", "option": ""},
                "invalid_option",
            ),
            (
                {"action": "light.turn_on", "entity_id": "light.demo_kitchen", "option": "x"},
                "unsupported_parameter",
            ),
        ]
        for index, (fields, expected_code) in enumerate(invalid_cases):
            body = {"request_id": f"req-param-invalid-{index:04d}", **fields}
            with self.subTest(expected_code=expected_code, fields=fields):
                status, data, _ = await self.post_command(body)
                self.assertEqual(status, 422, data)
                self.assertEqual(data["error"]["code"], expected_code)
        self.assertEqual(bridge.requests, [])

        valid_cases = [
            (
                {"action": "light.turn_on", "entity_id": "light.demo_kitchen", "brightness": 128},
                {"brightness": 128},
            ),
            (
                {"action": "light.turn_on", "entity_id": "light.demo_kitchen", "brightness": 1},
                {"brightness": 1},
            ),
            (
                {"action": "light.turn_on", "entity_id": "light.demo_kitchen", "brightness": 255},
                {"brightness": 255},
            ),
            (
                {"action": "number.set_value", "entity_id": "number.level", "value": 42.5},
                {"value": 42.5},
            ),
            (
                {"action": "input_number.set_value", "entity_id": "input_number.level", "value": 3},
                {"value": 3},
            ),
            (
                {"action": "select.select_option", "entity_id": "select.mode", "option": "sleep"},
                {"option": "sleep"},
            ),
            (
                {"action": "input_select.select_option", "entity_id": "input_select.mode", "option": "eco"},
                {"option": "eco"},
            ),
        ]
        for index, (fields, expected_params) in enumerate(valid_cases):
            with self.subTest(fields=fields):
                status, data, _ = await self.post_command(
                    {"request_id": f"req-param-valid-{index:04d}", **fields}
                )
                self.assertEqual(status, 200, data)
                wire = bridge.requests[-1]
                for key, value in expected_params.items():
                    self.assertEqual(wire[key], value)
                self.assertEqual(wire["action"], fields["action"])
                self.assertEqual(wire["entity_id"], fields["entity_id"])

    async def test_unknown_device_and_offline_errors(self) -> None:
        body = {
            "request_id": "req-unknown-0001",
            "action": "state.get",
            "entity_id": "light.demo_kitchen",
        }
        status, data, _ = await self.post_command(
            body, device_id="ha_does_not_exist"
        )
        self.assertEqual(status, 404, data)
        self.assertEqual(data["error"]["code"], "device_not_found")

        bridge = await self.connect_bridge()
        self.assertEqual(
            [item["device_id"] for item in (await self.list_devices())["devices"]],
            [DEVICE_1],
        )
        await bridge.close()
        await self.wait_online(DEVICE_1, False)

        status, data, response = await self.post_command(body)
        self.assertEqual(status, 503, data)
        self.assertEqual(data["error"]["code"], "device_offline")
        self.assertEqual(data["error"]["request_id"], body["request_id"])
        self.assertEqual(response.headers.get("Retry-After"), "5")

        # A device that connected once stays listed and can be used again.
        bridge = await self.connect_bridge()
        status, data, _ = await self.post_command(body)
        self.assertEqual(status, 200, data)
        self.assertEqual(len(bridge.requests), 1)

    async def test_device_error_and_malformed_bridge_response(self) -> None:
        bridge = await self.connect_bridge()
        bridge.responder = lambda request: {
            "ok": False,
            "error": {"code": "entity_not_found", "message": "实体不存在"},
        }
        request_id = "req-device-error-0001"
        status, data, _ = await self.post_command(
            {
                "request_id": request_id,
                "action": "light.turn_on",
                "entity_id": "light.demo_kitchen",
            }
        )
        self.assertEqual(status, 502, data)
        self.assertEqual(data["error"]["code"], "device_error")
        self.assertEqual(data["error"]["device_code"], "entity_not_found")
        self.assertEqual(data["error"]["message"], "实体不存在")
        self.assertEqual(data["error"]["request_id"], request_id)

        bridge.responder = lambda request: {"ok": True, "data": {"entities": "nope"}}
        status, data, _ = await self.post_command(
            {"request_id": "req-bad-list-0001", "action": "states.list"}
        )
        self.assertEqual(status, 502, data)
        self.assertEqual(data["error"]["code"], "bridge_protocol_error")

        bridge.responder = lambda request: {
            "ok": True,
            "data": {"entities": [{"entity_id": "light.x"}], "count": 1},
        }
        status, data, _ = await self.post_command(
            {"request_id": "req-bad-item-0001", "action": "states.list"}
        )
        self.assertEqual(status, 502, data)
        self.assertEqual(data["error"]["code"], "bridge_protocol_error")

        # A semantically invalid success payload is rejected by the gateway.
        bridge.responder = None
        while not bridge.request_queue.empty():
            bridge.request_queue.get_nowait()
        request_id = "req-malformed-response-0001"
        pending = asyncio.create_task(
            self.post_command(
                {
                    "request_id": request_id,
                    "action": "state.get",
                    "entity_id": "light.demo_kitchen",
                }
            )
        )
        wire_request = await asyncio.wait_for(bridge.request_queue.get(), timeout=1.0)
        await bridge.ws.send_json(
            {
                "type": "response",
                "request_id": wire_request["request_id"],
                "ok": True,
                "data": "not-an-object",
            }
        )
        status, data, _ = await pending
        self.assertEqual(status, 502, data)
        self.assertEqual(data["error"]["code"], "bridge_protocol_error")

        # A valid response after those errors still works.
        bridge.responder = lambda request: {
            "ok": True,
            "data": default_response_data(request),
        }
        status, data, _ = await self.post_command(
            {
                "request_id": "req-after-bad-response-0001",
                "action": "state.get",
                "entity_id": "light.demo_kitchen",
            }
        )
        self.assertEqual(status, 200, data)
        self.assertEqual(data["data"]["state"], "on")

    async def test_timeout_and_retry_with_same_request_id(self) -> None:
        bridge = await self.connect_bridge()
        bridge.responder = None
        body = {
            "request_id": "req-timeout-0001",
            "action": "light.turn_on",
            "entity_id": "light.demo_kitchen",
        }
        started = time.monotonic()
        status, data, _ = await self.post_command(body)
        elapsed = time.monotonic() - started
        self.assertEqual(status, 504, data)
        self.assertEqual(data["error"]["code"], "device_timeout")
        self.assertEqual(data["error"]["request_id"], body["request_id"])
        self.assertGreater(elapsed, self.settings.request_timeout_s * 0.5)
        self.assertEqual(len(bridge.requests), 1)

        # Errors are not cached, so the same id can be retried.
        bridge.responder = lambda request: {
            "ok": True,
            "data": default_response_data(request),
        }
        status, data, _ = await self.post_command(body)
        self.assertEqual(status, 200, data)
        self.assertEqual(data["data"]["state"], "on")
        self.assertEqual(len(bridge.requests), 2)

    async def test_idempotency_inflight_and_ttl(self) -> None:
        started = asyncio.Event()
        release = asyncio.Event()

        async def slow_response(request: dict) -> dict:
            started.set()
            await release.wait()
            return {"ok": True, "data": default_response_data(request)}

        bridge = await self.connect_bridge()
        bridge.responder = slow_response
        body = {
            "request_id": "req-idempotent-0001",
            "action": "light.turn_on",
            "entity_id": "light.demo_kitchen",
        }
        first = asyncio.create_task(self.post_command(body))
        await asyncio.wait_for(started.wait(), timeout=1.0)

        status, data, _ = await self.post_command(body)
        self.assertEqual(status, 409, data)
        self.assertEqual(data["error"]["code"], "request_in_progress")

        release.set()
        status, data, _ = await first
        self.assertEqual(status, 200, data)
        self.assertEqual(data["data"]["state"], "on")
        self.assertEqual(data["request_id"], body["request_id"])

        # Replaying after success returns the same result without a new wire
        # request, even though the handler would now execute immediately.
        status, replay, _ = await self.post_command(body)
        self.assertEqual(status, 200, replay)
        self.assertEqual(replay, data)
        self.assertEqual(len(bridge.requests), 1)

        # The TTL is short in tests (0.5s).  Send a heartbeat so the connection
        # stays alive while the cache entry expires, then allow a new execution.
        await bridge.ws.send_json({"type": "ping"})
        await asyncio.sleep(self.settings.idempotency_ttl_s + 0.15)
        status, after_ttl, _ = await self.post_command(body)
        self.assertEqual(status, 200, after_ttl)
        self.assertEqual(after_ttl["request_id"], body["request_id"])
        self.assertEqual(len(bridge.requests), 2)

    async def test_new_connection_replaces_old_one(self) -> None:
        old_bridge = await self.connect_bridge(name="旧名字")
        new_bridge = await self.connect_bridge(name="新名字")
        await self.wait_until(lambda: old_bridge.ws.closed)
        self.assertEqual(old_bridge.ws.close_code, 4001)
        info = await self.device_info(DEVICE_1)
        self.assertTrue(info["online"])
        self.assertEqual(info["name"], "新名字")

        status, data, _ = await self.post_command(
            {
                "request_id": "req-after-replace-0001",
                "action": "light.turn_on",
                "entity_id": "light.demo_kitchen",
            }
        )
        self.assertEqual(status, 200, data)
        self.assertEqual(len(old_bridge.requests), 0)
        self.assertEqual(len(new_bridge.requests), 1)

        await new_bridge.close()
        await self.wait_online(DEVICE_1, False)
        status, data, _ = await self.post_command(
            {
                "request_id": "req-after-close-0001",
                "action": "state.get",
                "entity_id": "light.demo_kitchen",
            }
        )
        self.assertEqual(status, 503, data)
        self.assertEqual(data["error"]["code"], "device_offline")

    async def test_heartbeat_timeout_marks_bridge_offline(self) -> None:
        # FakeBridge deliberately does not send application-level pings.
        bridge = await self.connect_bridge()
        await self.wait_until(lambda: bridge.ws.closed, timeout=3.0)
        self.assertEqual(bridge.ws.close_code, 4008)
        await self.wait_online(DEVICE_1, False)

    async def assert_hello_rejected(
        self, ws: object, *, error_code: str, close_code: int
    ) -> None:
        message = await ws.receive(timeout=1.0)
        self.assertEqual(message.type, WSMsgType.TEXT, message)
        payload = json.loads(message.data)
        self.assertEqual(payload["type"], "hello_error")
        self.assertEqual(payload["error"]["code"], error_code)
        deadline = time.monotonic() + 1.0
        while time.monotonic() < deadline:
            event = await ws.receive(timeout=1.0)
            if event.type in (WSMsgType.CLOSE, WSMsgType.CLOSING, WSMsgType.CLOSED):
                break
        self.assertEqual(ws.close_code, close_code)
        await ws.close()

    async def test_hello_rejections_and_default_name(self) -> None:
        ws = await self.hello_raw(protocol=1)
        await self.assert_hello_rejected(
            ws, error_code="unsupported_protocol", close_code=4400
        )

        ws = await self.hello_raw(device_id="bad id!")
        await self.assert_hello_rejected(
            ws, error_code="invalid_hello", close_code=4400
        )

        ws = await self.hello_raw(device_id=None)
        await self.assert_hello_rejected(
            ws, error_code="invalid_hello", close_code=4400
        )

        # A non-hello first frame is rejected.
        ws = await self.session.ws_connect(self.ws_url + "/ws/bridge")
        await ws.send_json({"type": "ping"})
        await self.assert_hello_rejected(
            ws, error_code="invalid_hello", close_code=4400
        )

        # A silent socket gets a hello_error and is closed after the timeout.
        silent = await self.session.ws_connect(self.ws_url + "/ws/bridge")
        await self.assert_hello_rejected(
            silent, error_code="invalid_hello", close_code=4400
        )
        self.assertEqual((await self.list_devices())["devices"], [])

        # A hello without name still connects and uses a readable default.
        ws = await self.session.ws_connect(self.ws_url + "/ws/bridge")
        await ws.send_json(
            {"type": "hello", "protocol": 2, "device_id": DEVICE_2}
        )
        ack = json.loads((await ws.receive(timeout=1.0)).data)
        self.assertEqual(ack["type"], "hello_ok")
        self.assertEqual(ack["device_id"], DEVICE_2)
        info = await self.wait_online(DEVICE_2, True)
        self.assertEqual(info["name"], "Home Assistant")
        await ws.close()
        await self.wait_online(DEVICE_2, False)


class OldDatabaseMigrationTests(RelayTestCase, unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self) -> None:
        self._old_tmp = tempfile.TemporaryDirectory(prefix="relay-old-db-")
        path = os.path.join(self._old_tmp.name, "relay.db")
        conn = sqlite3.connect(path)
        with conn:
            conn.executescript(
                """
                CREATE TABLE users (user_id TEXT PRIMARY KEY, display_name TEXT NOT NULL, token_hash TEXT NOT NULL UNIQUE);
                CREATE TABLE devices (device_id TEXT PRIMARY KEY, name TEXT NOT NULL, token_hash TEXT NOT NULL UNIQUE, allowed_entities TEXT NOT NULL DEFAULT '[]', last_seen_at TEXT);
                CREATE TABLE permissions (user_id TEXT NOT NULL, device_id TEXT NOT NULL, PRIMARY KEY (user_id, device_id));
                INSERT INTO devices(device_id, name, token_hash, allowed_entities) VALUES ('old_dev', '旧设备', 'abc', '["light.old"]');
                """
            )
        conn.close()
        await self.start_relay(database_path=path)

    async def asyncTearDown(self) -> None:
        await self.stop_relay()
        self._old_tmp.cleanup()

    async def test_old_schema_is_replaced_and_devices_reregister(self) -> None:
        # Old token/allowlist rows are discarded; login works with the account.
        self.assertEqual((await self.list_devices())["devices"], [])
        bridge = await self.connect_bridge(device_id="old_dev", name="新设备")
        info = await self.device_info("old_dev")
        self.assertTrue(info["online"])
        self.assertEqual(info["name"], "新设备")
        self.assertNotIn("allowed_entities", info)
        status, data, _ = await self.http(
            "POST",
            command_path("old_dev"),
            json_body={
                "request_id": "req-migrated-0001",
                "action": "light.turn_on",
                "entity_id": "light.old",
            },
        )
        self.assertEqual(status, 200, data)
        self.assertEqual(bridge.requests[-1]["action"], "light.turn_on")


if __name__ == "__main__":
    unittest.main()
