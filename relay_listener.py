import hmac
import json
import os
import subprocess
import sys
import threading
import time
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse

WORK_DIR = r"C:\qr-relay"
KEY_FILE = os.path.join(WORK_DIR, ".relay_key")
MULTI_JSON = os.path.join(WORK_DIR, "qr_decoded_multi.json")
DEC_JSON = os.path.join(WORK_DIR, "qr_decoded.json")
RUN_MULTI = os.path.join(WORK_DIR, "run_multi_stages.ps1")
ALLOWED_ORIGIN = "*"
LOCK = threading.Lock()

def get_key() -> str:
    try:
        with open(KEY_FILE, "r", encoding="utf-8") as f:
            return f.read().strip()
    except Exception:
        return ""

def auth_ok(headers) -> bool:
    expected = get_key()
    if not expected:
        return False
    token = (headers.get("X-Relay-Key") or "").strip()
    if not token:
        auth = (headers.get("Authorization") or "").strip()
        if auth.lower().startswith("bearer "):
            token = auth[7:].strip()
    if not token:
        return False
    return hmac.compare_digest(token.encode("utf-8"), expected.encode("utf-8"))

def read_qr() -> dict:
    target = MULTI_JSON if os.path.exists(MULTI_JSON) else DEC_JSON
    if not os.path.exists(target):
        return {"ok": False, "decoded_ok": False, "accounts": [], "error": "No decoded QR data found yet"}
    try:
        with open(target, "r", encoding="utf-8-sig") as f:
            d = json.load(f)
        accounts = d.get("accounts")
        if not isinstance(accounts, list) or len(accounts) == 0:
            val = str(d.get("decoded_value") or "").strip()
            ts = str(d.get("captured_at") or d.get("decoded_at") or datetime.now(timezone.utc).isoformat())
            ok = bool(d.get("decoded_ok")) and bool(val)
            accounts = [{
                "id": "henry",
                "name": "Henry",
                "index": 3,
                "ok": ok,
                "decoded_ok": ok,
                "decoded_value": val,
                "captured_at": ts,
            }] if val else []
        any_ok = any(bool(a.get("ok")) and bool(str(a.get("decoded_value") or "").strip()) for a in accounts)
        first = next((a for a in accounts if a.get("ok") and str(a.get("decoded_value") or "").strip()), accounts[0] if accounts else {})
        return {
            "ok": any_ok,
            "decoded_ok": any_ok,
            "decoded_value": str(first.get("decoded_value") or "").strip(),
            "captured_at": str(first.get("captured_at") or d.get("captured_at") or ""),
            "served_at": datetime.now(timezone.utc).isoformat(),
            "refresh_elapsed_sec": d.get("refresh_elapsed_sec"),
            "accounts": accounts,
        }
    except Exception as exc:
        return {"ok": False, "decoded_ok": False, "accounts": [], "error": str(exc)}

def trigger_refresh() -> dict:
    if not LOCK.acquire(timeout=45):
        return {"ok": False, "busy": True, "error": "Sequential refresh already running"}
    t0 = time.monotonic()
    try:
        if not os.path.exists(RUN_MULTI):
            return {"ok": False, "error": f"Missing {RUN_MULTI}"}
        cmd = ["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", RUN_MULTI]
        p = subprocess.run(cmd, cwd=WORK_DIR, capture_output=True, text=True, timeout=180)
        out = read_qr()
        out["refresh_elapsed_sec"] = round(time.monotonic() - t0, 2)
        out["exit_code"] = p.returncode
        if p.returncode != 0 and not out.get("ok"):
            out["error"] = (p.stderr or p.stdout or "Sequential refresh failed").strip()[-300:]
        return out
    except Exception as exc:
        return {"ok": False, "error": str(exc), "refresh_elapsed_sec": round(time.monotonic() - t0, 2)}
    finally:
        LOCK.release()

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, fmt, *args):
        sys.stdout.write(f"[{datetime.now().strftime('%H:%M:%S')}] {fmt % args}\n")
        sys.stdout.flush()
    def _send(self, code: int, body: dict):
        raw = json.dumps(body, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Access-Control-Allow-Origin", ALLOWED_ORIGIN)
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type, X-Relay-Key, Authorization")
        self.end_headers()
        self.wfile.write(raw)
    def do_OPTIONS(self):
        self._send(204, {})
    def do_GET(self):
        path = urlparse(self.path).path
        if path == "/health":
            self._send(200, {"status": "ok", "ts": datetime.now(timezone.utc).isoformat()})
            return
        if not auth_ok(self.headers):
            self._send(401, {"ok": False, "error": "Unauthorized"})
            return
        if path == "/qr":
            q = read_qr()
            self._send(200 if q.get("ok") else 503, q)
            return
        self._send(404, {"ok": False, "error": "Not found"})
    def do_POST(self):
        path = urlparse(self.path).path
        cl = int(self.headers.get("Content-Length") or "0")
        if 0 < cl <= 65536:
            self.rfile.read(cl)
        if not auth_ok(self.headers):
            self._send(401, {"ok": False, "error": "Unauthorized"})
            return
        if path == "/refresh":
            res = trigger_refresh()
            code = 200 if res.get("ok") else (429 if res.get("busy") else 500)
            self._send(code, res)
            return
        self._send(404, {"ok": False, "error": "Not found"})

def main():
    host = "127.0.0.1"
    p = int(os.environ.get("RELAY_PORT", "8765"))
    while True:
        try:
            srv = ThreadingHTTPServer((host, p), Handler)
            srv.daemon_threads = True
            sys.stdout.write(f"[Listener] http://{host}:{p} (multi-account sequential mode)\n")
            sys.stdout.flush()
            srv.serve_forever(poll_interval=0.5)
        except OSError as exc:
            sys.stdout.write(f"[SelfHeal] Port {p} unavailable ({exc}); retrying in 2s...\n")
            sys.stdout.flush()
            time.sleep(2)
        except KeyboardInterrupt:
            break
        except Exception as exc:
            sys.stdout.write(f"[SelfHeal] Error ({exc}); retrying in 1s...\n")
            sys.stdout.flush()
            time.sleep(1)

if __name__ == "__main__":
    main()

