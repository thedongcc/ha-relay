"""Bridge lifecycle supervisor with live reload and shared status."""

from __future__ import annotations

import asyncio
import json
import logging
import os
import threading
import urllib.error
import urllib.request
from collections.abc import Mapping
from pathlib import Path
from typing import Any

from . import __version__
from .bridge import BridgeState, RelayBridge, now_iso
from .config import (
    BridgeSettings,
    _parse_bool,
    load_settings,
    load_settings_from_options,
    parse_allowed_domains,
)
from .ha_client import HAClient

logger = logging.getLogger("ha_relay_bridge.runtime")

EDITABLE_OPTION_KEYS = ("relay_url", "device_name", "read_only", "allowed_domains")


class BridgeRuntime:
    """Runs the bridge, reloads it when options change and exposes status."""

    def __init__(
        self,
        options_path: str,
        environ: Mapping[str, str] | None = None,
    ) -> None:
        self.options_path = Path(options_path)
        self.environ = dict(os.environ if environ is None else environ)
        self.state = BridgeState()
        self._started_at = now_iso()
        self._lock = threading.RLock()
        self._loop: asyncio.AbstractEventLoop | None = None
        self._reload_event: asyncio.Event | None = None
        self._current_settings: BridgeSettings | None = None
        self._config_error: str | None = None
        self._last_reload_error: str | None = None
        try:
            settings = load_settings(
                environ=self.environ, options_path=str(self.options_path)
            )
            self._current_settings = settings
        except Exception as exc:  # noqa: BLE001 - surfaced through status API
            self._config_error = str(exc)

    # ------------------------------------------------------------------ helpers
    def _read_options_raw(self) -> dict[str, Any]:
        if not self.options_path.is_file():
            return {}
        try:
            data = json.loads(self.options_path.read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            raise ValueError(f"无法读取当前配置 {self.options_path}: {exc}") from exc
        if not isinstance(data, dict):
            raise ValueError("当前 options.json 不是 JSON 对象")
        return data

    def _write_options(self, options: Mapping[str, Any]) -> None:
        self.options_path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.options_path.with_name(self.options_path.name + ".tmp")
        tmp.write_text(
            json.dumps(options, ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )
        os.replace(tmp, self.options_path)

    def _persist_to_supervisor(
        self, options: Mapping[str, Any]
    ) -> tuple[bool, str | None]:
        token = self.environ.get("SUPERVISOR_TOKEN", "").strip()
        if not token:
            return False, "未检测到 SUPERVISOR_TOKEN，配置只写入本地 options.json（重启加载项后可能被 Supervisor 配置覆盖）"
        url = self.environ.get(
            "RELAY_SUPERVISOR_OPTIONS_URL",
            "http://supervisor/addons/self/options",
        )
        payload = {
            "options": {
                key: options[key]
                for key in EDITABLE_OPTION_KEYS
                if key in options
            }
        }
        request = urllib.request.Request(
            url,
            data=json.dumps(payload).encode("utf-8"),
            headers={
                "Authorization": f"Bearer {token}",
                "Content-Type": "application/json",
                "Accept": "application/json",
            },
            method="POST",
        )
        try:
            with urllib.request.urlopen(request, timeout=6) as response:
                response.read()
            return True, None
        except urllib.error.HTTPError as exc:
            body = ""
            try:
                body = exc.read(300).decode("utf-8", errors="replace")
            except Exception:
                pass
            return False, f"Supervisor 保存配置失败（HTTP {exc.code}）：{body or exc.reason}"
        except Exception as exc:  # noqa: BLE001 - network failure is non fatal
            return False, f"Supervisor 保存配置失败：{exc}"

    @staticmethod
    def _config_summary(settings: BridgeSettings | None) -> dict[str, Any]:
        if settings is None:
            return {
                "relay_url": "",
                "device_name": "",
                "device_id": "",
                "read_only": False,
                "allowed_domains": [],
            }
        return {
            "relay_url": settings.relay_url,
            "device_name": settings.device_name,
            "device_id": settings.device_id,
            "read_only": settings.read_only,
            "allowed_domains": list(settings.allowed_domains),
            "ha_url": settings.ha_url,
        }

    # ------------------------------------------------------------------ public API
    def status(self) -> dict[str, Any]:
        with self._lock:
            settings = self._current_settings
            config_error = self._config_error
            last_reload_error = self._last_reload_error
            config = self._config_summary(settings)
        connection = self.state.snapshot()
        return {
            "ok": True,
            "version": __version__,
            "started_at": self._started_at,
            "connected": connection["connected"],
            "connected_at": connection["connected_at"],
            "last_connected_at": connection["last_connected_at"],
            "last_error": connection["last_error"],
            "entity_count": connection["entity_count"],
            "last_message_at": connection["last_message_at"],
            "config": config,
            "config_error": config_error,
            "last_reload_error": last_reload_error,
        }

    def update_options(self, updates: Mapping[str, Any]) -> dict[str, Any]:
        if not isinstance(updates, Mapping):
            raise ValueError("请求体必须是 JSON 对象")
        unknown = sorted(set(updates) - set(EDITABLE_OPTION_KEYS))
        if unknown:
            raise ValueError(f"不允许修改的配置项：{', '.join(unknown)}")
        with self._lock:
            options = self._read_options_raw()
            for key, value in updates.items():
                if key == "relay_url":
                    if not isinstance(value, str) or not value.strip():
                        raise ValueError("relay_url 不能为空")
                    options[key] = value.strip()
                elif key == "device_name":
                    if not isinstance(value, str):
                        raise ValueError("device_name 必须是字符串")
                    options[key] = value.strip()
                elif key == "read_only":
                    options[key] = _parse_bool(value, "read_only")
                elif key == "allowed_domains":
                    if isinstance(value, str):
                        cleaned = ",".join(parse_allowed_domains(value))
                        options[key] = cleaned
                    elif isinstance(value, (list, tuple)):
                        cleaned_list = parse_allowed_domains(value)
                        options[key] = ",".join(cleaned_list)
                    elif value is None:
                        options[key] = ""
                    else:
                        raise ValueError("allowed_domains 必须是逗号分隔的字符串或字符串数组")
            # Validate the merged options using the same rules as startup.
            candidate = load_settings_from_options(options, self.environ)
            self._write_options(options)
            self._current_settings = candidate
            self._config_error = None
            self._last_reload_error = None
            if self._loop is not None and self._reload_event is not None:
                self._loop.call_soon_threadsafe(self._reload_event.set)
        persisted, warning = self._persist_to_supervisor(options)
        if not persisted and warning:
            logger.warning("%s", warning)
        with self._lock:
            config = self._config_summary(self._current_settings)
        return {
            "ok": True,
            "persisted": persisted,
            "warning": warning,
            "config": config,
        }

    async def _wait_for_reload(self) -> None:
        if self._reload_event is not None:
            await self._reload_event.wait()
            self._reload_event.clear()

    async def run_forever(self) -> None:
        self._loop = asyncio.get_running_loop()
        self._reload_event = asyncio.Event()
        while True:
            try:
                settings = load_settings(
                    environ=self.environ, options_path=str(self.options_path)
                )
            except Exception as exc:  # noqa: BLE001
                logger.error("invalid bridge configuration: %s", exc)
                with self._lock:
                    self._config_error = str(exc)
                    self._last_reload_error = str(exc)
                await self._wait_for_reload()
                continue
            with self._lock:
                self._current_settings = settings
                self._config_error = None
                self._last_reload_error = None
            logger.info(
                "starting bridge device_id=%s relay_url=%s read_only=%s allowed_domains=%s",
                settings.device_id,
                settings.relay_url,
                settings.read_only,
                ",".join(settings.allowed_domains) or "*",
            )
            ha_client = HAClient(
                settings.ha_url,
                settings.supervisor_token,
                timeout_s=settings.ha_timeout_s,
            )
            bridge = RelayBridge(settings, ha_client, state=self.state)
            bridge_task = asyncio.create_task(bridge.run_forever())
            reload_task = asyncio.create_task(self._reload_event.wait())
            done, _ = await asyncio.wait(
                {bridge_task, reload_task},
                return_when=asyncio.FIRST_COMPLETED,
            )
            if reload_task in done:
                logger.info("configuration changed; restarting bridge connection")
                bridge_task.cancel()
                await asyncio.gather(bridge_task, return_exceptions=True)
                self.state.set_disconnected()
                self._reload_event.clear()
                await asyncio.sleep(0.1)
                continue
            reload_task.cancel()
            await asyncio.gather(reload_task, return_exceptions=True)
            error_text = "bridge loop stopped unexpectedly"
            if bridge_task.done() and not bridge_task.cancelled():
                try:
                    exc = bridge_task.exception()
                except asyncio.CancelledError:
                    exc = None
                if exc is not None:
                    error_text = f"{type(exc).__name__}: {exc}"
                    logger.error("bridge task failed: %s", error_text)
            self.state.set_error(error_text)
            with self._lock:
                self._last_reload_error = error_text
            await asyncio.sleep(settings.reconnect_min_s)


__all__ = ["BridgeRuntime", "EDITABLE_OPTION_KEYS"]
