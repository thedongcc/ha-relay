"""Small exception vocabulary shared by HTTP handlers and the gateway."""

from __future__ import annotations

from typing import Any


class ApiError(Exception):
    """An error that can be returned to the Android client as JSON."""

    def __init__(
        self,
        status: int,
        code: str,
        message: str,
        *,
        headers: dict[str, str] | None = None,
        request_id: str | None = None,
        extra: dict[str, Any] | None = None,
    ) -> None:
        super().__init__(message)
        self.status = status
        self.code = code
        self.message = message
        self.headers = headers
        self.request_id = request_id
        self.extra = extra


class DeviceOfflineError(Exception):
    """No live bridge connection is available for this device."""


class RequestTimeoutError(Exception):
    """The bridge did not answer before the command deadline."""


class EntityNotAllowedError(Exception):
    """The entity is not in the connected bridge's allowlist."""
