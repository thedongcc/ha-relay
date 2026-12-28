"""Simulated HAOS bridge for local demos (no Home Assistant installation needed).

It speaks the same small WebSocket protocol as the real HAOS add-on and fakes
the state of a few entities. This file is a development tool only; real devices
should run ha_relay_bridge inside Home Assistant OS.

Example:
    python demo/sim_ha.py --device-id ha_demo_001 \
        --device-token demo-device-token-001 \
        --entities light.demo_kitchen switch.demo_plug sensor.demo_temperature
"""

from __future__ import annotations

import argparse
import asyncio
import contextlib
import json
import logging
from datetime import datetime, timezone
from typing import Any

from aiohttp import ClientError, ClientSession, WSMsgType

logger = logging.getLogger("ha_relay_demo.sim_ha")

PROTOCOL_VERSION = 1
SERVICE_ACTIONS = frozenset(
    {"light.turn_on", "light.turn_off", "switch.turn_on", "switch.turn_off"}
)
SUPPORTED_ACTIONS = SERVICE_ACTIONS | {"state.get"}


def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


class FatalSimError(Exception):
    """Authentication or protocol failure that reconnecting would not fix."""


class FakeHomeAssistant:
    """Tiny in-memory stand-in for the subset of HA state used by the demo."""

    def __init__(self, entities: list[str]) -> None:
        self.states: dict[str, dict[str, Any]] = {}
        timestamp = now_iso()
        for entity_id in entities:
            domain, object_id = entity_id.split(".", 1)
            attributes: dict[str, Any] = {"friendly_name": object_id.replace("_", " ").title()}
            if domain == "sensor":
                state = "23.5"
                attributes["unit_of_measurement"] = "°C"
                attributes["device_class"] = "temperature"
            elif domain in ("light", "switch"):
                state = "off"
            else:
                state = "unknown"
            self.states[entity_id] = {
                "entity_id": entity_id,
                "state": state,
                "attributes": attributes,
                "last_changed": timestamp,
                "last_updated": timestamp,
            }

    def snapshot(self, entity_id: str) -> dict[str, Any]:
        item = self.states[entity_id]
        return {
            "entity_id": item["entity_id"],
            "state": item["state"],
            "attributes": dict(item["attributes"]),
            "last_changed": item["last_changed"],
            "last_updated": item["last_updated"],
        }

    def execute(self, action: Any, entity_id: Any) -> dict[str, Any]:
        if not isinstance(action, str) or action not in SUPPORTED_ACTIONS:
            raise ValueError("action_not_allowed")
        if not isinstance(entity_id, str) or entity_id not in self.states:
            raise ValueError("entity_not_allowed")
        domain = entity_id.split(".", 1)[0]
        if action != "state.get" and action.split(".", 1)[0] != domain:
            raise ValueError("action_entity_mismatch")
        if action == "state.get":
            return self.snapshot(entity_id)

        item = self.states[entity_id]
        new_state = "on" if action.endswith(".turn_on") else "off"
        if item["state"] != new_state:
            item["state"] = new_state
            item["last_changed"] = now_iso()
        item["last_updated"] = now_iso()
        return self.snapshot(entity_id)


async def _handle_request(
    ws: Any,
    send_lock: asyncio.Lock,
    request: dict[str, Any],
    ha: FakeHomeAssistant,
) -> None:
    request_id = request.get("request_id")
    if not isinstance(request_id, str) or not request_id:
        return
    try:
        data = ha.execute(request.get("action"), request.get("entity_id"))
        response: dict[str, Any] = {
            "type": "response",
            "request_id": request_id,
            "ok": True,
            "data": data,
        }
    except ValueError as exc:
        code = str(exc)
        messages = {
            "action_not_allowed": "simulator: action is not allowed",
            "entity_not_allowed": "simulator: entity is not in the allowlist",
            "action_entity_mismatch": "simulator: action and entity domains differ",
        }
        response = {
            "type": "response",
            "request_id": request_id,
            "ok": False,
            "error": {"code": code, "message": messages.get(code, "simulator: bad request")},
        }
    async with send_lock:
        await ws.send_json(response)


