# HA Relay Bridge

Home Assistant app (add-on) that keeps one outbound WebSocket to your own
HA Relay server. The Android app can then read every entity from your Home
Assistant and call services (for example turn lights, switches and fans on or
off). No port forwarding, public Home Assistant URL or long-lived Home
Assistant token is required.

## Install

1. In Home Assistant open **Settings → Apps → App store** (older versions:
   **Settings → Add-ons → Add-on store**).
2. Open the top-right menu → **Repositories**, add
   `https://github.com/thedongcc/ha-relay`, then close and refresh the store.
3. Find **HA Relay Bridge** and choose **Install**.
4. Open its **Configuration** tab and fill in only:

   | Option | Example | Notes |
   |---|---|---|
   | `relay_url` | `192.168.1.10:8080` | Relay server address. A bare `IP:port` or domain defaults to `ws://…/ws/bridge`; `http(s)://` addresses map to `ws(s)://`. |
   | `device_name` | `Home Assistant` | Optional display name shown in the app and dashboard. |
   | `read_only` | `false` | When `true`, the app can only read entity states; all control actions are rejected. |
   | `allowed_domains` | *(empty)* | Optional comma-separated domain allowlist (for example `light,switch,sensor`). Empty means all domains are allowed; non-empty restricts both the synced entities and allowed actions to these domains. |

   That is all. There is no device token and no entity allowlist.
   On first start the add-on generates a stable device id such as
   `ha_1a2b3c4d`, stores it in `/data/device_id`, and registers itself on the
   relay automatically.
5. Start the app and check its log for `connected to relay`.

## Sidebar panel (ingress)

After starting the add-on, a **HA Relay** entry appears in the Home Assistant
sidebar (visible to administrators only, `panel_admin: true`). It shows the
relay connection status, device id, last error and permission mode, and lets
you edit `relay_url`, `device_name`, `read_only` and `allowed_domains`.
Saving applies the new options to `/data/options.json`, asks the Supervisor to
persist them (`http://supervisor/addons/self/options`) and immediately
reloads the relay connection with the new permissions; no add-on restart is
required. The panel talks to `http://supervisor/core/api` only for normal
bridge operations; the panel itself uses the add-on's local HTTP server on
port 8099 behind ingress.

The relay does not restrict actions to an allowlist any more: the logged-in
app user can call any `<domain>.<service>` action on any entity, and
`states.list` returns all entities (with a small set of useful attributes) to
the app. The add-on asks Home Assistant to call the local Supervisor API; you
do not need to create a Home Assistant long-lived access token.

## Updates

The store checks this repository for a newer `version` in `config.yaml`. When
a new release is published, **Update** becomes available on the app page.
The images are built by GitHub Actions and published to
[GitHub Container Registry](https://github.com/thedongcc/ha-relay/pkgs/container/ha-relay-bridge);
Home Assistant pulls the matching version.

For maintainers, the release sequence is:

1. Change the code.
2. Increase `version` in `config.yaml`, for example from `0.3.0` to `0.3.1`.
3. Update `CHANGELOG.md` and push to `main`.
4. Wait for the **Build HA Relay Bridge** GitHub Actions run to finish.
5. In Home Assistant, refresh the app store / choose **Check for updates**;
   the installed app page then shows **Update**.

## Troubleshooting

- `invalid bridge configuration`: `relay_url` is empty or malformed; enter the
  relay server address such as `192.168.1.10:8080`.
- `relay rejected the bridge`: the relay is not speaking protocol version 2
  (update the relay server) or the generated device id was rejected. The
  bridge logs the error and keeps retrying automatically with backoff.
- Auto reconnect: the bridge reconnects with exponential backoff (1–30
  seconds) after network drops, relay restarts, or heartbeat timeouts (no
  message from the relay for 60 seconds by default, configurable with
  `HEARTBEAT_TIMEOUT_S`). Handshake rejections also retry instead of exiting
  the process. You can additionally enable the add-on's **Watchdog** toggle
  on its page in Home Assistant (Supervisor setting, not `config.yaml`) if
  you want Supervisor to restart it on unexpected stops.

Local environment variables (for running outside HAOS): `RELAY_URL`,
`DEVICE_NAME`, `DEVICE_ID` (optional override; otherwise generated in
`RELAY_DATA_DIR`, default `/data`), `SUPERVISOR_TOKEN`, `HA_URL`,
`RELAY_OPTIONS_FILE`, `HA_TIMEOUT_S`, `RECONNECT_MIN_S`, `RECONNECT_MAX_S`,
`PING_INTERVAL_S`.

Source and server deployment: <https://github.com/thedongcc/ha-relay>
