# Changelog

## 0.5.0

- Added optional `params` forwarding for richer entity controls:
  - `light.turn_on` accepts a validated `brightness` integer (1–255), for
    dimming lights from the Android app;
  - `number.set_value` / `input_number.set_value` accept `value`;
  - `select.select_option` / `input_select.select_option` accept `option`.
- Unknown, missing, mismatched or out-of-range parameters are rejected before
  calling Home Assistant; existing parameterless actions keep working.
- Requires relay server 2.2.0 or newer for the new command body fields.

## 0.4.0

- Added a built-in management panel shown in the Home Assistant sidebar via
  ingress (`ingress: true`, `ingress_port: 8099`, `panel_admin: true`,
  `panel_title: "HA Relay"`). The panel shows relay connection status and
  allows editing relay address, device name and permissions; saving updates
  the add-on options, persists them through Supervisor when available and
  reloads the relay connection without restarting the add-on.
- New permission options in `config.yaml`:
  - `read_only` (bool, default `false`): block all service calls, allow only
    status/entity reads.
  - `allowed_domains` (optional comma-separated string): when set, only
    entities/actions in these domains are exposed or allowed (empty = all).
- Added `hassio_api: true` so the panel can persist option changes through the
  Supervisor API.
- Added runtime supervisor (`runtime.py`), ingress HTTP server (`ingress.py`)
  and self-contained sidebar panel (`panel.html`).

## 0.3.2

- Fixed an invalid `watchdog: true` entry in `config.yaml`. In Home Assistant
  add-on configuration `watchdog` must be a URL string, and the boolean value
  caused the Supervisor to reject the whole repository so the add-on could no
  longer be found or updated. The key has been removed.

## 0.3.1

- More robust automatic reconnect: a half-open/dead connection is detected by
  a heartbeat receive timeout (default 60s, configurable with
  `HEARTBEAT_TIMEOUT_S`), then the bridge closes and reconnects with
  exponential backoff.
- Handshake rejections (for example while the relay server is being upgraded
  or temporarily returns `hello_error`) no longer stop the add-on process;
  the bridge logs the error and keeps retrying in the background.
- Heartbeat send failures are now handled cleanly instead of leaving a dead
  connection open.

## 0.3.0

- Simplified configuration to just `relay_url` and optional `device_name`.
  Bare `IP:port` / domain addresses are accepted and plain `ws://` is allowed
  (no forced TLS).
- Removed `device_id`, `device_token` and `allowed_entities` options. A stable
  device id is generated once and stored in `/data/device_id`; the device
  registers itself on the relay when it connects.
- Removed the light/switch allowlist. The bridge now serves `states.list`
  (all Home Assistant entities with compact attributes), `state.get`, and any
  `<domain>.<service>` call on any entity.
- Protocol version 2 between the add-on and the relay.

## 0.2.0

- First public release.
- Connect outbound to the HA Relay server over WSS and execute only the
  explicitly allowed light and switch entities.
- Support concurrent commands, heartbeats and exponential reconnect.
- Publish pre-built `amd64` and `aarch64` images to GitHub Container Registry
  so Home Assistant can offer in-place updates.

## 0.1.0

- Internal demo version.
