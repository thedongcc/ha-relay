# Changelog

## 0.3.1

- More robust automatic reconnect: a half-open/dead connection is detected by
  a heartbeat receive timeout (default 60s, configurable with
  `HEARTBEAT_TIMEOUT_S`), then the bridge closes and reconnects with
  exponential backoff.
- Handshake rejections (for example while the relay server is being upgraded
  or temporarily returns `hello_error`) no longer stop the add-on process;
  the bridge logs the error and keeps retrying in the background.
- Enabled the Home Assistant Supervisor `watchdog` so the add-on is restarted
  automatically if its process ever stops unexpectedly.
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
