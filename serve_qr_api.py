import http.server
import json
import os
import socketserver
import sys

HOST = "127.0.0.1"
PORT = 8787
BASE_DIR = r"C:\qr-relay"
CACHE_DIR = os.path.join(BASE_DIR, "cache")
PAYLOAD_JSON = os.path.join(CACHE_DIR, "qr_payload.json")
HISTORY_JSONL = os.path.join(CACHE_DIR, "cycle_history.jsonl")

LIVE_HTML = """<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>Live QR - Henry (ID 3)</title>
  <script src="https://cdnjs.cloudflare.com/ajax/libs/qrcodejs/1.0.0/qrcode.min.js"></script>
  <style>
    body { font-family: system-ui, -apple-system, sans-serif; background: #0f172a; color: #f8fafc; margin: 0; padding: 20px; display: flex; justify-content: center; }
    .card { max-width: 440px; width: 100%; background: #1e293b; border-radius: 16px; padding: 20px; box-shadow: 0 10px 25px rgba(0,0,0,.35); text-align: center; }
    h1 { font-size: 1.2rem; margin: 0 0 6px; }
    .sub { color: #94a3b8; font-size: 0.9rem; margin-bottom: 14px; }
    .nav { margin-bottom: 14px; }
    .nav a { color: #38bdf8; text-decoration: none; font-size: 0.9rem; border: 1px solid #334155; padding: 6px 12px; border-radius: 8px; }
    .qr-wrap { background: #ffffff; padding: 14px; border-radius: 12px; display: inline-flex; justify-content: center; align-items: center; min-width: 256px; min-height: 256px; margin-bottom: 14px; }
    .grid { display: grid; grid-template-columns: 1fr 1fr; gap: 10px; margin-bottom: 14px; }
    .box { background: #0f172a; border-radius: 12px; padding: 12px; }
    .label { font-size: 0.75rem; color: #94a3b8; text-transform: uppercase; letter-spacing: 0.04em; }
    .val { font-size: 1.5rem; font-weight: 700; font-variant-numeric: tabular-nums; color: #38bdf8; margin-top: 4px; }
    .val.warn { color: #fbbf24; }
    .meta { font-size: 0.8rem; color: #cbd5e1; margin-bottom: 14px; line-height: 1.45; }
    button { background: #2563eb; color: #fff; border: 0; border-radius: 10px; padding: 10px 18px; font-size: 0.95rem; font-weight: 600; cursor: pointer; }
  </style>
</head>
<body>
  <div class="card">
    <h1>Live QR - Henry (ID 3)</h1>
    <div class="sub" id="subLabel">Henry (ID:3) - Local API</div>
    <div class="nav"><a href="/dashboard">Open Performance Dashboard -&gt;</a></div>
    <div class="qr-wrap"><div id="qrCanvas"></div></div>
    <div class="grid">
      <div class="box">
        <div class="label">Age Since Capture</div>
        <div class="val" id="elapsed">00:00</div>
      </div>
      <div class="box">
        <div class="label">QR Life at Capture</div>
        <div class="val warn" id="qrLife">--</div>
      </div>
    </div>
    <div class="meta" id="capInfo">Waiting for decoded QR...</div>
    <button type="button" onclick="pollQr()">Refresh Now</button>
  </div>
  <script>
    let capturedMs = null;
    let lastText = null;
    const qrBox = document.getElementById("qrCanvas");
    const elapsedEl = document.getElementById("elapsed");
    const lifeEl = document.getElementById("qrLife");
    const capEl = document.getElementById("capInfo");
    const subEl = document.getElementById("subLabel");

    function renderQr(text) {
      qrBox.innerHTML = "";
      new QRCode(qrBox, { text: text, width: 240, height: 240, correctLevel: QRCode.CorrectLevel.M });
    }
    function fmt(sec) {
      const s = Math.max(0, Math.floor(sec));
      const m = Math.floor(s / 60);
      const r = s % 60;
      return String(m).padStart(2, "0") + ":" + String(r).padStart(2, "0");
    }
    async function pollQr() {
      try {
        const res = await fetch("/api/qr?t=" + Date.now(), { cache: "no-store" });
        if (!res.ok) return;
        const data = await res.json();
        if (data.label) subEl.textContent = data.label + " - Local API";
        if (data.qr_text && data.qr_text !== lastText) {
          lastText = data.qr_text;
          renderQr(data.qr_text);
        }
        lifeEl.textContent = (typeof data.qr_life_sec === "number") ? (data.qr_life_sec + "s") : "N/A";
        if (data.captured_utc) {
          const parsed = Date.parse(data.captured_utc);
          if (!Number.isNaN(parsed)) {
            capturedMs = parsed;
            const decTxt = data.decoded_utc ? new Date(Date.parse(data.decoded_utc)).toLocaleTimeString() : "--";
            const msTxt = (data.decode_ms != null) ? (data.decode_ms + " ms") : "--";
            capEl.innerHTML = "Captured: <b>" + new Date(parsed).toLocaleTimeString() + "</b> | Decoded: <b>" + decTxt + "</b> (" + msTxt + ")";
            elapsedEl.textContent = fmt((Date.now() - capturedMs) / 1000);
          }
        }
      } catch (_) {}
    }
    setInterval(() => {
      if (capturedMs !== null) elapsedEl.textContent = fmt((Date.now() - capturedMs) / 1000);
    }, 1000);
    pollQr();
    setInterval(pollQr, 2000);
  </script>
</body>
</html>
"""

