from __future__ import annotations

import asyncio
import json
import sys
import tempfile
import unittest
from pathlib import Path

ADDON_ROOT = Path(__file__).resolve().parents[2]
if str(ADDON_ROOT) not in sys.path:
    sys.path.insert(0, str(ADDON_ROOT))

from ha_relay_bridge.bridge import (  # noqa: E402
    BridgeRequestError,
    RelayBridge,
)
from ha_relay_bridge.config import (  # noqa: E402
    BridgeSettings,
    load_settings,
    normalize_relay_url,
)
from ha_relay_bridge.ha_client import HAError, normalize_state  # noqa: E402


class StubHAClient:
    def __init__(self) -> None:
        self.calls: list[tuple[str, str]] = []

    async def get_state(self, entity_id: str) -> dict:
        return normalize_state({"entity_id": entity_id, "state": "on"})

    async def list_states(self) -> dict:
        return {"entities": [{"entity_id": "light.a", "state": "on", "attributes": {}}], "count": 1}

    async def call_service(self, action: str, entity_id: str) -> None:
        self.calls.append((action, entity_id))


class AddonManifestTests(unittest.TestCase):
    def test_config_yaml_has_no_boolean_watchdog(self) -> None:
        text = (ADDON_ROOT / "ha_relay_bridge" / "config.yaml").read_text(
            encoding="utf-8"
        )
        for line in text.splitlines():
            if line.strip().startswith("watchdog:"):
                self.fail(
                    "add-on config.yaml watchdog must be a URL string; a boolean "
                    f"value makes Supervisor reject the repository: {line.strip()}"
                )
        for required in ("name:", "version:", "slug:", "image:", "schema:", "options:"):
            self.assertIn(required, text)


class RelayUrlTests(unittest.TestCase):
    def test_normalize_accepts_bare_addresses_and_schemes(self) -> None:
        cases = {
            "192.168.1.10:8080": "ws://192.168.1.10:8080/ws/bridge",
            "relay.example.com": "ws://relay.example.com/ws/bridge",
            "relay.example.com:9000/": "ws://relay.example.com:9000/ws/bridge",
            "http://192.168.1.10:8080": "ws://192.168.1.10:8080/ws/bridge",
            "https://relay.example.com": "wss://relay.example.com/ws/bridge",
            "https://relay.example.com/": "wss://relay.example.com/ws/bridge",
            "ws://127.0.0.1:8080/ws/bridge": "ws://127.0.0.1:8080/ws/bridge",
            "wss://relay.example.com/ws/bridge": "wss://relay.example.com/ws/bridge",
            "http://relay.example.com/ws/bridge": "ws://relay.example.com/ws/bridge",
            "wss://relay.example.com/custom": "wss://relay.example.com/custom/ws/bridge",
            "  http://192.168.1.10:8080/  ": "ws://192.168.1.10:8080/ws/bridge",
        }
        for raw, expected in cases.items():
            with self.subTest(raw=raw):
                self.assertEqual(normalize_relay_url(raw), expected)

    def test_normalize_rejects_invalid_addresses(self) -> None:
        for raw in ("", "   ", "ftp://relay.example.com", "ws://", "relay.example.com:99999"):
            with self.subTest(raw=raw):
                with self.assertRaises(ValueError):
                    normalize_relay_url(raw)


