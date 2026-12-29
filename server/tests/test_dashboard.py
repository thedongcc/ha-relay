from __future__ import annotations

import unittest

from support import (
    DEFAULT_PASSWORD,
    DEVICE_1,
    RelayTestCase,
)


class DashboardTests(RelayTestCase, unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self) -> None:
        await self.start_relay()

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
                self.assertIn("/api/v1/login", html)
                self.assertIn("/api/v1/overview", html)
                self.assertIn("/static/dashboard.css", html)
                self.assertNotIn(DEFAULT_PASSWORD, html)
                self.assertNotIn(self.token, html)
                self.assertNotIn("RELAY_ADMIN_TOKEN", html)

    async def test_dashboard_stylesheet_is_served(self) -> None:
        async with self.session.get(self.base_url + "/static/dashboard.css") as response:
            self.assertEqual(response.status, 200)
            self.assertEqual(response.content_type, "text/css")
            css = await response.text()
            self.assertGreater(len(css), 1000)
            self.assertIn(".sync-chip", css)

    async def test_overview_requires_login_session(self) -> None:
        status, data, _ = await self.http(
            "GET", "/api/v1/overview", token=None
        )
        self.assertEqual(status, 401, data)
        self.assertEqual(data["error"]["code"], "missing_token")

        status, data, response = await self.http(
            "GET", "/api/v1/overview", token="wrong-session-token"
        )
        self.assertEqual(status, 401, data)
        self.assertEqual(data["error"]["code"], "invalid_token")
        self.assertEqual(response.headers["WWW-Authenticate"], "Bearer")

        # The app API and the dashboard share the same login session.
        status, data, _ = await self.http("GET", "/api/v1/overview")
        self.assertEqual(status, 200, data)
        status, data, _ = await self.http("GET", "/api/v1/devices")
        self.assertEqual(status, 200, data)

    async def test_overview_counts_and_device_online_state(self) -> None:
        status, data, _ = await self.http("GET", "/api/v1/overview")
        self.assertEqual(status, 200, data)
        self.assertTrue(data["ok"])
        self.assertIsInstance(data["server_time"], str)
        self.assertEqual(
            data["summary"],
            {"total_devices": 0, "online_devices": 0, "offline_devices": 0},
        )
        self.assertEqual(data["devices"], [])

        bridge = await self.connect_bridge(device_id=DEVICE_1, name="我的家")
        status, data, _ = await self.http("GET", "/api/v1/overview")
        self.assertEqual(status, 200, data)
        self.assertEqual(
            data["summary"],
            {"total_devices": 1, "online_devices": 1, "offline_devices": 0},
        )
        online = data["devices"][0]
        self.assertEqual(online["device_id"], DEVICE_1)
        self.assertEqual(online["name"], "我的家")
        self.assertTrue(online["online"])
        self.assertIsInstance(online["connected_at"], str)
        self.assertIsInstance(online["last_seen_at"], str)
        self.assertNotIn("allowed_entities", online)
        # Even the device summary must not expose credential material.
        self.assertNotIn("token", online)
        self.assertNotIn("token_hash", online)

        await bridge.close()
        await self.wait_online(DEVICE_1, False)
        status, data, _ = await self.http("GET", "/api/v1/overview")
        self.assertEqual(status, 200, data)
        self.assertEqual(
            data["summary"],
            {"total_devices": 1, "online_devices": 0, "offline_devices": 1},
        )
        offline = data["devices"][0]
        self.assertFalse(offline["online"])
        self.assertIsNone(offline["connected_at"])
        self.assertIsInstance(offline["last_seen_at"], str)


if __name__ == "__main__":
    unittest.main()