DASHBOARD_HTML = """<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>QR Relay Performance Dashboard</title>
  <style>
    body { font-family: system-ui, -apple-system, sans-serif; background: #0f172a; color: #f8fafc; margin: 0; padding: 24px; }
    .wrap { max-width: 980px; margin: 0 auto; }
    .top { display: flex; justify-content: space-between; align-items: center; flex-wrap: wrap; gap: 12px; margin-bottom: 20px; }
    h1 { margin: 0; font-size: 1.4rem; }
    a { color: #38bdf8; text-decoration: none; border: 1px solid #334155; padding: 8px 14px; border-radius: 8px; }
    .kpis { display: grid; grid-template-columns: repeat(auto-fit, minmax(170px, 1fr)); gap: 12px; margin-bottom: 20px; }
    .kpi { background: #1e293b; border-radius: 12px; padding: 14px; }
    .kpi .k { font-size: 0.75rem; color: #94a3b8; text-transform: uppercase; }
    .kpi .v { font-size: 1.5rem; font-weight: 700; color: #38bdf8; margin-top: 6px; }
    .note { background: #1e293b; border-left: 4px solid #38bdf8; border-radius: 8px; padding: 12px 16px; margin-bottom: 20px; color: #cbd5e1; font-size: 0.9rem; }
    table { width: 100%; border-collapse: collapse; background: #1e293b; border-radius: 12px; overflow: hidden; font-size: 0.85rem; }
    th, td { padding: 10px 12px; text-align: left; border-bottom: 1px solid #334155; }
    th { background: #0f172a; color: #94a3b8; font-weight: 600; }
    .ok { color: #4ade80; font-weight: 600; }
    .bad { color: #f87171; font-weight: 600; }
  </style>
</head>
<body>
  <div class="wrap">
    <div class="top">
      <h1>QR Freshness &amp; Pipeline Dashboard</h1>
      <a href="/">&lt;- Back to Live QR</a>
    </div>
    <div class="kpis" id="kpiGrid"></div>
    <div class="note" id="scaleNote">Loading sample metrics...</div>
    <table>
      <thead>
        <tr>
          <th>Cycle</th>
          <th>Status</th>
          <th>QR Life (s)</th>
          <th>Captured</th>
          <th>Decoded</th>
          <th>Decode (ms)</th>
          <th>Cycle Total (s)</th>
        </tr>
      </thead>
      <tbody id="rows"></tbody>
    </table>
  </div>
  <script>
    function avg(arr) {
      if (!arr.length) return null;
      return arr.reduce((a, b) => a + b, 0) / arr.length;
    }
    async function loadMetrics() {
      const res = await fetch("/api/metrics?t=" + Date.now(), { cache: "no-store" });
      if (!res.ok) return;
      const items = await res.json();
      const total = items.length;
      const okItems = items.filter(x => x.status === "ok");
      const successPct = total ? ((okItems.length / total) * 100).toFixed(1) : "0.0";

      const lives = okItems.map(x => x.qr_life_sec).filter(v => typeof v === "number");
      const decMs = okItems.map(x => x.decode_ms).filter(v => typeof v === "number");
      const cycSec = items.map(x => x.cycle_sec).filter(v => typeof v === "number");

      const avgLife = avg(lives);
      const minLife = lives.length ? Math.min(...lives) : null;
      const avgMs = avg(decMs);
      const avgCyc = avg(cycSec);

      const budgetSec = 240;
      const estInstances = (avgCyc && avgCyc > 0) ? Math.max(1, Math.floor(budgetSec / avgCyc)) : 1;

      document.getElementById("kpiGrid").innerHTML = `
        <div class="kpi"><div class="k">Sample Cycles</div><div class="v">${total}</div></div>
        <div class="kpi"><div class="k">Success Rate</div><div class="v">${successPct}%</div></div>
        <div class="kpi"><div class="k">Avg QR Life Caught</div><div class="v">${avgLife != null ? avgLife.toFixed(1) + "s" : "N/A"}</div></div>
        <div class="kpi"><div class="k">Min QR Life Caught</div><div class="v">${minLife != null ? minLife + "s" : "N/A"}</div></div>
        <div class="kpi"><div class="k">Avg Decode Time</div><div class="v">${avgMs != null ? avgMs.toFixed(1) + "ms" : "N/A"}</div></div>
        <div class="kpi"><div class="k">Avg Cycle Duration</div><div class="v">${avgCyc != null ? avgCyc.toFixed(1) + "s" : "N/A"}</div></div>
      `;

      document.getElementById("scaleNote").innerHTML =
        `<b>Scaling Estimate:</b> With an average cycle time of <b>${avgCyc != null ? avgCyc.toFixed(1) + "s" : "N/A"}</b> and a 300s QR expiry window (using a 240s freshness target), sequential single-thread capture can comfortably cycle roughly <b>${estInstances}</b> instance(s) per pass before oldest QR freshness degrades.`;

      const tbody = document.getElementById("rows");
      tbody.innerHTML = [...items].reverse().slice(0, 50).map(r => `
        <tr>
          <td>#${r.cycle ?? "-"}</td>
          <td class="${r.status === "ok" ? "ok" : "bad"}">${r.status ?? "-"}</td>
          <td>${r.qr_life_sec != null ? r.qr_life_sec + "s" : "N/A"}</td>
          <td>${r.captured_utc ? new Date(Date.parse(r.captured_utc)).toLocaleTimeString() : "-"}</td>
          <td>${r.decoded_utc ? new Date(Date.parse(r.decoded_utc)).toLocaleTimeString() : "-"}</td>
          <td>${r.decode_ms != null ? r.decode_ms + " ms" : "-"}</td>
          <td>${r.cycle_sec != null ? r.cycle_sec + "s" : "-"}</td>
        </tr>
      `).join("");
    }
    loadMetrics();
    setInterval(loadMetrics, 5000);
  </script>
</body>
</html>
"""