async def run_device(args: argparse.Namespace) -> None:
    ha = FakeHomeAssistant(args.entities)
    hello = {
        "type": "hello",
        "protocol": PROTOCOL_VERSION,
        "device_id": args.device_id,
        "device_token": args.device_token,
        "allowed_entities": args.entities,
    }
    backoff = 1.0
    async with ClientSession() as session:
        while True:
            try:
                async with session.ws_connect(args.url, heartbeat=None, max_msg_size=64 * 1024) as ws:
                    await ws.send_json(hello)
                    try:
                        first = await ws.receive(timeout=10)
                    except asyncio.TimeoutError as exc:
                        raise ConnectionError("timed out waiting for hello_ok") from exc
                    if first.type != WSMsgType.TEXT:
                        raise FatalSimError("relay closed the bridge before hello_ok")
                    try:
                        first_data = json.loads(first.data)
                    except (TypeError, ValueError) as exc:
                        raise FatalSimError("relay sent a non-JSON handshake") from exc
                    if first_data.get("type") == "hello_error":
                        raise FatalSimError(
                            f"{first_data.get('error', {}).get('code', 'rejected')}: "
                            f"{first_data.get('error', {}).get('message', 'bridge rejected')}"
                        )
                    if first_data.get("type") != "hello_ok":
                        raise FatalSimError("relay sent an unexpected handshake response")
                    backoff = 1.0
                    interval = float(first_data.get("heartbeat_interval_s", 20.0))
                    send_lock = asyncio.Lock()
                    tasks: set[asyncio.Task[None]] = set()
                    logger.info(
                        "connected device_id=%s entities=%s heartbeat=%.1fs",
                        args.device_id,
                        ",".join(args.entities),
                        interval,
                    )
                    try:
                        while True:
                            try:
                                message = await ws.receive(timeout=interval)
                            except asyncio.TimeoutError:
                                async with send_lock:
                                    await ws.send_json({"type": "ping"})
                                continue
                            if message.type == WSMsgType.TEXT:
                                try:
                                    payload = json.loads(message.data)
                                except (TypeError, ValueError):
                                    continue
                                if payload.get("type") == "request":
                                    task = asyncio.create_task(
                                        _handle_request(ws, send_lock, payload, ha)
                                    )
                                    tasks.add(task)
                                    task.add_done_callback(tasks.discard)
                                elif payload.get("type") == "ping":
                                    async with send_lock:
                                        await ws.send_json({"type": "pong"})
                            elif message.type in (
                                WSMsgType.CLOSE,
                                WSMsgType.CLOSING,
                                WSMsgType.CLOSED,
                                WSMsgType.ERROR,
                            ):
                                break
                    finally:
                        for task in tasks:
                            task.cancel()
                        await asyncio.gather(*tasks, return_exceptions=True)
            except FatalSimError:
                raise
            except asyncio.CancelledError:
                raise
            except (ClientError, OSError, ConnectionError) as exc:
                logger.warning("relay connection error (%s): %s", type(exc).__name__, exc)
            logger.info("reconnecting in %.1fs", backoff)
            await asyncio.sleep(backoff)
            backoff = min(backoff * 2, 30.0)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--url",
        default="ws://127.0.0.1:8080/ws/bridge",
        help="relay bridge WebSocket URL",
    )
    parser.add_argument("--device-id", default="ha_demo_001")
    parser.add_argument("--device-token", default="demo-device-token-001")
    parser.add_argument(
        "--entities",
        nargs="+",
        default=["light.demo_kitchen", "switch.demo_plug", "sensor.demo_temperature"],
        help="entity ids this simulated device is allowed to expose",
    )
    return parser.parse_args()


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    args = parse_args()
    try:
        with contextlib.suppress(KeyboardInterrupt):
            asyncio.run(run_device(args))
    except FatalSimError as exc:
        logger.error("relay rejected the simulator: %s", exc)
        raise SystemExit(3) from exc


if __name__ == "__main__":
    main()
