from __future__ import annotations

import asyncio
import json
import time
import unittest

from aiohttp import WSMsgType

from relay import __version__
from support import (
    DEFAULT_ENTITIES,
    DEMO_USER_TOKEN,
    DEVICE_1,
    DEVICE_2,
    OTHER_USER_TOKEN,
    RelayTestCase,
    default_response_data,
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
        token: str = DEMO_USER_TOKEN,
    ) -> tuple[int, dict, object]:
        return await self.http(
            "POST", command_path(device_id), token=token, json_body=body
        )

    async def test_health_auth_and_device_list(self) -> None:
        status, data, _ = await self.http("GET", "/healthz", token=None)
        self.assertEqual(status, 200)
        self.assertTrue(data["ok"])
        self.assertEqual(data["version"], __version__)
        self.assertEqual(data["protocol"], 1)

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

        status, data, _ = await self.http(
            "GET", "/api/v1/devices", token="wrong-user-token-000"
        )
        self.assertEqual(status, 401)
        self.assertEqual(data["error"]["code"], "invalid_token")

        listing = await self.list_devices()
        self.assertEqual(listing["user"]["user_id"], "demo_user")
        self.assertEqual(
            [item["device_id"] for item in listing["devices"]],
            [DEVICE_1, DEVICE_2],
        )
        for item in listing["devices"]:
            self.assertFalse(item["online"])
            self.assertIsNone(item["last_seen_at"])
            self.assertIsInstance(item["allowed_entities"], list)

        other_listing = await self.list_devices(OTHER_USER_TOKEN)
        self.assertEqual(other_listing["devices"], [])

        command = {
            "request_id": "req-no-token-0001",
            "action": "state.get",
            "entity_id": "light.demo_kitchen",
        }
        status, data, _ = await self.http(
            "POST", command_path(), token=None, json_body=command
        )
        self.assertEqual(status, 401)
        self.assertEqual(data["error"]["code"], "missing_token")

    async def test_bridge_connect_heartbeat_and_command_roundtrip(self) -> None:
        bridge = await self.connect_bridge()
        info = await self.device_info(DEVICE_1)
        self.assertTrue(info["online"])
        self.assertIsNotNone(info["last_seen_at"])
        self.assertEqual(
            info["allowed_entities"], sorted(DEFAULT_ENTITIES[DEVICE_1])
        )
        self.assertFalse((await self.device_info(DEVICE_2))["online"])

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
        self.assertEqual(len(bridge.requests), 1)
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
        self.assertEqual(len(bridge.requests), 2)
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

    async def test_request_validation_and_narrowed_allowlist(self) -> None:
        bridge = await self.connect_bridge(allowed=["light.demo_kitchen"])
        info = await self.device_info(DEVICE_1)
        self.assertEqual(info["allowed_entities"], ["light.demo_kitchen"])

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
                    "action": "light.toggle",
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
                    "request_id": "req-domain-mismatch-0001",
                    "action": "light.turn_on",
                    "entity_id": "switch.demo_plug",
                },
                "action_entity_mismatch",
            ),
            (
                {
                    "request_id": "req-not-allowed-0001",
                    "action": "state.get",
                    "entity_id": "switch.demo_plug",
                },
                "entity_not_allowed",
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

        # The one allowed entity still works on this narrowed connection.
        status, data, _ = await self.post_command(
            {
                "request_id": "req-allowed-0001",
                "action": "light.turn_on",
                "entity_id": "light.demo_kitchen",
            }
        )
        self.assertEqual(status, 200, data)
        self.assertEqual(len(bridge.requests), 1)

    async def test_permissions_do_not_leak_unknown_devices(self) -> None:
        bridge = await self.connect_bridge()
        body = {
            "request_id": "req-permission-0001",
            "action": "light.turn_on",
            "entity_id": "light.demo_kitchen",
        }
        status, data, _ = await self.post_command(body, token=OTHER_USER_TOKEN)
        self.assertEqual(status, 403)
        self.assertEqual(data["error"]["code"], "forbidden")

        status, data, _ = await self.post_command(
            body, device_id="ha_does_not_exist", token=DEMO_USER_TOKEN
        )
        self.assertEqual(status, 403)
        self.assertEqual(data["error"]["code"], "forbidden")
        self.assertEqual(bridge.requests, [])

        # The permitted user succeeds on the same bridge.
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

        # A semantically invalid success payload is rejected by the gateway.
        bridge.responder = None
        # Drop the wire request from the earlier responder so we pick up the
        # request belonging to the pending call below.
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

    async def test_offline_timeout_and_retry_with_same_request_id(self) -> None:
        body = {
            "request_id": "req-timeout-0001",
            "action": "light.turn_on",
            "entity_id": "light.demo_kitchen",
        }
        status, data, response = await self.post_command(body)
        self.assertEqual(status, 503, data)
        self.assertEqual(data["error"]["code"], "device_offline")
        self.assertEqual(data["error"]["request_id"], body["request_id"])
        self.assertEqual(response.headers.get("Retry-After"), "5")

        bridge = await self.connect_bridge()
        bridge.responder = None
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
        old_bridge = await self.connect_bridge()
        new_bridge = await self.connect_bridge()
        await self.wait_until(lambda: old_bridge.ws.closed)
        self.assertEqual(old_bridge.ws.close_code, 4001)
        self.assertTrue((await self.device_info(DEVICE_1))["online"])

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

    async def test_hello_rejections(self) -> None:
        ws = await self.hello_raw(token="definitely-wrong-token")
        await self.assert_hello_rejected(
            ws, error_code="unauthorized", close_code=4401
        )

        ws = await self.hello_raw(protocol=2)
        await self.assert_hello_rejected(
            ws, error_code="unsupported_protocol", close_code=4400
        )

        ws = await self.hello_raw(allowed=["not an entity"])
        await self.assert_hello_rejected(
            ws, error_code="invalid_entities", close_code=4400
        )

        # A silent socket gets a hello_error and is closed after the timeout.
        silent = await self.session.ws_connect(self.ws_url + "/ws/bridge")
        await self.assert_hello_rejected(
            silent, error_code="invalid_hello", close_code=4400
        )
        self.assertFalse((await self.device_info(DEVICE_1))["online"])


if __name__ == "__main__":
    unittest.main()
