from __future__ import annotations

import asyncio
import json
import sys
import tempfile
import unittest
import urllib.error
import urllib.request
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
from ha_relay_bridge.ingress import IngressServer  # noqa: E402
from ha_relay_bridge.runtime import BridgeRuntime  # noqa: E402


class StubHAClient:
    def __init__(self) -> None:
        self.calls: list[tuple] = []

    async def get_state(self, entity_id: str) -> dict:
        return normalize_state({"entity_id": entity_id, "state": "on"})

    async def list_states(self) -> dict:
        return {
            "entities": [
                {"entity_id": "light.a", "state": "on", "attributes": {}},
                {"entity_id": "sensor.b", "state": "1", "attributes": {}},
            ],
            "count": 2,
        }

    async def call_service(
        self, action: str, entity_id: str, *, extra_data: dict | None = None
    ) -> None:
        self.calls.append(
            (action, entity_id, dict(extra_data)) if extra_data else (action, entity_id)
        )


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
        for required in (
            "name:",
            "version:",
            "slug:",
            "image:",
            "schema:",
            "options:",
            "ingress: true",
            "ingress_port: 8099",
            "panel_admin: true",
            "read_only:",
            "allowed_domains:",
        ):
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

    def test_parses_read_only_and_allowed_domains(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "options.json"
            env = {"SUPERVISOR_TOKEN": "token", "RELAY_DATA_DIR": tmp}
            path.write_text(
                json.dumps(
                    {
                        "relay_url": "192.168.1.10:8080",
                        "read_only": True,
                        "allowed_domains": "light, switch, Light, sensor",
                    }
                ),
                encoding="utf-8",
            )
            settings = load_settings(env, options_path=str(path))
            self.assertTrue(settings.read_only)
            self.assertEqual(settings.allowed_domains, ("light", "switch", "sensor"))

            path.write_text(
                json.dumps({"relay_url": "192.168.1.10:8080"}),
                encoding="utf-8",
            )
            defaults = load_settings(env, options_path=str(path))
            self.assertFalse(defaults.read_only)
            self.assertEqual(defaults.allowed_domains, ())

            path.write_text(
                json.dumps(
                    {
                        "relay_url": "192.168.1.10:8080",
                        "allowed_domains": "light,bad domain",
                    }
                ),
                encoding="utf-8",
            )
            with self.assertRaises(ValueError):
                load_settings(env, options_path=str(path))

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
        self.assertEqual(listed["count"], 2)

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

    async def test_execute_forwards_validated_service_data(self) -> None:
        await self.bridge._execute(
            "light.turn_on", "light.a", service_data={"brightness": 128}
        )
        self.assertEqual(
            self.ha.calls[-1], ("light.turn_on", "light.a", {"brightness": 128})
        )
        await self.bridge._execute(
            "number.set_value", "number.level", service_data={"value": 42.5}
        )
        self.assertEqual(
            self.ha.calls[-1], ("number.set_value", "number.level", {"value": 42.5})
        )
        await self.bridge._execute(
            "input_select.select_option",
            "input_select.mode",
            service_data={"option": "sleep"},
        )
        self.assertEqual(
            self.ha.calls[-1],
            ("input_select.select_option", "input_select.mode", {"option": "sleep"}),
        )

        invalid = [
            ("switch.turn_on", "light.a", {"brightness": 1}, "invalid_brightness"),
            ("light.turn_on", "light.a", {"brightness": 0}, "invalid_brightness"),
            ("light.turn_on", "light.a", {"brightness": True}, "invalid_brightness"),
            ("light.turn_on", "light.a", {"brightness": 256}, "invalid_brightness"),
            ("number.set_value", "number.level", {"value": True}, "invalid_value"),
            (
                "select.select_option",
                "select.mode",
                {"option": ""},
                "invalid_option",
            ),
            ("light.turn_on", "light.a", {"option": "x"}, "invalid_option"),
            ("light.turn_on", "light.a", {"unknown": 1}, "unsupported_parameter"),
        ]
        for action, entity_id, service_data, code in invalid:
            with self.subTest(action=action, service_data=service_data):
                with self.assertRaises(BridgeRequestError) as caught:
                    await self.bridge._execute(
                        action, entity_id, service_data=service_data
                    )
                self.assertEqual(caught.exception.code, code)
        with self.assertRaises(BridgeRequestError) as caught:
            await self.bridge._execute(
                "light.turn_on",
                "light.a",
                service_data=[("brightness", 128)],  # type: ignore[arg-type]
            )
        self.assertEqual(caught.exception.code, "unsupported_parameter")
        self.assertEqual(len(self.ha.calls), 3)

    async def test_read_only_and_allowed_domains_permissions(self) -> None:
        ha = StubHAClient()
        read_only = RelayBridge(
            BridgeSettings(
                relay_url="ws://127.0.0.1:8080/ws/bridge",
                device_id="ha_test",
                read_only=True,
                allowed_domains=("light",),
            ),
            ha,  # type: ignore[arg-type]
        )
        listed = await read_only._execute("states.list", None)
        self.assertEqual(
            [item["entity_id"] for item in listed["entities"]], ["light.a"]
        )
        self.assertEqual(listed["count"], 1)
        state = await read_only._execute("state.get", "light.a")
        self.assertEqual(state["state"], "on")
        with self.assertRaises(BridgeRequestError) as caught:
            await read_only._execute("light.turn_on", "light.a")
        self.assertEqual(caught.exception.code, "read_only")
        with self.assertRaises(BridgeRequestError) as caught:
            await read_only._execute("state.get", "sensor.b")
        self.assertEqual(caught.exception.code, "domain_not_allowed")
        self.assertEqual(ha.calls, [])

        allowed = RelayBridge(
            BridgeSettings(
                relay_url="ws://127.0.0.1:8080/ws/bridge",
                device_id="ha_test",
                read_only=False,
                allowed_domains=("light",),
            ),
            ha,  # type: ignore[arg-type]
        )
        await allowed._execute("light.turn_on", "light.a")
        await allowed._execute("homeassistant.turn_on", "light.a")
        self.assertEqual(
            ha.calls,
            [("light.turn_on", "light.a"), ("homeassistant.turn_on", "light.a")],
        )
        with self.assertRaises(BridgeRequestError) as caught:
            await allowed._execute("fan.turn_on", "light.a")
        self.assertEqual(caught.exception.code, "domain_not_allowed")


class RuntimeAndIngressTests(unittest.IsolatedAsyncioTestCase):
    def _env(self, tmp: str) -> dict[str, str]:
        return {"RELAY_DATA_DIR": tmp, "HA_URL": "http://127.0.0.1:8123/api"}

    async def test_runtime_updates_options_and_validates(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "options.json"
            path.write_text(
                json.dumps(
                    {
                        "relay_url": "192.168.1.10:8080",
                        "device_name": "Home",
                        "read_only": False,
                        "allowed_domains": "",
                    }
                ),
                encoding="utf-8",
            )
            runtime = BridgeRuntime(str(path), self._env(tmp))
            status = runtime.status()
            self.assertFalse(status["connected"])
            self.assertEqual(
                status["config"]["relay_url"], "ws://192.168.1.10:8080/ws/bridge"
            )
            device_id = status["config"]["device_id"]
            self.assertTrue(device_id.startswith("ha_"))

            result = runtime.update_options(
                {
                    "relay_url": "http://relay.example.com:8080",
                    "device_name": "新名字",
                    "read_only": True,
                    "allowed_domains": "light, switch",
                }
            )
            self.assertTrue(result["ok"])
            self.assertFalse(result["persisted"])
            self.assertIn("SUPERVISOR_TOKEN", result["warning"])
            saved = json.loads(path.read_text(encoding="utf-8"))
            self.assertEqual(saved["read_only"], True)
            self.assertEqual(saved["allowed_domains"], "light,switch")
            status = runtime.status()
            self.assertEqual(
                status["config"]["relay_url"],
                "ws://relay.example.com:8080/ws/bridge",
            )
            self.assertEqual(status["config"]["device_name"], "新名字")
            self.assertTrue(status["config"]["read_only"])
            self.assertEqual(status["config"]["allowed_domains"], ["light", "switch"])

            before = path.read_text(encoding="utf-8")
            with self.assertRaises(ValueError):
                runtime.update_options({"allowed_domains": "light,bad domain"})
            with self.assertRaises(ValueError):
                runtime.update_options({"hacked": True})
            with self.assertRaises(ValueError):
                runtime.update_options({"relay_url": ""})
            self.assertEqual(path.read_text(encoding="utf-8"), before)

    async def test_ingress_server_serves_panel_and_config_api(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "options.json"
            path.write_text(
                json.dumps(
                    {
                        "relay_url": "192.168.1.10:8080",
                        "device_name": "Home",
                        "read_only": False,
                        "allowed_domains": "",
                    }
                ),
                encoding="utf-8",
            )
            runtime = BridgeRuntime(str(path), self._env(tmp))
            server = IngressServer(runtime, host="127.0.0.1", port=0)
            server.start()
            base = f"http://127.0.0.1:{server.port}"
            try:
                def get_json(path_part: str) -> dict:
                    with urllib.request.urlopen(base + path_part, timeout=5) as response:
                        self.assertEqual(response.status, 200)
                        return json.loads(response.read().decode("utf-8"))

                with urllib.request.urlopen(base + "/", timeout=5) as response:
                    html = response.read().decode("utf-8")
                    self.assertIn("HA Relay Bridge", html)
                    self.assertIn("api/config", html)
                    self.assertIn("只读", html)
                status = get_json("/api/status")
                self.assertTrue(status["ok"])
                self.assertEqual(status["config"]["device_name"], "Home")

                request = urllib.request.Request(
                    base + "/api/config",
                    data=json.dumps(
                        {
                            "relay_url": "relay.example.com:9000",
                            "device_name": "书房 HA",
                            "read_only": True,
                            "allowed_domains": "light,sensor",
                        }
                    ).encode("utf-8"),
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(request, timeout=5) as response:
                    self.assertEqual(response.status, 200)
                    result = json.loads(response.read().decode("utf-8"))
                self.assertTrue(result["ok"])
                self.assertEqual(result["config"]["device_name"], "书房 HA")
                status = get_json("/api/status")
                self.assertEqual(
                    status["config"]["relay_url"],
                    "ws://relay.example.com:9000/ws/bridge",
                )
                self.assertTrue(status["config"]["read_only"])
                self.assertEqual(status["config"]["allowed_domains"], ["light", "sensor"])

                bad = urllib.request.Request(
                    base + "/api/config",
                    data=json.dumps({"unknown": 1}).encode("utf-8"),
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                with self.assertRaises(urllib.error.HTTPError) as caught:
                    urllib.request.urlopen(bad, timeout=5)
                self.assertEqual(caught.exception.code, 400)
                caught.exception.close()
            finally:
                server.stop()


if __name__ == "__main__":
    unittest.main()
