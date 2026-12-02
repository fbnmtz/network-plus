# Network Plus

A network bar plugin for Omarchy, with connection status, Wi-Fi management, and network details.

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
- Wi-Fi band selection and DNS provider
- Internationalization support (`i18n/en.json`, `i18n/pt-BR.json`)

## Requirements

- Omarchy 4.5 / 4.6+ with `omarchy-shell`
- Omarchy network commands available on the system (`omarchy-network-status`, `omarchy-network-wifi`, `omarchy-network-band`, etc.)
- `jq`, `ip`, `nmcli`/NetworkManager (dependencies already expected in an Omarchy environment)

## Installation

From a public Git repository:

```bash
omarchy plugin add <GIT_REPOSITORY_URL> --enable
```

Or manually, by cloning into the plugins directory:

```bash
git clone <GIT_REPOSITORY_URL> ~/.config/omarchy/plugins/fbnmtz.network-plus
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

## Omarchy Marketplace Publishing

Checklist for publishing/submission:

- [ ] **Public** GitHub repository
- [ ] Valid `manifest.json` at the repository root (with `schemaVersion`, `id`, `name`, `version`, `author`, `description`, `kinds`, `entryPoints`)
- [ ] Root `README.md` with installation, usage, dependencies, and removal instructions
- [ ] Root `LICENSE`
- [ ] Unique ID outside the reserved `omarchy.*` namespace
- [ ] Optional root preview (`preview.png`, `.jpg`, `.jpeg`, `.webp`, or `.avif`)
- [ ] Safe installation and removal (no destructive/unsafe install scripts)
- [ ] Local validation:

```bash
omarchy plugin validate .
```

References:

- [Build & Publish - Omarchy Plugins](https://plugins.omarchy.org/publish.html)
- [Submission guide](https://github.com/omacom/omarchy-plugin-marketplace/blob/main/SUBMISSION.md)
- [Security baseline](https://github.com/omacom/omarchy-plugin-marketplace/blob/main/SECURITY.md#automated-security-baseline)

## Structure

- `manifest.json` — plugin metadata
- `Panel.qml` — bar widget/panel
- `Model.js` — data logic and formatting
- `i18n/` — translation catalogs
- `preview.png` — widget preview
- `LICENSE` — MIT license

## License

[MIT](LICENSE)
