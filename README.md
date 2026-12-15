# Proxima

A native macOS HTTP(S) debugging proxy in the spirit of Proxyman — built for testing apps on iOS simulators,
physical devices and the Mac itself. Swift, SwiftUI, SwiftNIO.

![Proxima in 20 seconds](docs/media/proxima-promo.gif)

▶︎ **[Watch with sound](docs/media/proxima-promo.mp4)** (20 s, voice-over and spatial music, best with headphones). Free, native and local: it only touches the apps, sites and domains you choose.

## Features

- **Decrypt HTTPS** for the domains you pick; everything else is tunnelled untouched.
- **Search everything** — URL, headers, request body or response body, with a scope picker.
- **Clean traffic view** — grouped by app, simulator/device and domain; filter by type (API, HTML, JS, CSS, Images…), errors only; start time and duration per request.
- **Map Local** — answer matching requests from inline JSON (with colour, validation and *Format JSON*) or a local file.
- **Delay & Throttle** — per domain, per app or per endpoint, plus network presets (Fast 4G, Slow 3G, Edge…).
- **Edit & Retry** — change a captured request and send it again, with formatted, foldable JSON.
- **Proxied Domains & Discovered** — see every other domain going through the proxy and add it with one click.
- **WebSockets** — every message, sent and received, with payload view (text, binary, ping/pong, close).
- **Simulators, devices and the Mac** — iOS Simulator, physical iPhone/iPad and Android phones (built-in setup guides with QR code).
- **Keyboard shortcuts** for everything (⌘/ shows the full list), and a menu bar item with launch at login.
- **MCP server** so AI assistants (Claude Code, Codex…) can read traffic and manage rules.
- **Local and private** — nothing leaves your Mac.

## Install

Apple Silicon Macs, macOS 14+.

```bash
brew install --cask jonathalimax/tap/proxima
```

Or download `Proxima-<version>.dmg` from the [latest release](https://github.com/jonathalimax/proxima/releases/latest), drag Proxima to Applications and run once:

```bash
xattr -dr com.apple.quarantine /Applications/Proxima.app
```

Proxima is not notarized by Apple (the Homebrew cask does this step for you), so macOS blocks the first launch without it.

## Build & run

Requires macOS 14+ and Xcode 16+ (Apple Intelligence tips need macOS 26).

```bash
bash scripts/build-app.sh      # builds and signs build/Proxima.app
open build/Proxima.app
```

## Quick start

1. Open Proxima, press **Start** and turn on **Use as macOS system proxy** in Setup.
2. Setup → **Trust in Keychain** to install the root certificate.
3. Add the domains you care about under **Proxied Domains**, then use your app.

Full walkthrough (devices, search, Map Local, delays, shortcuts, troubleshooting): **[docs/USAGE.md](docs/USAGE.md)**.

## MCP (Claude Code, Codex, any client)

The app bundle ships a stdio helper, `Proxima.app/Contents/MacOS/proxima-mcp`. The client launches it; it opens Proxima
if needed. Setup shows the commands with the real path for your install.

```bash
claude mcp add proxima --transport stdio -- "/Applications/Proxima.app/Contents/MacOS/proxima-mcp"
```

```bash
codex mcp add proxima -- "/Applications/Proxima.app/Contents/MacOS/proxima-mcp"
```

Other clients: `{ "mcpServers": { "proxima": { "command": "/Applications/Proxima.app/Contents/MacOS/proxima-mcp" } } }`.
The HTTP endpoint `http://127.0.0.1:8898/mcp` still works while the app is open.

Tools: `proxy_status`, `list_flows`, `get_flow`, `list_discovered_hosts`, `list_rules`, `add_map_local`, `add_delay`,
`set_rule_enabled`, `delete_rule`, `set_throttle`, `add_proxied_host`, `remove_proxied_host`, `clear_traffic`,
`start_proxy`, `stop_proxy`. The server only listens on loopback and rejects browser requests.

## Data

Everything stays on your Mac in `~/Library/Application Support/Proxima/` (rules, root CA, usage stats, `proxy.log`).

## Limitations

HTTP/1.1 only · Map Local and delay don't apply to WebSockets (compression is turned off so frames stay readable) · only the first matching delay rule applies.

## Promo video

The motion at the top is generated from code: `bash scripts/promo/build.sh` (needs `build/Proxima.app`, ffmpeg, Node 20+,
Google Chrome and Python 3.12). It launches the app in demo mode (`PROXIMA_DEMO_SHOTS=<dir>`: made-up traffic and rules,
your real rules are not touched) to capture the screens, and narrates with Kokoro, a neural voice that runs locally
(the script downloads about 340 MB of model files into `build/promo/models` the first time). The phrases, the highlighted
words and the screen behind each one live in `BEATS` in `scripts/promo/make_audio.py`; the look is in
`scripts/promo/promo.html`. Try another narrator with `KOKORO_VOICE=am_fenrir bash scripts/promo/build.sh`.
