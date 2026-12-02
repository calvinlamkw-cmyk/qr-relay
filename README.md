# Multi-Account QR Relay (LDPlayer 9 + Cloudflare Tunnel + iPhone Web UI)

A local-first relay system on Windows that captures, decodes, and serves time-sensitive QR codes across multiple accounts (**Calvin**, **Kwai**, **Henry**) using **LDPlayer 9** emulators, modular PowerShell/Python scripts, **Cloudflare Quick Tunnels**, and a browser UI (index.html) accessed from **iPhone Safari**.

## Architecture Overview

- **Emulators (LDPlayer 9):** Three instances running on ADB serials 127.0.0.1:5555, 5557, and 5561, driven per-account (un_single_account.ps1) with a two-pass self-healing tap sequence and ~10s per-account refresh (~35s total across all three).
- **Relay API Listener (elay_listener.py on port 8765):** Serves /health, /qr, and /refresh backed by qr_decoded_multi.json / qr_decoded.json. Protected by X-Relay-Key (or Authorization: Bearer <key>) matching .relay_key, with CORS enabled (Access-Control-Allow-Origin: *) so cross-origin browser clients can call it.
- **Static Web UI (index.html on port 8766):** Lightweight mobile-friendly UI that stores the active tunnel endpoint URL and X-Relay-Key in browser localStorage, sends X-Relay-Key on etch() calls, and renders QR codes via qrcodejs (with pi.qrserver.com fallback).
- **External Access (cloudflared):** Exposes port 8765 (API) and port 8766 (UI) over 	rycloudflare.com quick tunnels.

## Local Files & Secrets (Not Committed)

- .relay_key — Shared secret header key (X-Relay-Key) used between elay_listener.py and index.html.
- .github_token — Personal access token used locally for Git/GitHub pushes (never commit this file).
- *.bak_* and *.png — Timestamped script backups and emulator screen captures.

## Setup & Daily Workflow

1. **Ensure .relay_key exists** in C:\qr-relay\.relay_key (non-empty secret string).
2. **Start the Relay API (8765) and Static UI (8766):**
   - Run elay_listener.py bound to 127.0.0.1:8765.
   - Serve C:\qr-relay\index.html on 127.0.0.1:8766 (python -m http.server 8766 --bind 127.0.0.1 --directory C:\qr-relay).
3. **Start Cloudflare Tunnels (cloudflared):**
   - Start quick tunnels pointing to http://127.0.0.1:8765 (API) and http://127.0.0.1:8766 (UI).
   - Because Quick Tunnels generate new https://<random>.trycloudflare.com URLs on restart, check the cloudflared logs for the current UI and API URLs.
4. **Configure iPhone Safari:**
   - Open https://<ui-tunnel-host>/index.html in Safari.
   - Open **Connection & Details**, set the API Endpoint to https://<api-tunnel-host>, paste .relay_key into **X-Relay-Key**, and save.
   - Switch tabs between **Calvin**, **Kwai**, and **Henry**, and optionally tap **Share -> Add to Home Screen**.

## Key Scripts & Data Files

- elay_listener.py — HTTP API server on port 8765 enforcing X-Relay-Key auth and CORS headers.
- index.html — Client UI for viewing account QRs and saving endpoint/key settings in localStorage.
- un_single_account.ps1 / un_all_stages.ps1 — Per-account and stage execution/self-healing scripts for LDPlayer/ADB capture & decode.
- ccounts.json / crop_config.json — Account definitions and capture crop coordinates.
- qr_decoded_multi.json / qr_decoded.json — Latest decoded QR payloads read by the relay listener.

## Notes & Limitations

- **Ephemeral URLs:** 	rycloudflare.com subdomains rotate whenever cloudflared restarts; use a Cloudflare Named Tunnel if you want permanent hostnames.
- **QR Freshness:** Refreshing all three emulators sequentially takes ~35 seconds; trigger refreshes on demand when scanning rather than polling aggressively.
