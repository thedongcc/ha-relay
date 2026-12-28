from __future__ import annotations

import unittest

from support import (
    DEMO_USER_TOKEN,
    DEVICE_1,
    DEVICE_2,
    RelayTestCase,
)

ADMIN_TOKEN = "test-admin-token-2026"


class DashboardTests(RelayTestCase, unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self) -> None:
        await self.start_relay(admin_token=ADMIN_TOKEN)

    async def asyncTearDown(self) -> None:
        await self.stop_relay()

    async def test_dashboard_page_is_served_without_secrets(self) -> None:
        for path in ("/", "/dashboard"):
            async with self.session.get(self.base_url + path) as response:
                self.assertEqual(response.status, 200)
                self.assertEqual(response.content_type, "text/html")
                self.assertIn("text/html", response.headers["Content-Type"])
                self.assertIn("charset=utf-8", response.headers["Content-Type"].lower())
                self.assertEqual(response.headers["Cache-Control"], "no-store")
                self.assertIn("frame-ancestors 'none'", response.headers["Content-Security-Policy"])
                self.assertEqual(response.headers["X-Content-Type-Options"], "nosniff")
                self.assertEqual(response.headers["X-Frame-Options"], "DENY")
                html = await response.text()
                self.assertIn("设备监控台", html)
                self.assertIn("/api/v1/admin/overview", html)
                self.assertNotIn(DEMO_USER_TOKEN, html)
                self.assertNotIn(ADMIN_TOKEN, html)

    async def test_overview_requires_the_admin_token(self) -> None:
        status, data, _ = await self.http(
            "GET", "/api/v1/admin/overview", token=None
        )
        self.assertEqual(status, 401, data)
        self.assertEqual(data["error"]["code"], "missing_token")

        status, data, _ = await self.http(
            "GET", "/api/v1/admin/overview", token=DEMO_USER_TOKEN
        )
        self.assertEqual(status, 401, data)
        self.assertEqual(data["error"]["code"], "invalid_admin_token")

        status, data, response = await self.http(
            "GET", "/api/v1/admin/overview", token="wrong-admin-token"
        )
        self.assertEqual(status, 401, data)
        self.assertEqual(data["error"]["code"], "invalid_admin_token")
        self.assertEqual(response.headers["WWW-Authenticate"], "Bearer")

        # The user API continues to reject the admin token.
        status, data, _ = await self.http(
            "GET", "/api/v1/devices", token=ADMIN_TOKEN
        )
        self.assertEqual(status, 401, data)
        self.assertEqual(data["error"]["code"], "invalid_token")

    async def test_overview_counts_and_device_online_state(self) -> None:
        status, data, _ = await self.http(
            "GET", "/api/v1/admin/overview", token=ADMIN_TOKEN
        )
        self.assertEqual(status, 200, data)
        self.assertTrue(data["ok"])
        self.assertIsInstance(data["server_time"], str)
        self.assertEqual(
            data["summary"],
            {"total_devices": 2, "online_devices": 0, "offline_devices": 2},
        )
        self.assertEqual(
            [item["device_id"] for item in data["devices"]], [DEVICE_1, DEVICE_2]
        )
        offline = {item["device_id"]: item for item in data["devices"]}
        self.assertFalse(offline[DEVICE_1]["online"])
        self.assertIsNone(offline[DEVICE_1]["connected_at"])
        self.assertEqual(
            offline[DEVICE_2]["allowed_entities"],
            ["light.demo_study", "switch.demo_study_fan"],
        )
        # Even the device summary must not expose credential material.
        self.assertNotIn("token", data["devices"][0])
        self.assertNotIn("token_hash", data["devices"][0])

        bridge = await self.connect_bridge(device_id=DEVICE_1)
        status, data, _ = await self.http(
            "GET", "/api/v1/admin/overview", token=ADMIN_TOKEN
        )
        self.assertEqual(status, 200, data)
        self.assertEqual(
            data["summary"],
            {"total_devices": 2, "online_devices": 1, "offline_devices": 1},
        )
        online = data["devices"][0]
        self.assertEqual(online["device_id"], DEVICE_1)
        self.assertTrue(online["online"])
        self.assertIsInstance(online["connected_at"], str)
        self.assertIsInstance(online["last_seen_at"], str)
        self.assertEqual(
            online["allowed_entities"],
            ["light.demo_kitchen", "sensor.demo_temperature", "switch.demo_plug"],
        )

        await bridge.close()
        await self.wait_online(DEVICE_1, False)
        status, data, _ = await self.http(
            "GET", "/api/v1/admin/overview", token=ADMIN_TOKEN
        )
        self.assertEqual(status, 200, data)
        self.assertEqual(
            data["summary"],
            {"total_devices": 2, "online_devices": 0, "offline_devices": 2},
        )
        offline = data["devices"][0]
        self.assertFalse(offline["online"])
        self.assertIsNone(offline["connected_at"])
        self.assertIsInstance(offline["last_seen_at"], str)


class DashboardDisabledTests(RelayTestCase, unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self) -> None:
        await self.start_relay()

    async def asyncTearDown(self) -> None:
        await self.stop_relay()

    async def test_disabled_without_admin_token_but_page_still_loads(self) -> None:
        async with self.session.get(self.base_url + "/") as response:
            self.assertEqual(response.status, 200)
            self.assertIn("设备监控台", await response.text())

        status, data, _ = await self.http(
            "GET", "/api/v1/admin/overview", token="anything"
        )
        self.assertEqual(status, 503, data)
        self.assertEqual(data["error"]["code"], "dashboard_disabled")
        self.assertIn("RELAY_ADMIN_TOKEN", data["error"]["message"])


if __name__ == "__main__":
    unittest.main()
