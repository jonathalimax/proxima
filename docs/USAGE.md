# Using Proxima

## 1. First run

1. Open Proxima and press **Start** (default port `8899`).
2. In **Setup**, turn on **Use as macOS system proxy**. The Mac and iOS simulators follow it.
3. In **Setup**, click **Trust in Keychain** to trust the Proxima root certificate. Without it, HTTPS shows as failed.
   - Firefox-based browsers (Zen, Firefox) keep their own store: import `~/Library/Application Support/Proxima/ProximaCA.pem` there.
   - iOS Simulator: **Install on Booted Simulators**, then restart the app you're testing.
4. Open **Proxied Domains** (`⌘1`) and add the domains to decrypt, e.g. `api.example.com` or `*.example.com`. Only these are decrypted and recorded; all other HTTPS is tunnelled untouched.

Tip: **Discovered** (`⌘7`) lists every other domain seen going through the proxy. Add one with a click.

If the app is force-quit while the system proxy is on, run `scripts/proxy-off.sh` to turn it off.

## 2. Connect a device

Open **Setup → Physical Device** for step-by-step guides with a QR code. In short:

- **iPhone / iPad:** same Wi-Fi → Settings → Wi-Fi → (i) → Configure Proxy → Manual: your Mac's IP and port `8899`. Open `http://<mac-ip>:8899/cert` in Safari, install the profile, then enable it in Settings → General → About → Certificate Trust Settings.
- **Android:** Wi-Fi → proxy Manual with the same IP and port. Download `/cert`, install it as a CA certificate. Chrome trusts it; **other apps ignore user certificates** on Android 7+ unless your debug build allows them (`network_security_config` with `<certificates src="user"/>` under `debug-overrides`).
- **Android over USB:** `adb reverse tcp:8899 tcp:8899 && adb shell settings put global http_proxy localhost:8899`. Undo with `adb shell settings put global http_proxy :0`.

Apps that pin their certificate can't be decrypted. Remove their domain from Proxied Domains so they're tunnelled.

## 3. Read and search traffic

- Click a request to see **Headers**, **Request**, **Response** and, for WebSockets, **Messages**. JSON is foldable in the Pretty view.
- **Search** (`⌘F`) filters the list. Pick where to look with the scope picker:

  | Scope | Matches |
  |---|---|
  | All | everything below |
  | URL | URL, method, status code |
  | Headers | request and response header names and values |
  | Request | request body text |
  | Response | response body text |

- Chips filter by type (API, HTML, JS…; `⌘⌥1…0`). **Errors Only** is `⇧⌘E`. The sidebar filters by app, device or domain.
- `⇧⌘N` flips newest-first, `⌘L` jumps to the latest request, `⇧⌘R` pauses recording, `⌘K` clears.
- Right-click a request: copy URL or cURL (`⌥⌘C`, `⇧⌥⌘C`), Retry (`⌘R`), Map Local, Delay.

## 4. Edit & Retry

Select a request and press `⌥⌘R`. Change the method, URL, headers or body, then send it again. The new request appears in the list tagged as *Replay*.

## 5. Map Local (mock responses)

1. Right-click a request → **Map Local from this response** (`⇧⌘M`), or `⌘2` → new rule (`⌘N`).
2. Set the matcher (host, path with `*` wildcards, method, query, app).
3. Edit the JSON inline (**Format JSON** `⇧⌘J`) or pick a local file, set status and headers.
4. Toggle the rule on or off with `⌘E`. Matching requests are answered by Proxima and show a *Map Local* badge.

Handy for testing empty lists, expired tokens, errors and long text without touching the backend.

## 6. Delay and throttle

- **Delay rule** (`⌘3`): add latency to a domain, app or endpoint. Right-click → Delay (`⇧⌘D`) for a quick one. Only the first matching rule applies.
- **Throttle** presets apply to all traffic: Fast 4G, Slow 3G, Edge, Very Bad Network (`⌘⌥1…` see `⌘/`).

## 7. Use it from an AI assistant (MCP)

```bash
claude mcp add proxima --transport stdio -- "/Applications/Proxima.app/Contents/MacOS/proxima-mcp"
codex mcp add proxima -- "/Applications/Proxima.app/Contents/MacOS/proxima-mcp"
```

Then ask things like "list failed requests to api.example.com" or "mock `/v2/me` with an empty plan". `list_flows` takes `search` plus `scope` (`All`, `URL`, `Headers`, `Request`, `Response`). Tools are listed in the README.

## 8. Troubleshooting

| Symptom | Fix |
|---|---|
| Rows show `ERR` / "TLS handshake failed" | The client doesn't trust the Proxima CA or pins certificates. Trust the CA (iOS Simulator: install on booted simulators), or remove the domain from Proxied Domains. |
| Android app fails, Chrome works | Apps ignore user CAs; see section 2. |
| No traffic from a device | Same Wi-Fi? Proxy IP is the Mac's current LAN IP? Firewall allowing Proxima incoming connections? |
| "Port already in use" | Another proxy (Proxyman, Charles) is running; pick another port in Setup. |
| Internet broken after a crash | `bash scripts/proxy-off.sh`. |
| macOS says Proxima can't be opened | Not notarized: `xattr -dr com.apple.quarantine /Applications/Proxima.app` (brew does this for you). |
| Something looks off | Check `~/Library/Application Support/Proxima/proxy.log`. |

## 9. Limitations

HTTP/1.1 only · Map Local and delay don't apply to WebSockets · only the first matching delay rule applies · Apple Silicon, macOS 14+.

Shortcuts: press `⌘/` in the app for the complete list.
