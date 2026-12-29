"""HAOS add-on entry point: python -u -m ha_relay_bridge."""

from __future__ import annotations

import asyncio
import logging
import os

from .ingress import IngressServer
from .runtime import BridgeRuntime


def main() -> None:
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(name)s %(message)s",
    )
    logger = logging.getLogger("ha_relay_bridge")
    options_path = os.environ.get("RELAY_OPTIONS_FILE", "/data/options.json")
    runtime = BridgeRuntime(options_path, os.environ)

    try:
        ingress_port = int(os.environ.get("RELAY_INGRESS_PORT", "8099"))
    except ValueError:
        logger.warning("invalid RELAY_INGRESS_PORT; ingress panel disabled")
        ingress_port = 0
    ingress = None
    if ingress_port > 0:
        try:
            ingress = IngressServer(runtime, host="0.0.0.0", port=ingress_port)
            ingress.start()
            logger.info("ingress panel listening on port %s", ingress.port)
        except OSError as exc:
            logger.warning(
                "could not start ingress panel on port %s: %s", ingress_port, exc
            )
            ingress = None

    try:
        asyncio.run(runtime.run_forever())
    except KeyboardInterrupt:
        pass
    finally:
        if ingress is not None:
            ingress.stop()


if __name__ == "__main__":
    main()
