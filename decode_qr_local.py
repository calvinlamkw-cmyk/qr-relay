import datetime, json, os, re, sys, time
import cv2
try:
    import easyocr
except ImportError:
    easyocr = None
_reader = None
def get_reader():
    global _reader
    if easyocr is None: return None
    if _reader is None: _reader = easyocr.Reader(["en", "ch_tra"], gpu=False, verbose=False)
    return _reader
def iso_now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"
def decode_qr(path):
    if not path or not os.path.exists(path): return None
    img = cv2.imread(path)
    if img is None: return None
    det = cv2.QRCodeDetector()
    data, _, _ = det.detectAndDecode(img)
    if data: return data.strip()
    gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
    up = cv2.resize(gray, None, fx=2.0, fy=2.0, interpolation=cv2.INTER_CUBIC)
    data2, _, _ = det.detectAndDecode(up)
    return data2.strip() if data2 else None
def read_life_sec(full_path):
    r = get_reader()
    if r is None or not full_path or not os.path.exists(full_path): return None
    img = cv2.imread(full_path)
    if img is None: return None
    h, w = img.shape[:2]
    band = img[int(h * 0.62):int(h * 0.82), int(w * 0.15):int(w * 0.85)]
    if band.size == 0: return None
    gray = cv2.cvtColor(band, cv2.COLOR_BGR2GRAY)
    up = cv2.resize(gray, None, fx=2.5, fy=2.5, interpolation=cv2.INTER_CUBIC)
    try:
        txt = " ".join(str(x[1]) for x in r.readtext(up))
    except Exception:
        return None
    m = re.search(r"(\d{1,3})\s*(?:秒|sec|s\b)", txt, flags=re.IGNORECASE)
    if m:
        v = int(m.group(1))
        if 0 <= v <= 300: return v
    return None
def main():
    if len(sys.argv) < 2: sys.exit(2)
    t0 = time.perf_counter()
    crop_path = sys.argv[1]
    out_json = sys.argv[2] if len(sys.argv) > 2 else r"C:\qr-relay\cache\qr_payload.json"
    label = sys.argv[3] if len(sys.argv) > 3 else "Henry (ID:3)"
    full_path = sys.argv[4] if len(sys.argv) > 4 else r"C:\qr-relay\cache\full_screen.png"
    cap_utc = sys.argv[5] if len(sys.argv) > 5 else iso_now()
    qr_text = decode_qr(crop_path)
    life_sec = read_life_sec(full_path)
    dec_utc = iso_now()
    dec_ms = round((time.perf_counter() - t0) * 1000.0, 1)
    if not qr_text:
        print(f"WARN: decode failed ({dec_ms}ms)", flush=True)
        sys.exit(1)
    os.makedirs(os.path.dirname(out_json), exist_ok=True)
    tmp = out_json + ".tmp"
    rec = {"label": label, "qr_text": qr_text, "qr_life_sec": life_sec, "captured_utc": cap_utc, "decoded_utc": dec_utc, "decode_ms": dec_ms}
    with open(tmp, "w", encoding="utf-8") as f: json.dump(rec, f, ensure_ascii=False, indent=2)
    os.replace(tmp, out_json)
    print(f"OK: {len(qr_text)} chars | life={life_sec} | {dec_ms}ms", flush=True)
if __name__ == "__main__": main()
