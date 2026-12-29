"""SQLite-backed device registry.

The relay only stores devices that connect through the bridge WebSocket plus
their last seen time.  Login uses the single account configured through
environment variables, so there are no user or permission tables any more.
"""

from __future__ import annotations

import sqlite3
import threading
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path

SCHEMA_VERSION = 2


def utc_now_iso() -> str:
    """UTC timestamp with a trailing Z, second precision."""

    return (
        datetime.now(timezone.utc)
        .isoformat(timespec="seconds")
        .replace("+00:00", "Z")
    )


@dataclass(frozen=True)
class User:
    user_id: str
    display_name: str


@dataclass(frozen=True)
class Device:
    device_id: str
    name: str
    last_seen_at: str | None


class Store:
    def __init__(self, path: str) -> None:
        self.path = path
        if path != ":memory:":
            Path(path).expanduser().resolve().parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(path, check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        with self._lock:
            self._conn.execute("PRAGMA foreign_keys = ON")
            if path != ":memory:":
                self._conn.execute("PRAGMA journal_mode = WAL")
            self._create_schema()

    def _create_schema(self) -> None:
        version = self._conn.execute("PRAGMA user_version").fetchone()[0]
        if version >= SCHEMA_VERSION:
            return
        # Version 1 stored users, permissions and device tokens.  Those are
        # intentionally discarded: devices re-register on their next bridge
        # connection, and login now uses RELAY_USERNAME / RELAY_PASSWORD.
        with self._conn:
            self._conn.executescript(
                f"""
                DROP TABLE IF EXISTS permissions;
                DROP TABLE IF EXISTS users;
                DROP TABLE IF EXISTS devices;
                CREATE TABLE devices (
                    device_id    TEXT PRIMARY KEY,
                    name         TEXT NOT NULL,
                    last_seen_at TEXT
                );
                PRAGMA user_version = {SCHEMA_VERSION};
                """
            )

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    # ------------------------------------------------------------------ devices
    def upsert_device(self, device_id: str, name: str, seen_at: str) -> None:
        with self._lock, self._conn:
            self._conn.execute(
                "INSERT INTO devices(device_id, name, last_seen_at) VALUES (?, ?, ?) "
                "ON CONFLICT(device_id) DO UPDATE SET "
                "name = excluded.name, last_seen_at = excluded.last_seen_at",
                (device_id, name, seen_at),
            )

    def mark_device_seen(self, device_id: str, seen_at: str) -> None:
        with self._lock, self._conn:
            self._conn.execute(
                "UPDATE devices SET last_seen_at = ? WHERE device_id = ?",
                (seen_at, device_id),
            )

    def device_exists(self, device_id: str) -> bool:
        with self._lock:
            row = self._conn.execute(
                "SELECT 1 FROM devices WHERE device_id = ?", (device_id,)
            ).fetchone()
        return row is not None

    def get_device(self, device_id: str) -> Device | None:
        with self._lock:
            row = self._conn.execute(
                "SELECT device_id, name, last_seen_at FROM devices WHERE device_id = ?",
                (device_id,),
            ).fetchone()
        return self._device_from_row(row) if row is not None else None

    def list_all_devices(self) -> list[Device]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT device_id, name, last_seen_at FROM devices ORDER BY device_id"
            ).fetchall()
        return [self._device_from_row(row) for row in rows]

    @staticmethod
    def _device_from_row(row: sqlite3.Row) -> Device:
        return Device(
            device_id=row["device_id"],
            name=row["name"],
            last_seen_at=row["last_seen_at"],
        )
