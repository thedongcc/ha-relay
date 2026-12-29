"""Small built-in HTTP server for the Home Assistant ingress sidebar panel."""

from __future__ import annotations

import json
import logging
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

logger = logging.getLogger("ha_relay_bridge.ingress")

_PANEL_PATH = Path(__file__).with_name("panel.html")
_MAX_BODY_BYTES = 64 * 1024


class _IngressHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, address: tuple[str, int], runtime: Any) -> None:
        self.runtime = runtime
        super().__init__(address, _IngressHandler)


class _IngressHandler(BaseHTTPRequestHandler):
    server_version = "HARelayBridge/0.4"
    server: _IngressHTTPServer

    def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
        logger.debug("ingress %s - %s", self.address_string(), format % args)

    def _write(self, status: int, body: bytes, content_type: str) -> None:
        try:
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def _send_json(self, status: int, payload: Any) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self._write(status, body, "application/json; charset=utf-8")

    def _route_path(self) -> str:
        path = urlparse(self.path).path or "/"
        # Home Assistant ingress normally strips its prefix, but accept the
        # prefixed form too so the panel works through proxies.
        marker = "/api/hassio_ingress/"
        if marker in path:
            tail = path.split(marker, 1)[1]
            slash = tail.find("/")
            path = "/" + tail[slash + 1 :] if slash >= 0 else "/"
        return path

    def do_GET(self) -> None:  # noqa: N802
        path = self._route_path()
        runtime: Any = self.server.runtime
        if path in ("/", "/index.html"):
            try:
                body = _PANEL_PATH.read_bytes()
            except OSError:
                self._send_json(500, {"ok": False, "error": {"message": "面板文件缺失"}})
                return
            self._write(200, body, "text/html; charset=utf-8")
            return
        if path == "/api/status":
            try:
                self._send_json(200, runtime.status())
            except Exception:  # noqa: BLE001
                logger.exception("failed to build status")
                self._send_json(500, {"ok": False, "error": {"message": "读取状态失败"}})
            return
        if path == "/api/health":
            self._send_json(200, {"ok": True})
            return
        self._send_json(404, {"ok": False, "error": {"message": "not found"}})

    def do_POST(self) -> None:  # noqa: N802
        path = self._route_path()
        if path != "/api/config":
            self._send_json(404, {"ok": False, "error": {"message": "not found"}})
            return
        try:
            length = int(self.headers.get("Content-Length") or "0")
        except ValueError:
            length = -1
        if length <= 0 or length > _MAX_BODY_BYTES:
            self._send_json(400, {"ok": False, "error": {"message": "请求体大小不合法"}})
            return
        raw = self.rfile.read(length)
        try:
            payload = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, ValueError):
            self._send_json(400, {"ok": False, "error": {"message": "请求体不是合法 JSON"}})
            return
        if not isinstance(payload, dict):
            self._send_json(400, {"ok": False, "error": {"message": "请求体必须是 JSON 对象"}})
            return
        runtime: Any = self.server.runtime
        try:
            result = runtime.update_options(payload)
        except ValueError as exc:
            self._send_json(400, {"ok": False, "error": {"message": str(exc)}})
            return
        except Exception:  # noqa: BLE001
            logger.exception("failed to update options")
            self._send_json(500, {"ok": False, "error": {"message": "保存配置失败"}})
            return
        self._send_json(200, result)


class IngressServer:
    """Runs the ingress HTTP server in a background daemon thread."""

    def __init__(self, runtime: Any, *, host: str = "0.0.0.0", port: int = 8099) -> None:
        self._httpd = _IngressHTTPServer((host, port), runtime)
        self._thread: threading.Thread | None = None

    @property
    def port(self) -> int:
        return int(self._httpd.server_address[1])

    def start(self) -> None:
        if self._thread is not None:
            return
        self._thread = threading.Thread(
            target=self._httpd.serve_forever,
            kwargs={"poll_interval": 0.25},
            name="ha-relay-ingress",
            daemon=True,
        )
        self._thread.start()

    def stop(self) -> None:
        self._httpd.shutdown()
        self._httpd.server_close()
        if self._thread is not None:
            self._thread.join(timeout=2)
            self._thread = None
