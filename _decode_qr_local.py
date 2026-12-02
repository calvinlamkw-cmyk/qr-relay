import json, os, re, subprocess, sys
from datetime import datetime

img_path = sys.argv[1]
prev_val = sys.argv[2] if len(sys.argv) > 2 and sys.argv[2] != "" else None
errors = []
healed_actions = []

def ensure_pkg(mod_name, pip_pkg):
    try:
        __import__(mod_name)
        return True, None
    except Exception:
        pass
    for args in ([sys.executable, "-m", "pip", "install", "--quiet", pip_pkg], [sys.executable, "-m", "pip", "install", "--user", "--quiet", pip_pkg]):
        try:
            r = subprocess.run(args, capture_output=True, text=True, timeout=180)
            if r.returncode == 0:
                __import__(mod_name)
                return True, f"installed:{pip_pkg}"
        except Exception as e:
            errors.append(f"ensure_pkg:{pip_pkg}:{e}")
    return False, None

for mod, pkg in [("cv2", "opencv-python"), ("PIL", "Pillow"), ("pyzbar", "pyzbar")]:
    ok, note = ensure_pkg(mod, pkg)
    if note:
        healed_actions.append(note)

results = {}
try:
    if os.path.exists(img_path):
        try:
            import cv2
            img = cv2.imread(img_path)
            if img is not None:
                det = cv2.QRCodeDetector()
                v_full, _, _ = det.detectAndDecode(img)
                if v_full:
                    results["opencv_full"] = v_full.strip()
                h, w, _ = img.shape
                roi = img[int(h*0.35):int(h*0.75), int(w*0.38):int(w*0.92)]
                v_roi, _, _ = det.detectAndDecode(roi)
                if v_roi:
                    results["opencv_roi"] = v_roi.strip()
        except Exception as e:
            errors.append(f"opencv:{e}")
        try:
            from PIL import Image
            from pyzbar.pyzbar import decode
            res = decode(Image.open(img_path))
            if res:
                results["pyzbar"] = res[0].data.decode("utf-8", errors="replace").strip()
        except Exception as e:
            errors.append(f"pyzbar:{e}")
except Exception as e:
    errors.append(f"outer_decode:{e}")

vals = [v for v in results.values() if v]
counts = {}
for v in vals:
    counts[v] = counts.get(v, 0) + 1
primary_val = max(counts.items(), key=lambda kv: kv[1])[0] if counts else None
agree_count = counts.get(primary_val, 0) if primary_val else 0
engines_agreed = (agree_count >= 2) if len(vals) >= 2 else (len(vals) == 1)
if len(vals) >= 2 and not engines_agreed:
    healed_actions.append("consensus_mismatch_flagged")

has_replacement_char = ("\ufffd" in primary_val) if primary_val else True
length_ok = (len(primary_val) >= 16) if primary_val else False

clean_charset = False
if primary_val:
    try:
        pat = "^[A-Za-z0-9_.\\-:/=]+$"
        clean_charset = bool(re.match(pat, primary_val))
    except Exception as e:
        errors.append(f"regex_heal:{e}")
        clean_charset = all(ch.isalnum() or ch in "_-.:/=" for ch in primary_val)

changed_from_prev = (primary_val != prev_val) if (primary_val and prev_val) else None
verified_ok = bool(primary_val and engines_agreed and (not has_replacement_char) and clean_charset and length_ok)

out = {
    "decoded_ok": primary_val is not None,
    "verified_ok": verified_ok,
    "decoded_value": primary_val,
    "agree_count": agree_count,
    "total_engines_read": len(vals),
    "engines_used": list(results.keys()),
    "engine_results": results,
    "engines_agreed": engines_agreed,
    "length_ok": length_ok,
    "clean_charset": clean_charset,
    "has_replacement_char": has_replacement_char,
    "changed_from_prev": changed_from_prev,
    "healed_actions": healed_actions,
    "errors": errors,
    "source_image": img_path,
    "decoded_at": datetime.now().astimezone().isoformat()
}
print(json.dumps(out, ensure_ascii=False))
