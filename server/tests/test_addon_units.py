from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

ADDON_ROOT = Path(__file__).resolve().parents[2]
if str(ADDON_ROOT) not in sys.path:
    sys.path.insert(0, str(ADDON_ROOT))

from ha_relay_bridge.config import BridgeSettings, load_settings  # noqa: E402
from ha_relay_bridge.ha_client import HAError, normalize_state  # noqa: E402


class AddonConfigTests(unittest.TestCase):
    def test_load_settings_from_options_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "options.json"
            path.write_text(
                json.dumps(
                    {
                        "relay_url": "wss://relay.example.com/ws/bridge",
                        "device_id": "ha_001",
                        "device_token": "secret-device-token",
                        "allowed_entities": ["light.a", "switch.b"],
                    }
                ),
                encoding="utf-8",
            )
            settings = load_settings(
                {"SUPERVISOR_TOKEN": "fake-supervisor-token"}, options_path=str(path)
            )
        self.assertEqual(settings.relay_url, "wss://relay.example.com/ws/bridge")
        self.assertEqual(settings.device_id, "ha_001")
        self.assertEqual(settings.device_token, "secret-device-token")
        self.assertEqual(settings.allowed_entities, ("light.a", "switch.b"))
        self.assertEqual(settings.ha_url, "http://supervisor/core/api")
        self.assertEqual(settings.supervisor_token, "fake-supervisor-token")
        self.assertEqual(settings.default_ping_interval_s, 20.0)

    def test_env_overrides_and_entity_deduplication(self) -> None:
        env = {
            "RELAY_URL": "ws://127.0.0.1:8080/ws/bridge",
            "DEVICE_ID": "ha_local",
            "DEVICE_TOKEN": "local-token",
            "ALLOWED_ENTITIES": "light.a, switch.b,light.a",
            "HA_URL": "http://127.0.0.1:8123/api",
        }
        settings = load_settings(env, options_path="does-not-exist.json")
        self.assertEqual(settings.allowed_entities, ("light.a", "switch.b"))
        self.assertEqual(settings.ha_url, "http://127.0.0.1:8123/api")
        self.assertEqual(settings.supervisor_token, "")

    def test_rejects_cleartext_ws_to_remote_host(self) -> None:
        with self.assertRaises(ValueError):
            load_settings(
                {
                    "RELAY_URL": "ws://relay.example.com/ws/bridge",
                    "DEVICE_ID": "ha_001",
                    "DEVICE_TOKEN": "secret",
                    "ALLOWED_ENTITIES": "light.a",
                    "HA_URL": "http://127.0.0.1:8123/api",
                },
                options_path="does-not-exist.json",
            )

    def test_requires_token_entities_and_supervisor_token(self) -> None:
        common = {
            "relay_url": "wss://relay.example.com/ws/bridge",
            "device_id": "ha_001",
            "device_token": "secret",
            "allowed_entities": ("light.a",),
        }
        with self.assertRaises(ValueError):
            BridgeSettings(**{**common, "device_token": ""})
        with self.assertRaises(ValueError):
            BridgeSettings(**{**common, "allowed_entities": ()})
        with self.assertRaises(ValueError):
            load_settings(
                {
                    "RELAY_URL": common["relay_url"],
                    "DEVICE_ID": "ha_001",
                    "DEVICE_TOKEN": "secret",
                    "ALLOWED_ENTITIES": "light.a",
                },
                options_path="does-not-exist.json",
            )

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


if __name__ == "__main__":
    unittest.main()
