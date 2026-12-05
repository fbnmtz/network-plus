# Network Plus

A network bar plugin for Omarchy, with connection status, Wi-Fi management, per-interface details, and speed test reports.

![Preview](preview.png)

## Screenshots

| Main panel | Quality (Nexthop) |
| --- | --- |
| ![Main panel](screenshots/main.png) | ![Quality / Nexthop](screenshots/nexthop.png) |

| Speed test | Settings |
| --- | --- |
| ![Speed test](screenshots/speedtest.png) | ![Settings](screenshots/settings.png) |

## Features

- **Connection status**: Wi-Fi, Ethernet, VPN/Tailscale, or disconnected, with upload/download rates in the bar.
- **Wi-Fi management**: scan/connect/disconnect, hidden SSID support, hide/unhide networks (collapsed hidden section), band selection, and captive portal helper.
- **Interface selector**: view details by active (UP) interface (Wi-Fi/Ethernet/VPN/Tailscale), with inactive interfaces filtered out (including Tailscale connection-state detection).
- **Connection details**: IP, netmask, gateway, interface, MAC, transfer counters, ping, packet loss, DNS servers (DNS 1/2, IPv4), and current egress IP.
- **Speed test reports**: download/upload test via `omarchy-network-speedtest`, with history and detail view including:
  - Local/public IP, server, connection/interface
  - Provider and ASN separated, with associated ASN IPv4 prefixes (best-effort)
  - Ping, packet loss, duration, peak/avg, sample charts
  - Wi-Fi signal, standard/band, link speed vs obtained speed
  - Copyable report items, individual report deletion, and clear history
- **DNS provider**: switch DNS provider from the panel (DHCP/Cloudflare/Google/AliDNS/Custom), with inline custom DNS input (validated IPv4) applied via `omarchy-dns`.
- **Quality monitoring (embedded Nexthop)**: optional quality screen inside the panel (Overview/Latency/Speed/Wi-Fi/Apps/Events/Settings tabs) powered by vendored Nexthop. Disabled by default; enable it in plugin Settings > Quality or from the Quality screen.
- **Settings panel**: configure visible fields, public IP lookup (opt-in), speed test privacy/collection options, network mode per selected interface (Automatic DHCP / Manual static IP), and Nexthop/quality monitoring options.
- **Scripted actions**: panel actions run through local `scripts/` helpers (with timeout/output limits); no inline shell commands in QML/JS.
- **Internationalization**: `i18n/en.json`, `i18n/pt-BR.json`.

## Requirements

- Omarchy 4.5 / 4.6+ with `omarchy-shell`
- Omarchy network commands available on the system (`omarchy-network-status`, `omarchy-network-wifi`, `omarchy-network-band`, `omarchy-network-captive-portal`, `omarchy-network-speedtest`)
- `jq`, `ip`, `nmcli`/NetworkManager (already expected in an Omarchy environment)
- Optional for full functionality: `curl` (egress IP / speed test metadata), `python3` (ASN prefix parsing / embedded Nexthop quality monitoring), `tailscale` (Tailscale connection detection), `wl-copy` (copy actions)

## Privacy / External Services

- **Egress IP**: public IP lookup is opt-in (disabled by default).
  - When **enabled** in Settings, the panel fetches the public IP automatically (on config load/enable, panel open, and interface changes; throttled).
  - When **disabled**, the panel only fetches on an explicit user click on the public IP field ("Fetch now").
  - Lookup endpoints: `https://api.ipify.org` (fallback `https://ifconfig.me`).
- **Speed test metadata**: speed test external lookups are configurable in Settings (privacy-first defaults: disabled). When enabled, the test may query `https://ipinfo.io/json` for public IP/provider/location metadata and `https://api.bgpview.io` for ASN/prefix lookup.
- **Speed test history**: local history saving is configurable in Settings; when disabling history saving, the UI offers to clear existing history.
- **Quality monitoring (embedded Nexthop)**: disabled by default. When enabled by the user, a local daemon collects network quality/latency measurements. Automatic content-speed checks and update checks are also off by default and can be enabled separately in plugin Settings > Quality / the Quality screen. Embedded Nexthop state/config is stored under the plugin's own state directory (isolated from a standalone Nexthop installation).
- DNS changes are applied locally through `omarchy-dns` (system configuration; custom DNS may prompt for authentication via the system flow).
- Static IP changes are applied locally via `nmcli` for the selected interface (may prompt for authentication depending on system policy).

## Installation

From a public Git repository:

```bash
omarchy plugin add https://github.com/fbnmtz/network-plus --enable
```

Or manually, by cloning into the plugins directory:

```bash
git clone https://github.com/fbnmtz/network-plus ~/.config/omarchy/plugins/fbnmtz.network-plus
omarchy plugin enable fbnmtz.network-plus
```

## Usage

- Add the **Network Plus** widget to the bar through Omarchy.
- Click the icon to open the network panel.
- Use the panel to view details, connect/disconnect Wi-Fi, select band, configure DNS, and run speed tests.
- Use the **Quality** button (before Settings) to open the embedded Nexthop quality screen; use **Back** to return to the main panel.
- Enable quality monitoring in **Settings > Quality** (or from the Quality screen) if you want Nexthop measurements to run.

## Removal

```bash
omarchy plugin disable fbnmtz.network-plus
omarchy plugin remove fbnmtz.network-plus --yes
```

If installed manually, also remove the directory:

```bash
rm -rf ~/.config/omarchy/plugins/fbnmtz.network-plus
```

## Structure

- `manifest.json` — plugin metadata
- `Panel.qml` — bar widget/panel
- `Service.qml` — optional background service (starts vendored Nexthop daemon only when quality monitoring is enabled)
- `NetworkSpeedTestOverlay.qml` — speed test overlay, history, and report detail view
- `Model.js` — data logic and formatting
- `scripts/` — shell helpers used by the panel (status, DNS, egress IP, speed test, config/network mode, clipboard, Nexthop helpers)
- `vendor/nexthop/` — vendored Nexthop daemon/UI components (MIT, Extreme Labs / x3me)
- `i18n/` — translation catalogs
- `preview.png` — widget preview
- `LICENSE` — MIT license
- `CREDITS.md` — attribution for vendored components

## Credits

See [CREDITS.md](CREDITS.md).

## License

[MIT](LICENSE)
