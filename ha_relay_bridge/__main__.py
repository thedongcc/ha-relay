"""HAOS add-on entry point: python -u -m ha_relay_bridge."""

from __future__ import annotations

import asyncio
import logging

from .bridge import FatalBridgeError, RelayBridge
from .config import load_settings
from .ha_client import HAClient


def main() -> None:
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(name)s %(message)s",
    )
    logger = logging.getLogger("ha_relay_bridge")
    try:
        settings = load_settings()
    except ValueError as exc:
        logger.error("invalid bridge configuration: %s", exc)
        raise SystemExit(2) from exc

    logger.info(
        "starting bridge device_id=%s name=%r relay_url=%s",
        settings.device_id,
        settings.device_name,
        settings.relay_url,
    )
    ha_client = HAClient(
        settings.ha_url, settings.supervisor_token, timeout_s=settings.ha_timeout_s
    )
    bridge = RelayBridge(settings, ha_client)
    try:
        asyncio.run(bridge.run_forever())
    except FatalBridgeError as exc:
        logger.error("relay rejected the bridge: %s", exc)
        raise SystemExit(3) from exc
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