class AddonConfigTests(unittest.TestCase):
    def test_load_settings_from_minimal_options_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "options.json"
            path.write_text(
                json.dumps(
                    {
                        "relay_url": "192.168.1.10:8080",
                        "device_name": "我的家",
                    }
                ),
                encoding="utf-8",
            )
            env = {"SUPERVISOR_TOKEN": "fake-supervisor-token", "RELAY_DATA_DIR": tmp}
            settings = load_settings(env, options_path=str(path))
            self.assertEqual(settings.relay_url, "ws://192.168.1.10:8080/ws/bridge")
            self.assertTrue(settings.device_id.startswith("ha_"))
            self.assertEqual(len(settings.device_id), 11)
            self.assertEqual(settings.device_name, "我的家")
            self.assertEqual(settings.ha_url, "http://supervisor/core/api")
            self.assertEqual(settings.supervisor_token, "fake-supervisor-token")
            self.assertEqual(settings.default_ping_interval_s, 20.0)

            # The generated device id is persisted in /data and reused.
            again = load_settings(env, options_path=str(path))
            self.assertEqual(again.device_id, settings.device_id)

    def test_env_overrides_and_default_device_name(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            env = {
                "RELAY_URL": "http://relay.example.com:8080",
                "DEVICE_ID": "ha_local",
                "DEVICE_NAME": "书房",
                "HA_URL": "http://127.0.0.1:8123/api",
                "RELAY_DATA_DIR": tmp,
            }
            settings = load_settings(env, options_path="does-not-exist.json")
            self.assertEqual(settings.relay_url, "ws://relay.example.com:8080/ws/bridge")
            self.assertEqual(settings.device_id, "ha_local")
            self.assertEqual(settings.device_name, "书房")
            self.assertEqual(settings.ha_url, "http://127.0.0.1:8123/api")
            self.assertEqual(settings.supervisor_token, "")

            path = Path(tmp) / "options.json"
            path.write_text(json.dumps({"relay_url": "http://relay.example.com"}), encoding="utf-8")
            defaults = load_settings(env, options_path=str(path))
            self.assertEqual(defaults.device_name, "书房")  # env wins over options

    def test_requires_relay_url_and_supervisor_token(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base = {"RELAY_DATA_DIR": tmp, "SUPERVISOR_TOKEN": "token"}
            with self.assertRaises(ValueError):
                load_settings({**base}, options_path="does-not-exist.json")
            with self.assertRaises(ValueError):
                load_settings(
                    {
                        "RELAY_URL": "192.168.1.10:8080",
                        "RELAY_DATA_DIR": tmp,
                    },
                    options_path="does-not-exist.json",
                )
            with self.assertRaises(ValueError):
                load_settings(
                    {**base, "RELAY_URL": "192.168.1.10:8080", "DEVICE_ID": "bad id!"},
                    options_path="does-not-exist.json",
                )
            with self.assertRaises(ValueError):
                BridgeSettings(relay_url="ws://host/ws/bridge", device_id="ha_1", device_name="  ")

    def test_normalize_state(self) -> None:
        normalized = normalize_state(
            {
                "entity_id": "light.a",
                "state": "unknown",
                "attributes": {"friendly_name": "A"},
                "last_changed": "2026-01-01T00:00:00Z",
            }
        )
        self.assertEqual(normalized["entity_id"], "light.a")
        self.assertEqual(normalized["state"], "unknown")
        self.assertEqual(normalized["attributes"], {"friendly_name": "A"})
        self.assertEqual(normalized["last_changed"], "2026-01-01T00:00:00Z")
        self.assertIsNone(normalized["last_updated"])

        normalized = normalize_state({"entity_id": "light.a", "state": "on"})
        self.assertEqual(normalized["attributes"], {})
        with self.assertRaises(HAError) as caught:
            normalize_state({"entity_id": "light.a"})
        self.assertEqual(caught.exception.code, "ha_invalid_response")


class _FakeWS:
    def __init__(self, replies: list[str]) -> None:
        self.replies = list(replies)
        self.sent: list[str] = []
        self.closed = False

    async def send(self, data: str) -> None:
        self.sent.append(data)

    async def recv(self) -> str:
        if self.replies:
            return self.replies.pop(0)
        await asyncio.sleep(3600)
        return ""


class _RejectingConnect:
    def __init__(self) -> None:
        self.attempts = 0

    def __call__(self, *args, **kwargs) -> "_RejectingConnect":
        return self

    async def __aenter__(self) -> _FakeWS:
        self.attempts += 1
        return _FakeWS(
            [
                json.dumps(
                    {
                        "type": "hello_error",
                        "error": {"code": "unsupported_protocol", "message": "bad"},
                    }
                )
            ]
        )

    async def __aexit__(self, *exc) -> bool:
        return False


class BridgeReconnectTests(unittest.IsolatedAsyncioTestCase):
    async def test_heartbeat_timeout_raises_for_reconnect(self) -> None:
        settings = BridgeSettings(
            relay_url="ws://127.0.0.1:8080/ws/bridge",
            device_id="ha_test",
            heartbeat_timeout_s=0.15,
        )
        bridge = RelayBridge(settings, StubHAClient())  # type: ignore[arg-type]
        ws = _FakeWS(
            [
                json.dumps(
                    {
                        "type": "hello_ok",
                        "protocol": 2,
                        "device_id": "ha_test",
                        "heartbeat_interval_s": 5.0,
                        "request_timeout_s": 5.0,
                    }
                )
            ]
        )
        progress = {"handshook": False}
        with self.assertRaises(ConnectionError):
            await bridge._serve(ws, progress)
        self.assertTrue(progress["handshook"])

    async def test_run_forever_keeps_retrying_after_hello_rejection(self) -> None:
        settings = BridgeSettings(
            relay_url="ws://127.0.0.1:8080/ws/bridge",
            device_id="ha_test",
            reconnect_min_s=0.01,
            reconnect_max_s=0.02,
        )
        connector = _RejectingConnect()
        bridge = RelayBridge(
            settings,
            StubHAClient(),  # type: ignore[arg-type]
            connect_factory=connector,
        )
        task = asyncio.create_task(bridge.run_forever())
        try:
            for _ in range(100):
                if connector.attempts >= 2:
                    break
                await asyncio.sleep(0.01)
            self.assertGreaterEqual(connector.attempts, 2)
        finally:
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)


class BridgeExecuteTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self) -> None:
        self.ha = StubHAClient()
        self.settings = BridgeSettings(
            relay_url="ws://127.0.0.1:8080/ws/bridge", device_id="ha_test"
        )
        self.bridge = RelayBridge(self.settings, self.ha)  # type: ignore[arg-type]

    async def test_execute_handles_generic_services_and_list(self) -> None:
        listed = await self.bridge._execute("states.list", None)
        self.assertEqual(listed["count"], 1)

        state = await self.bridge._execute("fan.turn_on", "fan.bedroom")
        self.assertEqual(state["entity_id"], "fan.bedroom")
        self.assertEqual(self.ha.calls, [("fan.turn_on", "fan.bedroom")])

        state = await self.bridge._execute("homeassistant.toggle", "light.kitchen")
        self.assertEqual(state["state"], "on")
        self.assertEqual(self.ha.calls[-1], ("homeassistant.toggle", "light.kitchen"))

    async def test_execute_rejects_bad_action_or_entity(self) -> None:
        with self.assertRaises(BridgeRequestError) as caught:
            await self.bridge._execute("not an action", "light.kitchen")
        self.assertEqual(caught.exception.code, "action_not_allowed")
        with self.assertRaises(BridgeRequestError) as caught:
            await self.bridge._execute("light.turn_on", "Not An Entity")
        self.assertEqual(caught.exception.code, "invalid_entity_id")
        with self.assertRaises(BridgeRequestError):
            await self.bridge._execute("light.turn_on", None)
        self.assertEqual(self.ha.calls, [])


if __name__ == "__main__":
    unittest.main()
