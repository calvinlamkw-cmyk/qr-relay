import os
import subprocess
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CACHE_DIR = r"C:\qr-relay\cache"
SCRIPT_4 = r"C:\qr-relay\fetch_acct4.ps1"
refresh_lock = threading.Lock()
is_refreshing = False

HTML_PAGE = """<!doctype html>
<html>
<head>
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>GREEN$ QR Relay</title>
  <style>
    body { font-family: -apple-system, sans-serif; text-align: center; padding: 16px; background: #f5f6f8; }
    button { font-size: 16px; padding: 12px 20px; border-radius: 10px; border: 0; background: #1b7f4b; color: #fff; }
    img { max-width: 100%; height: auto; margin-top: 16px; border-radius: 12px; background: #fff; }
    #status { margin-top: 10px; color: #444; font-size: 14px; }
  </style>
</head>
<body>
  <h2>Account 4 QR</h2>
  <button onclick="triggerRefresh()">Refresh QR Now</button>
  <div id="status">Showing latest cached QR</div>
  <img id="qr" src="/qr/4?t=0" alt="Account 4 QR">
  <script>
    let pollTimer = null;
    function reloadImg() {
      document.getElementById("qr").src = "/qr/4?t=" + Date.now();
    }
    async function triggerRefresh() {
      document.getElementById("status").textContent = "Refreshing in background...";
      await fetch("/refresh/4", { method: "POST" });
      clearInterval(pollTimer);
      let checks = 0;
      pollTimer = setInterval(async () => {
        checks++;
        const r = await fetch("/status/4");
        const data = await r.json();
        reloadImg();
        if (!data.refreshing || checks >= 30) {
          clearInterval(pollTimer);
          document.getElementById("status").textContent = data.refreshing
            ? "Still refreshing on PC; tap again shortly"
            : "Updated QR ready";
        }
      }, 2000);
    }
  </script>
</body>
</html>
"""

def run_script():
    global is_refreshing
    try:
        subprocess.run(
            ["powershell", "-ExecutionPolicy", "Bypass", "-File", SCRIPT_4],
            check=False
        )
    finally:
        with refresh_lock:
            is_refreshing = False

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split("?")[0]
        if path == "/":
            body = HTML_PAGE.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        elif path == "/qr/4":
            png_path = os.path.join(CACHE_DIR, "acct_4.png")
            if not os.path.exists(png_path):
                self.send_response(404)
                self.end_headers()
                return
            with open(png_path, "rb") as f:
                data = f.read()
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        elif path == "/status/4":
            with refresh_lock:
                state = is_refreshing
            body = f'{{"refreshing": {str(state).lower()}}}'.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_response(404)
            self.end_headers()

    def do_POST(self):
        global is_refreshing
        path = self.path.split("?")[0]
        if path == "/refresh/4":
            with refresh_lock:
                if not is_refreshing:
                    is_refreshing = True
                    threading.Thread(target=run_script, daemon=True).start()
            body = b'{"ok": true}'
            self.send_response(202)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_response(404)
            self.end_headers()

    def log_message(self, format, *args):
        return

if __name__ == "__main__":
    os.makedirs(CACHE_DIR, exist_ok=True)
    server = ThreadingHTTPServer(("127.0.0.1", 8787), Handler)
    print("Relay listening on http://127.0.0.1:8787")
    server.serve_forever()