class Handler(http.server.BaseHTTPRequestHandler):
    def _send_bytes(self, code, ctype, raw):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path in ("/", "/index.html"):
            self._send_bytes(200, "text/html; charset=utf-8", LIVE_HTML.encode("utf-8"))
        elif path == "/dashboard":
            self._send_bytes(200, "text/html; charset=utf-8", DASHBOARD_HTML.encode("utf-8"))
        elif path == "/health":
            self._send_bytes(200, "application/json; charset=utf-8", b'{"ok":true}')
        elif path == "/api/qr":
            if os.path.exists(PAYLOAD_JSON) and os.path.getsize(PAYLOAD_JSON) > 0:
                with open(PAYLOAD_JSON, "r", encoding="utf-8") as f:
                    self._send_bytes(200, "application/json; charset=utf-8", f.read().encode("utf-8"))
            else:
                self._send_bytes(404, "application/json; charset=utf-8", b'{"error":"no_qr_yet"}')
        elif path == "/api/metrics":
            rows = []
            if os.path.exists(HISTORY_JSONL):
                with open(HISTORY_JSONL, "r", encoding="utf-8") as f:
                    for line in f:
                        line = line.strip()
                        if line:
                            try:
                                rows.append(json.loads(line))
                            except Exception:
                                pass
            self._send_bytes(200, "application/json; charset=utf-8", json.dumps(rows).encode("utf-8"))
        else:
            self.send_response(404)
            self.end_headers()

    def log_message(self, format, *args):
        return


class ThreadedTCPServer(socketserver.ThreadingMixIn, socketserver.TCPServer):
    allow_reuse_address = True
    daemon_threads = True


def main():
    os.makedirs(CACHE_DIR, exist_ok=True)
    try:
        with ThreadedTCPServer((HOST, PORT), Handler) as httpd:
            print(f"Serving QR Live View at http://{HOST}:{PORT}/ and Dashboard at http://{HOST}:{PORT}/dashboard", flush=True)
            httpd.serve_forever()
    except OSError as exc:
        print(f"ERROR binding {HOST}:{PORT}: {exc}", file=sys.stderr, flush=True)
        sys.exit(1)


if __name__ == "__main__":
    main()