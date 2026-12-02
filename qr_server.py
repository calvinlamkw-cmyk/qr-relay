import os
import subprocess
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import urlparse, parse_qs

LDPLAYER_DIR = r"D:\LDPlayer\LDPlayer9"
LDCONSOLE = os.path.join(LDPLAYER_DIR, "ldconsole.exe")
ADB = os.path.join(LDPLAYER_DIR, "adb.exe")

GREEN_PKG = "hk.gov.epd.green"
QR_TAP_X = "270"
QR_TAP_Y = "582"
ACCESS_TOKEN = "mysecret123"
PORT = 8090

HTML_PAGE = """<!DOCTYPE html>
<html>
<head>
  <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
  <title>Green Screen Relay</title>
  <style>
    body { font-family: -apple-system, sans-serif; background: #111; color: #fff; text-align: center; padding: 20px; }
    h2 { margin-bottom: 18px; font-weight: 600; }
    .grid { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; max-width: 400px; margin: 0 auto 20px; }
    button { background: #16a34a; color: white; border: none; padding: 16px; font-size: 16px; font-weight: 600; border-radius: 12px; cursor: pointer; }
    button:disabled { background: #374151; color: #9ca3af; }
    #status { color: #fbbf24; margin-bottom: 14px; min-height: 22px; }
    img { max-width: 100%; max-height: 70vh; border-radius: 12px; border: 2px solid #333; display: none; margin: 0 auto; }
  </style>
</head>
<body>
  <h2>Green Full-Screen Relay</h2>
  <div class="grid">
    <button onclick="grab(0)">Account 1</button>
    <button onclick="grab(1)">Account 2</button>
    <button onclick="grab(2)">Account 3</button>
    <button onclick="grab(3)">Account 4</button>
  </div>
  <div id="status">Tap an account for a full screenshot</div>
  <img id="shot" alt="Full Screenshot" />

  <script>
    const token = new URLSearchParams(window.location.search).get('token') || '';
    async function grab(index) {
      const btns = document.querySelectorAll('button');
      const status = document.getElementById('status');
      const img = document.getElementById('shot');
      btns.forEach(b => b.disabled = true);
      img.style.display = 'none';
      status.textContent = `Capturing Account ${index + 1}...`;
      try {
        const res = await fetch(`/capture?index=${index}&token=${encodeURIComponent(token)}`);
        if (!res.ok) throw new Error(await res.text());
        const blob = await res.blob();
        img.src = URL.createObjectURL(blob);
        img.style.display = 'block';
        status.textContent = `Account ${index + 1} updated (${new Date().toLocaleTimeString()})`;
      } catch (err) {
        status.textContent = 'Error: ' + err.message;
      } finally {
        btns.forEach(b => b.disabled = false);
      }
    }
  </script>
</body>
</html>
"""

def capture_fullscreen(index: int) -> bytes:
    running = subprocess.run([LDCONSOLE, "isrunning", "--index", str(index)], capture_output=True, text=True).stdout.strip()
    if running != "running":
        subprocess.run([LDCONSOLE, "launch", "--index", str(index)], capture_output=True, text=True)
        for _ in range(25):
            time.sleep(2)
            boot = subprocess.run(
                [LDCONSOLE, "adb", "--index", str(index), "--command", "shell getprop sys.boot_completed"],
                capture_output=True, text=True
            ).stdout.strip()
            if boot == "1":
                time.sleep(3)
                break

    subprocess.run([LDCONSOLE, "runapp", "--index", str(index), "--packagename", GREEN_PKG], capture_output=True, text=True)
    time.sleep(4)
    subprocess.run([LDCONSOLE, "adb", "--index", str(index), "--command", f"shell input tap {QR_TAP_X} {QR_TAP_Y}"], capture_output=True, text=True)
    time.sleep(3)

    port = 5555 + (index * 2)
    serial = f"127.0.0.1:{port}"
    subprocess.run([ADB, "connect", serial], capture_output=True)
    res = subprocess.run([ADB, "-s", serial, "exec-out", "screencap", "-p"], capture_output=True, timeout=15)
    if res.returncode != 0 or len(res.stdout) < 1000:
        raise RuntimeError(f"Empty or failed screenshot on {serial}")
    return res.stdout

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        parsed = urlparse(self.path)
        params = parse_qs(parsed.query)
        if params.get("token", [""])[0] != ACCESS_TOKEN:
            self.send_response(403)
            self.end_headers()
            self.wfile.write(b"Forbidden")
            return
        if parsed.path == "/":
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            self.wfile.write(HTML_PAGE.encode("utf-8"))
        elif parsed.path == "/capture":
            try:
                idx = int(params.get("index", ["0"])[0])
                if idx not in (0, 1, 2, 3):
                    raise ValueError("Index must be 0..3")
                png = capture_fullscreen(idx)
                self.send_response(200)
                self.send_header("Content-Type", "image/png")
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(png)
            except Exception as e:
                self.send_response(500)
                self.end_headers()
                self.wfile.write(str(e).encode("utf-8"))
        else:
            self.send_response(404)
            self.end_headers()

if __name__ == "__main__":
    print(f"Running on http://0.0.0.0:{PORT}/?token={ACCESS_TOKEN}")
    HTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
