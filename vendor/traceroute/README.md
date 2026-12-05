# Pathwatch

A little Omarchy bar plugin that keeps an eye on the network route to a few places you pick — your router, a DNS server, a game server, whatever — and shows how each one is doing, hop by hop.

Most of the time it's a small green dot. When a path gets slow or starts losing packets, the dot turns amber or red, and clicking it shows which hop is acting up.

<p align="center">
  <img src="docs/screenshots/list.png" alt="The Pathwatch panel: a VPN path marked critical and a game server marked degraded at the top, healthy paths below" width="620">
</p>

<p align="center">
  <img src="docs/screenshots/detail.png" alt="Path detail: the verdict 'Hop 8 · probe loss 12%', a hop-by-hop route diagram with latency per leg, and the hop table" width="420">
  &nbsp;
  <img src="docs/screenshots/history.png" alt="A degraded path with its route diagram, hop table, 60-minute history and events" width="420">
</p>

<sub>Screenshots use made-up demo data.</sub>

## What it does

- **One small icon in the bar.** Green circle when everything's fine, amber diamond or red square when a path isn't, with a count of how many.
- **A route diagram when you click.** Each hop gets a readable name where it has one ("ISP site03"), the latency each leg adds, and a "Show hop" link that jumps to whichever one looks wrong.
- **An hour of history** per path, plus a short event log.
- **Settings in the panel.** Add, edit or turn off paths, adjust thresholds, and export a small report if you ever want to show your ISP what you saw.
- Follows your Omarchy theme and text size, and switches to a compact layout on narrow screens.

It's careful about false alarms: loss at a router only counts if the destination sees it too (lots of routers just ignore probes), TCP services like HTTPS or a VPN are checked by connecting to them rather than pinging, and a bad reading has to show up twice before anything turns red.

## Install

```
omarchy plugin add https://github.com/cokeandrice/pathwatch --enable
```

That's it. Everything it needs comes with a stock Omarchy install.

Out of the box it watches your router, Cloudflare (1.1.1.1), Google DNS (8.8.8.8) and Quad9 (9.9.9.9). Change or remove them in Settings.

### Requirements

- **Python 3** (standard library only) for the background daemon
- **iputils** (`ping`, `tracepath`), **iproute2** (`ip`, to find your router), **glibc** (`getent`, for router names) and **coreutils**
- Optional: **[Trippy](https://github.com/fujiapple852/trippy)** 0.13 for per-hop packet loss (see below)
- Optional: **wl-clipboard** (`wl-copy`) for the Copy button and **xdg-utils** (`xdg-open`) for "Open config.json"

**Optional:** if you install [Trippy](https://github.com/fujiapple852/trippy), Pathwatch notices and switches to it for per-hop packet loss. Trippy needs permission to send raw probes, which you grant once yourself:

```
sudo setcap cap_net_raw+p "$(command -v trip)"
```

Pathwatch never runs that for you. If Trippy isn't set up, the panel's engine chip explains what's missing.

## Remove

```
omarchy plugin remove cokeandrice.pathwatch
```

The daemon stops with the plugin. Pathwatch leaves your other settings alone; it only writes its own files, which you can delete afterwards if you don't plan to reinstall:

```
rm -rf ~/.config/omarchy/pathwatch ~/.local/state/omarchy/pathwatch
```

If you granted Trippy raw-probe permission just for this, you can take it back with `sudo setcap -r "$(command -v trip)"`.

## Using it

Click the icon to open the panel:

- **Paths** — up to 10 paths, problems listed first, each with a tiny route strip, endpoint latency and loss (or handshake time and failed connections for TCP paths). Click a path, or use ↑/↓ and Enter, to open it. `,` opens Settings and Tab moves between controls.
- **Path detail** — the headline numbers, the verdict, the route diagram, a hop table, the history chart (hover it or use ←/→ to read single samples) and recent events. The Path · Hops · History · Events buttons jump between sections.
- **Settings** — paths, probe interval, thresholds, and which numbers the list shows. Changes save as you make them and take effect within a few seconds.

<img src="docs/screenshots/compact.png" alt="The compact layout on a narrow panel" width="300" align="right">

On narrow panels the list stacks each path's numbers under its name and the route diagram becomes a vertical line.

Colours come from a colour-blind-safe palette and always come with a shape or a word, so nothing depends on telling colours apart.
<br clear="right">

## How it works

- A small Python daemon (standard library only, `daemon/pathwatchd.py`) probes each path once a minute and writes its results to `~/.local/state/omarchy/pathwatch/state.json`. The bar icon and the panel just read that file.
- Without Trippy, it traces each route with `tracepath` and pings the endpoint. That gives per-hop latency and endpoint loss, but not loss at each hop.
- Paths set to TCP also get a connection check on the port you choose, so a service that ignores pings still reports in.
- With Trippy, each trace includes per-hop loss and latency. If Trippy fails on a path, that path falls back to the basic tracer and the panel says why.
- Nothing is sent anywhere except the probes themselves, to the destinations in your Settings. No accounts, no telemetry.

Your settings live in `~/.config/omarchy/pathwatch/config.json`, but you shouldn't need to edit it by hand.

## Hacking on it

Clone into `~/.config/omarchy/plugins/cokeandrice.pathwatch`, then:

```
omarchy plugin validate ~/.config/omarchy/plugins/cokeandrice.pathwatch
omarchy-shell shell rescanPlugins
```

Tests: `python3 -m unittest discover -s daemon/tests -p 'test_*.py'` and `node tests/pwlabels_test.js`.

To try fake states, drop a `fake.json` in `~/.local/state/omarchy/pathwatch/`; its top-level fields replace the daemon's snapshot on the next cycle (for example `{"bar_state": "crit"}` turns the icon red, and `"source": "demo"` labels the tooltip as demo data). Delete it to go back to real data.

## License

Public domain ([Unlicense](LICENSE)). Do whatever you like with it. Trippy is a separate, optional program with its own Apache-2.0 license and isn't included here.
