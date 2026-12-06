# Network Plus

[![GitHub Stars](https://img.shields.io/github/stars/fbnmtz/network-plus?style=flat-square&logo=github&color=f5c400)](https://github.com/fbnmtz/network-plus/stargazers)
[![CodeFactor](https://www.codefactor.io/repository/github/fbnmtz/network-plus/badge?style=flat-square)](https://www.codefactor.io/repository/github/fbnmtz/network-plus)
[![License: MIT](https://img.shields.io/github/license/fbnmtz/network-plus?style=flat-square&color=2ea44f)](LICENSE)
[![Version](https://img.shields.io/badge/version-1.3.0-blue?style=flat-square)](manifest.json)
[![Omarchy](https://img.shields.io/badge/Omarchy-4.5%20%2F%204.6%2B%20(Qt%206.12)-f5c400?style=flat-square)](https://omarchy.org)
[![Last Commit](https://img.shields.io/github/last-commit/fbnmtz/network-plus?style=flat-square)](https://github.com/fbnmtz/network-plus/commits/main)

![Network Plus — main panel, settings, and connection quality](preview.png)

Network Plus is an enhanced network bar widget and diagnostic suite built from Omarchy's `omarchy.network` plugin. Monitor live throughput and latency across active interfaces (Wi-Fi, Ethernet, VPN, Tailscale), manage Wi-Fi networks and bands, switch DNS providers with saved Custom DNS profiles, configure DHCP or static IP per interface, run visual speed tests with detailed history, and opt in to embedded **Connection Quality (Nexthop)** and hop-by-hop **Traceroute (Pathwatch)** diagnostics — all inside a single keyboard-driven Omarchy panel.

- **Plugin ID:** `fbnmtz.network-plus` (`1.3.0`)
- **Kinds:** `bar-widget` (network panel) and `service` (opt-in background daemon supervisor)
- **Cloned from:** `omarchy.network`
- **State & config:**
  - Plugin settings: `$XDG_STATE_HOME/omarchy/network-plus/config.json` (defaults to `~/.local/state/omarchy/network-plus/config.json`)
  - Speed test history: `$XDG_STATE_HOME/omarchy/network-plus-speedtest.json`
  - Hidden Wi-Fi SSIDs: `$XDG_STATE_HOME/omarchy/network-plus/hidden-ssids.json`
  - Isolated Nexthop state: `$XDG_STATE_HOME/omarchy/network-plus/`
  - Isolated Traceroute state & config: `$XDG_STATE_HOME/omarchy/network-plus/traceroute/` and `$XDG_CONFIG_HOME/omarchy/network-plus/traceroute/`

## Screenshots

| Main panel | Quality (Nexthop) |
| --- | --- |
| ![Main panel](screenshots/main.png) | ![Quality / Nexthop](screenshots/nexthop.png) |

| Traceroute | Speed test |
| --- | --- |
| ![Traceroute](screenshots/traceroute.png) | ![Speed test](screenshots/speedtest.png) |

### Settings views

| Visible information | Network |
| --- | --- |
| ![Settings — Visible information](screenshots/settings.png) | ![Settings — Network](screenshots/settings-network.png) |

| Custom DNS | Vendor › Speed Test |
| --- | --- |
| ![Settings — Custom DNS](screenshots/settings-custom-dns.png) | ![Settings — Vendor Speed Test](screenshots/settings-vendor-speedtest.png) |

| Vendor › Quality | Vendor › Traceroute |
| --- | --- |
| ![Settings — Vendor Quality](screenshots/settings-vendor-quality.png) | ![Settings — Vendor Traceroute](screenshots/settings-vendor-traceroute.png) |

## Requirements

- Omarchy **4.5 / 4.6+ (Qt 6.12)** with the Quickshell-based Quattro shell (`omarchy-shell`) and Hyprland.
- Standard Omarchy network helpers on `PATH`: `omarchy-network-status`, `omarchy-network-wifi`, `omarchy-network-band`, `omarchy-network-captive-portal`, `omarchy-network-speedtest`, `omarchy-dns`.
- Base system tools: `bash`, `jq`, `ip`, `nmcli` / NetworkManager.
- Optional tools for extended diagnostics:
  - `curl` — opt-in egress IP lookup and speed test metadata
  - `python3` — ASN prefix parsing, embedded Nexthop quality daemon, and embedded Traceroute daemon
  - `ping` and `tracepath` — Traceroute basic hop-by-hop tracing (Tier 0)
  - `trip` ([Trippy](https://trippy.cli.rs)) — optional Tier 1 per-hop packet loss and TCP tracing in Traceroute
  - `tailscale` — Tailscale interface connection-state detection
  - `wl-copy` — one-click copy to clipboard for IP, MAC, gateway, DNS, and reports

## Install

From the public Git repository:

```bash
omarchy plugin add https://github.com/fbnmtz/network-plus --enable
```

Or manually:

```bash
git clone https://github.com/fbnmtz/network-plus ~/.config/omarchy/plugins/fbnmtz.network-plus
omarchy-shell shell rescanPlugins
omarchy plugin enable fbnmtz.network-plus --section right
```

Validate the plugin folder at any time:

```bash
omarchy plugin validate ~/.config/omarchy/plugins/fbnmtz.network-plus
```

## Structure

- [`manifest.json`](manifest.json) — plugin metadata and entry points (`qml/Panel.qml`, `qml/Service.qml`)
- `qml/` — plugin UI and background service components:
  - [`qml/Panel.qml`](qml/Panel.qml) — main bar widget, popup panel, Wi-Fi/DNS/interface actions, and sub-view loaders
  - [`qml/Service.qml`](qml/Service.qml) — background service supervising opt-in Nexthop and Traceroute daemons
  - [`qml/SettingsView.qml`](qml/SettingsView.qml) — embedded Settings screen (`Visible information`, `Network`, `Custom DNS`, and `Vendor`)
  - [`qml/TracerouteSettingsTab.qml`](qml/TracerouteSettingsTab.qml) — Traceroute settings tab (`Paths`, `Probing`, `Thresholds`, `Display`, `Export`)
- `model/` — pure JavaScript data models, formatting, and config normalization:
  - [`model/Model.js`](model/Model.js) — network status, Wi-Fi sorting, band labels, and throughput/ping formatters
  - [`model/TracerouteConfig.js`](model/TracerouteConfig.js) — Traceroute config normalization, daemon-compatible target IDs, and host validation
- `scripts/` — local shell helpers invoked via `Process` (no inline bash inside QML): status, interfaces, DNS, egress IP, speed test, DHCP/static IP, clipboard, state writes, and Nexthop helpers
- `vendor/` — integrated third-party and modular UI packages:
  - `vendor/speedtest/` — [`NetworkSpeedTestOverlay.qml`](vendor/speedtest/NetworkSpeedTestOverlay.qml) speed test gauges, history, and detailed report view
  - `vendor/nexthop/` — vendored Nexthop daemon and embedded [`NexthopView.qml`](vendor/nexthop/NexthopView.qml) (MIT, Extreme Labs / x3me)
  - `vendor/traceroute/` — vendored Pathwatch daemon (`daemon/pathwatchd.py`), service, tests, and embedded [`TracerouteView.qml`](vendor/traceroute/TracerouteView.qml) (Unlicense, CokeandRice)
- `i18n/` — live translation catalogs (`en.json`, `pt-BR.json`)
- [`CREDITS.md`](CREDITS.md) — licensing and attribution for vendored components

## Bar widget & main panel (`fbnmtz.network-plus`)

- **Bar indicator:** shows live connection state (Wi-Fi signal strength, Ethernet, limited/portal warning, or disconnected) and opens the popup panel on click.
- **Header actions:** Wi-Fi QR code (`omarchy.wifiqr`), **Speed Test** overlay, **Connection Quality** (embedded Nexthop), **Traceroute** (embedded Pathwatch), **Settings**, and the Wi-Fi radio toggle switch.
- **Interface selector:** switches details cleanly across active (`UP`) interfaces (`Wi-Fi`, `Ethernet`, `VPN`, `Tailscale`), filtering out inactive interfaces automatically.
- **Connection details:** live ping, packet loss, receive/send throughput, total downloaded/uploaded bytes, IP address/netmask, gateway, interface name, MAC address, active DNS servers (DNS 1/2), and opt-in egress IP — every value supports click-to-copy.
- **Wi-Fi band & networks:** automatic or pinned band selection (`2.4 GHz` / `5 GHz` / `6 GHz`), scan/connect/disconnect/forget, passphrase prompt, hidden SSID support, collapsible hidden-networks list, and captive-portal sign-in banner.
- **DNS provider bar:** one-click switching between `DHCP`, `Cloudflare`, `Google` (or `AliDNS` in CN region), and `Custom`. Selecting **Custom** reveals a dropdown of saved profiles from **Settings → Custom DNS** alongside the manual IPv4 input field.
- **Keyboard navigation:** full `j`/`k`/`h`/`l`/arrows, `Enter`/`Space`, `Tab`, `r` (refresh), `w` (toggle Wi-Fi), and `Esc` (step back from any embedded sub-view or close panel).

### IPC commands

```bash
omarchy-shell fbnmtz.network-plus open
omarchy-shell fbnmtz.network-plus close
omarchy-shell fbnmtz.network-plus toggle
omarchy-shell fbnmtz.network-plus toggleNetwork
omarchy-shell fbnmtz.network-plus showMain
omarchy-shell fbnmtz.network-plus showQuality
omarchy-shell fbnmtz.network-plus showTraceroute
omarchy-shell fbnmtz.network-plus showSettings visibility ""
omarchy-shell fbnmtz.network-plus showSettings customdns ""
omarchy-shell fbnmtz.network-plus showSettings vendor traceroute
omarchy-shell fbnmtz.network-plus showQr
omarchy-shell fbnmtz.network-plus speedTest
omarchy-shell fbnmtz.network-plus closeSpeedTest
omarchy-shell fbnmtz.network-plus openCaptivePortal
omarchy-shell fbnmtz.network-plus checkConnectivity
```

## Settings panel (`qml/SettingsView.qml`)

Click the gear icon (**Settings**) to open the embedded settings screen with consistent **Back** / `Esc` navigation, icon tabs, and grouped surface cards:

| Tab | What you configure |
| --- | --- |
| **Visible information** | Toggle individual main-panel rows grouped into **Metrics & Transfer** (`Ping / Packet Loss`, `Receiving / Sending`, `Downloaded / Uploaded`) and **Connection Details** (`IP / Netmask`, `Gateway`, `Interface / MAC`, `DNS`, `Egress IP`). |
| **Network** | Opt-in **Public IP lookup** (with manual fetch action), target **interface selector**, and **Automatic (DHCP)** vs **Manual static IP** (`IP address`, `CIDR prefix`, `Gateway`, optional `DNS`) with subnet validation and an explicit confirmation card before applying via `nmcli`. |
| **Custom DNS** | Create, edit, and remove up to 20 named custom DNS profiles (**Name**, **DNS 1**, optional **DNS 2**). Saved profiles appear in a dropdown whenever **Custom** is chosen in the main panel's DNS section. |
| **Vendor** | Mirrors the `vendor/` directory with three sub-tabs: **Speed Test** (opt-in public IP / provider / ASN metadata collection and history toggle with clear prompt), **Quality** (Nexthop opt-in daemon, automatic speed checks, outage notifications, update checks), and **Traceroute** (opt-in daemon toggle pinned at top + compact sub-tabs: `Paths`, `Probing`, `Thresholds`, `Display`, and `Export`). |

## Vendored modules (`vendor/`)

### Speed Test (`vendor/speedtest/`)

Centered dual-gauge overlay powered by `omarchy-network-speedtest` with live download/upload needles, sample charts, persistent history, and a per-run detail screen showing server info, local/public IP, provider, ASN + IPv4 prefixes (best-effort), Wi-Fi standard/band, link speed comparison, copyable items, single-entry deletion, and clear history.

### Connection Quality (`vendor/nexthop/`)

Embedded inline inside the Network Plus panel with a **Back** header and 7 tabs (`Overview`, `Latency`, `Speed`, `Wi-Fi`, `Apps`, `Events`, `Settings`). **Disabled by default**; enable it from **Settings → Vendor → Quality** or directly from the Quality off-state card. All Nexthop daemon state is isolated under the plugin's own state directory so it never conflicts with a standalone Nexthop install.

### Traceroute (`vendor/traceroute/`)

Embedded hop-by-hop route diagnostics (vendored from Pathwatch) with a **Back** header, **Path List**, and **Path Detail** (interactive serpentine hop diagram, segment delta capsules, hop table, 60-cycle latency history, and event log). **Disabled by default**; enable it from **Settings → Vendor → Traceroute** or directly from the Traceroute off-state card.

- **Tier 0 (default):** uses `ping` and `tracepath` for endpoint RTT/loss and per-hop latency.
- **Tier 1 (automatic upgrade):** if `trip` (Trippy) is installed with `cap_net_raw+p`, upgrades automatically to measure confirmed per-hop packet loss and TCP path tracing.
- **Configuration & incident export:** managed in **Settings → Vendor → Traceroute** across five scroll-free sub-tabs (`Paths`, `Probing`, `Thresholds`, `Display`, `Export`) with debounced auto-save and one-click ISP incident JSON export.

## Configuration (`config.json`)

Settings are stored in `$XDG_STATE_HOME/omarchy/network-plus/config.json` with privacy-first defaults (external lookups and background daemons stay off until explicitly enabled):

```json
{
  "showPing": true,
  "showRates": true,
  "showTransfer": true,
  "showIp": true,
  "showNetmask": true,
  "showGateway": true,
  "showInterface": true,
  "showMac": true,
  "showDns": true,
  "showEgressIp": true,
  "egressFetchEnabled": false,
  "customDnsProfiles": [
    { "id": "dns-1", "name": "Quad9", "dns1": "9.9.9.9", "dns2": "149.112.112.112" }
  ],
  "speedtestPublicIp": false,
  "speedtestProvider": false,
  "speedtestAsn": false,
  "speedtestSaveHistory": true,
  "qualityMonitoringEnabled": false,
  "tracerouteMonitoringEnabled": false,
  "meteredCare": true,
  "contentSpeed": false,
  "notifyOutage": true,
  "updateCheck": false,
  "internetAnchor": "1.1.1.1",
  "probeIntervalMs": 500,
  "contentSpeedIntervalMin": 60,
  "peakEngine": "Auto",
  "planDownMbps": 0,
  "planUpMbps": 0,
  "historyDays": 7,
  "throughputWindowS": 3
}
```

## Privacy & External Services

- **Egress IP:** opt-in (disabled by default). When disabled, external lookup runs only on an explicit click (`Click to fetch`). Endpoints: `https://api.ipify.org` (fallback `https://ifconfig.me`).
- **Speed test metadata:** disabled by default. When opted in under **Settings → Vendor → Speed Test**, queries `https://ipinfo.io/json` (public IP/provider/location) and `https://api.bgpview.io` (ASN/IPv4 prefixes).
- **Quality monitoring (Nexthop):** disabled by default. Automatic content-speed tests and update checks are also off by default.
- **Traceroute monitoring (Pathwatch):** disabled by default. When enabled, probes only the configured targets locally via `ping`/`tracepath` (or `trip`).
- **System network changes:** DNS updates run locally via `omarchy-dns` and DHCP/static IP updates run locally via `nmcli` (may prompt for system authentication depending on polkit policy).
- **Qt 6.12 / UI safety:** all QML files use qualified `Commons.Color.*` imports, explicit `Text.PlainText` formatting on display text, and bounded script helpers under `scripts/`.

## Test & validate

```bash
# Validate plugin manifest and directory rules
omarchy plugin validate ~/.config/omarchy/plugins/fbnmtz.network-plus

# Lint QML files against Omarchy shell modules
/usr/lib/qt6/bin/qmllint -I "$OMARCHY_PATH/shell" \
  ~/.config/omarchy/plugins/fbnmtz.network-plus/qml/*.qml

# Run vendored Traceroute daemon and config contract tests (145 tests)
PYTHONDONTWRITEBYTECODE=1 \
  PATHWATCH_CONFIG_DIR=/tmp/pw-test-cfg \
  PATHWATCH_STATE_DIR=/tmp/pw-test-state \
  python3 -m unittest discover -s ~/.config/omarchy/plugins/fbnmtz.network-plus/vendor/traceroute/daemon/tests

# Reload plugins or restart the shell after edits
omarchy-shell shell rescanPlugins
omarchy-restart-shell
```

## Remove

```bash
omarchy plugin disable fbnmtz.network-plus
omarchy plugin remove fbnmtz.network-plus --yes
```

If installed manually:

```bash
rm -rf ~/.config/omarchy/plugins/fbnmtz.network-plus
```

## Origin, credits & license

Network Plus's own code is MIT licensed — see [`LICENSE`](LICENSE). Derived from Omarchy's `omarchy.network` plugin. Attribution and licenses for vendored components (**Nexthop** and **Pathwatch**) are documented in [`CREDITS.md`](CREDITS.md).
