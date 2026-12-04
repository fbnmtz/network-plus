# Network Plus

A network bar plugin for Omarchy, with connection status, Wi-Fi management, connection details, and speed test history.

![Preview](preview.png)

## Features

- Connection status (Wi-Fi/Ethernet/disconnected)
- Wi-Fi network list and management
- Connection details:
  - IP displayed as `address/prefix` (e.g., `192.168.0.18/24`)
  - Netmask in `x.x.x.x` format on IP hover
  - Gateway
  - Interface name
  - MAC address
  - Upload/download rates, transferred data, ping, and packet loss
- Speed test (download/upload) with measurement history (timestamp, speeds, server host/IP, connection)
- Wi-Fi band selection and DNS provider
- Internationalization support (`i18n/en.json`, `i18n/pt-BR.json`)

## Requirements

- Omarchy 4.5 / 4.6+ with `omarchy-shell`
- Omarchy network commands available on the system (`omarchy-network-status`, `omarchy-network-wifi`, `omarchy-network-band`, `omarchy-network-captive-portal`, `omarchy-network-speedtest`)
- `jq`, `ip`, `nmcli`/NetworkManager (already expected in an Omarchy environment)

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
- Use the panel to view details, connect/disconnect Wi-Fi, select band, and configure DNS.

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
- `Model.js` — data logic and formatting
- `i18n/` — translation catalogs
- `preview.png` — widget preview
- `LICENSE` — MIT license

## License

[MIT](LICENSE)
