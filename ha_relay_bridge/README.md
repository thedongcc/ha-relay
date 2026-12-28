# HA Relay Bridge

Home Assistant app (add-on) that keeps one outbound WebSocket to your own
HA Relay server. It lets the Android app control **only** the light and switch
entities you list in the app configuration. No port forwarding, public Home
Assistant URL or long-lived Home Assistant token is required.

## Install

1. In Home Assistant open **Settings → Apps → App store** (older versions:
   **Settings → Add-ons → Add-on store**).
2. Open the top-right menu → **Repositories**, add
   `https://github.com/thedongcc/ha-relay`, then close and refresh the store.
3. Find **HA Relay Bridge** and choose **Install**.
4. Open its **Configuration** tab and set:

   | Option | Example | Notes |
   |---|---|---|
   | `relay_url` | `wss://relay.example.com/ws/bridge` | Use `wss://` for a real server |
   | `device_id` | `ha_demo_001` | Unique id registered on the relay |
   | `device_token` | *(secret)* | Device token from the relay bootstrap/DB, not an app user token |
   | `allowed_entities` | `light.kitchen`, `switch.plug` | Exact Home Assistant entity IDs allowed for this device |

5. Start the app and check its log for `connected to relay`.

The relay only accepts allow-listed actions on these entities. The app asks
Home Assistant to call the local Supervisor API; you do not need to create a
Home Assistant long-lived access token.

## Updates

The store checks this repository for a newer `version` in `config.yaml`. When
a new release is published, **Update** becomes available on the app page.
The images are built by GitHub Actions and published to
[GitHub Container Registry](https://github.com/thedongcc/ha-relay/pkgs/container/ha-relay-bridge);
Home Assistant pulls the matching version.

For maintainers, the release sequence is:

1. Change the code.
2. Increase `version` in `config.yaml`, for example from `0.2.0` to `0.2.1`.
3. Update `CHANGELOG.md` and push to `main`.
4. Wait for the **Build HA Relay Bridge** GitHub Actions run to finish.
5. In Home Assistant, refresh the app store / choose **Check for updates**;
   the installed app page then shows **Update**.

## Troubleshooting

- `invalid bridge configuration`: check `device_id`, `device_token` and
  `allowed_entities` in the Configuration tab.
- `relay rejected the bridge`: the device token, device id or allowed entity
  list does not match the relay database.
- The app reconnects automatically with exponential backoff (1–30 seconds).

Source and server deployment: <https://github.com/thedongcc/ha-relay>
