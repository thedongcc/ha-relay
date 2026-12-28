"""SQLite-backed demo metadata: users, devices, permissions.

The demo stores SHA-256 hashes of high-entropy bearer tokens.  This is not a
replacement for a real identity provider: App login, token rotation and audit
retention belong to the production phase of the roadmap.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import re
import sqlite3
import threading
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from .protocol import validate_allowed_entities

ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")
MIN_TOKEN_LENGTH = 8


def utc_now_iso() -> str:
    """UTC timestamp with a trailing Z, second precision."""

    return (
        datetime.now(timezone.utc)
        .isoformat(timespec="seconds")
        .replace("+00:00", "Z")
    )


def hash_token(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


@dataclass(frozen=True)
class User:
    user_id: str
    display_name: str


@dataclass(frozen=True)
class Device:
    device_id: str
    name: str
    allowed_entities: tuple[str, ...]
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
        with self._conn:
            self._conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS users (
                    user_id       TEXT PRIMARY KEY,
                    display_name  TEXT NOT NULL,
                    token_hash    TEXT NOT NULL UNIQUE
                );
                CREATE TABLE IF NOT EXISTS devices (
                    device_id       TEXT PRIMARY KEY,
                    name            TEXT NOT NULL,
                    token_hash      TEXT NOT NULL UNIQUE,
                    allowed_entities TEXT NOT NULL DEFAULT '[]',
                    last_seen_at    TEXT
                );
                CREATE TABLE IF NOT EXISTS permissions (
                    user_id   TEXT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
                    device_id TEXT NOT NULL REFERENCES devices(device_id) ON DELETE CASCADE,
                    PRIMARY KEY (user_id, device_id)
                );
                """
            )

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    # ------------------------------------------------------------------ seeding
    def seed_if_empty(self, payload: Mapping[str, Any]) -> bool:
        """Seed the demo database once.

        Plain tokens are accepted only in this local bootstrap file.  They are
        converted to hashes before being stored and are never written to logs.
        """

        with self._lock:
            users_count = self._conn.execute("SELECT COUNT(*) FROM users").fetchone()[0]
            devices_count = self._conn.execute("SELECT COUNT(*) FROM devices").fetchone()[0]
            if users_count or devices_count:
                return False

            users, devices, permissions = self._validate_bootstrap(payload)
            try:
                with self._conn:
                    for user_id, display_name, token in users:
                        self._conn.execute(
                            "INSERT INTO users(user_id, display_name, token_hash) VALUES (?, ?, ?)",
                            (user_id, display_name, hash_token(token)),
                        )
                    for device_id, name, token, entities in devices:
                        self._conn.execute(
                            "INSERT INTO devices(device_id, name, token_hash, allowed_entities) "
                            "VALUES (?, ?, ?, ?)",
                            (device_id, name, hash_token(token), json.dumps(entities)),
                        )
                    for user_id, device_ids in permissions.items():
                        self._conn.executemany(
                            "INSERT INTO permissions(user_id, device_id) VALUES (?, ?)",
                            [(user_id, device_id) for device_id in sorted(set(device_ids))],
                        )
            except sqlite3.IntegrityError as exc:
                raise ValueError(
                    "bootstrap contains duplicate tokens or invalid references"
                ) from exc
            return True

    @staticmethod
    def _validate_bootstrap(
        payload: Mapping[str, Any],
    ) -> tuple[
        list[tuple[str, str, str]],
        list[tuple[str, str, str, tuple[str, ...]]],
        dict[str, list[str]],
    ]:
        if not isinstance(payload, Mapping):
            raise ValueError("bootstrap must be a JSON object")

        raw_users = payload.get("users", [])
        raw_devices = payload.get("devices", [])
        raw_permissions = payload.get("permissions", {})
        if not isinstance(raw_users, list) or not isinstance(raw_devices, list):
            raise ValueError("bootstrap users and devices must be lists")
        if not isinstance(raw_permissions, Mapping):
            raise ValueError("bootstrap permissions must be an object")

        users: list[tuple[str, str, str]] = []
        user_ids: set[str] = set()
        tokens: set[str] = set()
        for index, raw in enumerate(raw_users):
            if not isinstance(raw, Mapping):
                raise ValueError(f"users[{index}] must be an object")
            user_id = raw.get("id")
            name = raw.get("name")
            token = raw.get("token")
            if not isinstance(user_id, str) or not ID_RE.fullmatch(user_id):
                raise ValueError(f"users[{index}].id is invalid")
            if not isinstance(name, str) or not name.strip():
                raise ValueError(f"users[{index}].name is required")
            if not isinstance(token, str) or len(token) < MIN_TOKEN_LENGTH:
                raise ValueError(
                    f"users[{index}].token must contain at least {MIN_TOKEN_LENGTH} characters"
                )
            if user_id in user_ids or hash_token(token) in tokens:
                raise ValueError("user ids and user tokens must be unique")
            user_ids.add(user_id)
            tokens.add(hash_token(token))
            users.append((user_id, name.strip()[:80], token))

        devices: list[tuple[str, str, str, tuple[str, ...]]] = []
        device_ids: set[str] = set()
        device_tokens: set[str] = set()
        for index, raw in enumerate(raw_devices):
            if not isinstance(raw, Mapping):
                raise ValueError(f"devices[{index}] must be an object")
            device_id = raw.get("id")
            name = raw.get("name")
            token = raw.get("token")
            if not isinstance(device_id, str) or not ID_RE.fullmatch(device_id):
                raise ValueError(f"devices[{index}].id is invalid")
            if not isinstance(name, str) or not name.strip():
                raise ValueError(f"devices[{index}].name is required")
            if not isinstance(token, str) or len(token) < MIN_TOKEN_LENGTH:
                raise ValueError(
                    f"devices[{index}].token must contain at least {MIN_TOKEN_LENGTH} characters"
                )
            entity_values = raw.get("entities", [])
            try:
                entities = validate_allowed_entities(entity_values, max_count=256)
            except ValueError as exc:
                raise ValueError(f"devices[{index}].entities: {exc}") from exc
            if device_id in device_ids or hash_token(token) in device_tokens:
                raise ValueError("device ids and device tokens must be unique")
            device_ids.add(device_id)
            device_tokens.add(hash_token(token))
            devices.append((device_id, name.strip()[:80], token, entities))

        permissions: dict[str, list[str]] = {}
        for user_id, device_list in raw_permissions.items():
            if user_id not in user_ids:
                raise ValueError(f"permissions references unknown user {user_id!r}")
            if not isinstance(device_list, list):
                raise ValueError(f"permissions for {user_id!r} must be a list")
            cleaned: list[str] = []
            for device_id in device_list:
                if device_id not in device_ids:
                    raise ValueError(
                        f"permissions references unknown device {device_id!r}"
                    )
                cleaned.append(device_id)
            permissions[user_id] = cleaned
        return users, devices, permissions

    # ---------------------------------------------------------------- auth/query
    def authenticate_user(self, token: str) -> User | None:
        if not token:
            return None
        digest = hash_token(token)
        with self._lock:
            row = self._conn.execute(
                "SELECT user_id, display_name, token_hash FROM users WHERE token_hash = ?",
                (digest,),
            ).fetchone()
        if row is None or not hmac.compare_digest(row["token_hash"], digest):
            return None
        return User(user_id=row["user_id"], display_name=row["display_name"])

    def authenticate_device(self, device_id: str, token: str) -> Device | None:
        if not device_id or not token:
            return None
        with self._lock:
            row = self._conn.execute(
                "SELECT device_id, name, token_hash, allowed_entities, last_seen_at "
                "FROM devices WHERE device_id = ?",
                (device_id,),
            ).fetchone()
        if row is None or not hmac.compare_digest(row["token_hash"], hash_token(token)):
            return None
        return self._device_from_row(row)

    def get_device(self, device_id: str) -> Device | None:
        with self._lock:
            row = self._conn.execute(
                "SELECT device_id, name, allowed_entities, last_seen_at "
                "FROM devices WHERE device_id = ?",
                (device_id,),
            ).fetchone()
        return self._device_from_row(row) if row is not None else None

    def user_can_access(self, user_id: str, device_id: str) -> bool:
        with self._lock:
            row = self._conn.execute(
                "SELECT 1 FROM permissions WHERE user_id = ? AND device_id = ?",
                (user_id, device_id),
            ).fetchone()
        return row is not None

    def list_devices_for_user(self, user_id: str) -> list[Device]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT d.device_id, d.name, d.allowed_entities, d.last_seen_at "
                "FROM devices AS d JOIN permissions AS p ON p.device_id = d.device_id "
                "WHERE p.user_id = ? ORDER BY d.device_id",
                (user_id,),
            ).fetchall()
        return [self._device_from_row(row) for row in rows]

    def list_all_devices(self) -> list[Device]:
        """Return every registered device for the authenticated admin dashboard."""

        with self._lock:
            rows = self._conn.execute(
                "SELECT device_id, name, allowed_entities, last_seen_at "
                "FROM devices ORDER BY device_id"
            ).fetchall()
        return [self._device_from_row(row) for row in rows]

    @staticmethod
    def _device_from_row(row: sqlite3.Row) -> Device:
        try:
            raw_entities = json.loads(row["allowed_entities"])
            if not isinstance(raw_entities, list):
                raw_entities = []
        except (TypeError, ValueError):
            raw_entities = []
        return Device(
            device_id=row["device_id"],
            name=row["name"],
            allowed_entities=tuple(str(value) for value in raw_entities),
            last_seen_at=row["last_seen_at"],
        )

    # ------------------------------------------------------------ bridge updates
    def mark_device_connected(
        self, device_id: str, allowed_entities: Sequence[str], seen_at: str
    ) -> None:
        with self._lock, self._conn:
            self._conn.execute(
                "UPDATE devices SET allowed_entities = ?, last_seen_at = ? WHERE device_id = ?",
                (json.dumps(list(allowed_entities)), seen_at, device_id),
            )

    def mark_device_seen(self, device_id: str, seen_at: str) -> None:
        with self._lock, self._conn:
            self._conn.execute(
                "UPDATE devices SET last_seen_at = ? WHERE device_id = ?",
                (seen_at, device_id),
            )
