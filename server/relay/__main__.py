"""Run the relay: python -m relay (from the server directory)."""

from __future__ import annotations

import logging

from aiohttp import web

from .app import create_app
from .config import Settings


def main() -> None:
    settings = Settings.from_env()
    logging.basicConfig(
        level=getattr(logging, settings.log_level, logging.INFO),
        format="%(asctime)s %(levelname)s %(name)s %(message)s",
    )
    logging.getLogger("aiohttp.access").setLevel(logging.WARNING)
    logger = logging.getLogger("relay.main")
    logger.info(
        "starting HA Relay on %s:%s (db=%s, request_timeout=%.1fs, heartbeat=%.1fs)",
        settings.host,
        settings.port,
        settings.database_path,
        settings.request_timeout_s,
        settings.heartbeat_interval_s,
    )
    web.run_app(
        create_app(settings),
        host=settings.host,
        port=settings.port,
        access_log=None,
        print=None,
    )


if __name__ == "__main__":
    main()
