import ctypes
from ctypes import wintypes
import json
import os
import re
import subprocess
import time

OUT_JSON = r"C:\qr-relay\qr_flow.json"
PS1_TARGET = r"C:\qr-relay\sync_acct4_loop.ps1"
SERIAL = "127.0.0.1:5561"
ADB_CANDIDATES = [
    r"D:\LDPlayer\LDPlayer9\adb.exe",
    r"C:\LDPlayer\LDPlayer9\adb.exe",
    r"D:\LDPlayer\LDPlayer4.0\adb.exe",
    r"C:\LDPlayer\LDPlayer4.0\adb.exe",
]

user32 = ctypes.windll.user32
user32.GetAsyncKeyState.argtypes = [ctypes.c_int]
user32.GetAsyncKeyState.restype = ctypes.c_short

VK_LBUTTON = 0x01
VK_RBUTTON = 0x02
VK_B = 0x42  # Tag last click as optional launcher banner dismiss (pre-app)
VK_P = 0x50  # Tag last click as optional announcement popup dismiss (in-app)

class POINT(ctypes.Structure):
    _fields_ = [("x", wintypes.LONG), ("y", wintypes.LONG)]

class RECT(ctypes.Structure):
    _fields_ = [("left", wintypes.LONG), ("top", wintypes.LONG), ("right", wintypes.LONG), ("bottom", wintypes.LONG)]

def get_adb():
    for p in ADB_CANDIDATES:
        if os.path.exists(p):
            return p
    return "adb"

def get_device_size(adb):
    try:
        out = subprocess.check_output([adb, "-s", SERIAL, "shell", "wm", "size"], text=True, timeout=6, stderr=subprocess.DEVNULL)
        for line in out.splitlines():
            if "size:" in line:
                dims = line.split("size:")[-1].strip().split("x")
                if len(dims) == 2:
                    return int(dims[0].strip()), int(dims[1].strip())
    except Exception:
        pass
    return 540, 960

def find_ldplayer_rect():
    found = []
    EnumWindowsProc = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)

    def enum_cb(hwnd, _lparam):
        if not user32.IsWindowVisible(hwnd):
            return True
        length = user32.GetWindowTextLengthW(hwnd)
        buf = ctypes.create_unicode_buffer(length + 1)
        user32.GetWindowTextW(hwnd, buf, length + 1)
        title = buf.value or ""
        if "ldplayer" in title.lower():
            rect = RECT()
            if user32.GetWindowRect(hwnd, ctypes.byref(rect)):
                w = rect.right - rect.left
                h = rect.bottom - rect.top
                if w > 100 and h > 100:
                    found.append((title, rect.left, rect.top, rect.right, rect.bottom))
        return True

    user32.EnumWindows(EnumWindowsProc(enum_cb), 0)
    return found[0] if found else None

def map_to_device(sx, sy, win_rect, dev_w, dev_h):
    if not win_rect:
        return sx, sy
    _, left, top, right, bottom = win_rect
    ww = max(1, right - left)
    inner_top = top + 34
    inner_h = max(1, bottom - inner_top)
    rx = (sx - left) / float(ww)
    ry = (sy - inner_top) / float(inner_h)
    dx = max(0, min(dev_w - 1, int(round(rx * dev_w))))
    dy = max(0, min(dev_h - 1, int(round(ry * dev_h))))
    return dx, dy

def update_ps1_defaults(banner_x, banner_y, launch_x, launch_y, popup_x, popup_y, back_x, back_y, open_x, open_y):
    if not os.path.exists(PS1_TARGET):
        return False
    with open(PS1_TARGET, "r", encoding="utf-8-sig") as f:
        content = f.read()

    replacements = {
        "BannerX": banner_x,
        "BannerY": banner_y,
        "LaunchX": launch_x,
        "LaunchY": launch_y,
        "PopupX": popup_x,
        "PopupY": popup_y,
        "BackX": back_x,
        "BackY": back_y,
        "OpenX": open_x,
        "OpenY": open_y,
    }
    for name, val in replacements.items():
        if re.search(rf"(\[int\]\${name}\s*=\s*)-?\d+", content):
            content = re.sub(rf"(\[int\]\${name}\s*=\s*)-?\d+", rf"\g<1>{val}", content)

    with open(PS1_TARGET, "w", encoding="utf-8-sig", newline="\n") as f:
        f.write(content)
    return True

def main():
    adb = get_adb()
    dev_w, dev_h = get_device_size(adb)
    win_rect = find_ldplayer_rect()

    print("=== 3-Stage QR Flow Recorder ===")
    print(f"Device resolution: {dev_w}x{dev_h}")
    if win_rect:
        print(f"LDPlayer window: '{win_rect[0]}' at ({win_rect[1]}, {win_rect[2]}) -> ({win_rect[3]}, {win_rect[4]})")

    print("\nWalk through your flow using LEFT-CLICK:")
    print("  1. If launcher banner is shown, click to dismiss it -> press 'B' (optional banner)")
    print("  2. Click the GREEN app icon to launch it")
    print("  3. If announcement popup appears, click to dismiss it -> press 'P' (optional popup, 0..N)")
    print("  4. Navigate to QR -> close QR -> re-open QR for fresh code")
    print("  5. RIGHT-CLICK anywhere when finished.\n")

    clicks = []
    t0 = time.time()
    prev_l = False
    prev_r = False
    prev_b = False
    prev_p = False

    while True:
        cur_l = bool(user32.GetAsyncKeyState(VK_LBUTTON) & 0x8000)
        cur_r = bool(user32.GetAsyncKeyState(VK_RBUTTON) & 0x8000)
        cur_b = bool(user32.GetAsyncKeyState(VK_B) & 0x8000)
        cur_p = bool(user32.GetAsyncKeyState(VK_P) & 0x8000)

        if cur_l and not prev_l:
            pt = POINT()
            user32.GetCursorPos(ctypes.byref(pt))
            sx, sy = int(pt.x), int(pt.y)
            if not win_rect:
                win_rect = find_ldplayer_rect()
            dx, dy = map_to_device(sx, sy, win_rect, dev_w, dev_h)
            step = {
                "index": len(clicks) + 1,
                "elapsed_sec": round(time.time() - t0, 2),
                "screen_x": sx,
                "screen_y": sy,
                "dev_x": dx,
                "dev_y": dy,
                "kind": "normal",
            }
            clicks.append(step)
            print(f"Click #{step['index']} at +{step['elapsed_sec']}s -> ADB=({dx},{dy}) [Screen=({sx},{sy})]")

        if cur_b and not prev_b and clicks:
            clicks[-1]["kind"] = "launcher_banner"
            last = clicks[-1]
            print(f"  -> Tagged Click #{last['index']} ({last['dev_x']},{last['dev_y']}) as LAUNCHER BANNER (pre-app).")

        if cur_p and not prev_p and clicks:
            clicks[-1]["kind"] = "app_popup"
            last = clicks[-1]
            print(f"  -> Tagged Click #{last['index']} ({last['dev_x']},{last['dev_y']}) as APP ANNOUNCEMENT POPUP.")

        if cur_r and not prev_r:
            break

        prev_l = cur_l
        prev_r = cur_r
        prev_b = cur_b
        prev_p = cur_p
        time.sleep(0.025)

    if not clicks:
        print("No left clicks captured.")
        return

    banner_clicks = [c for c in clicks if c["kind"] == "launcher_banner"]
    popup_clicks  = [c for c in clicks if c["kind"] == "app_popup"]
    core_clicks   = [c for c in clicks if c["kind"] == "normal"]

    banner_x = banner_clicks[0]["dev_x"] if banner_clicks else 0
    banner_y = banner_clicks[0]["dev_y"] if banner_clicks else 0

    # First normal click after banner (or first click overall) is treated as GREEN app launch
    launch_tap = core_clicks[0] if core_clicks else clicks[0]
    launch_x = launch_tap["dev_x"]
    launch_y = launch_tap["dev_y"]

    popup_x = popup_clicks[0]["dev_x"] if popup_clicks else 0
    popup_y = popup_clicks[0]["dev_y"] if popup_clicks else 0

    nav_and_qr = core_clicks[1:] if len(core_clicks) > 1 else core_clicks
    if len(nav_and_qr) >= 2:
        close_tap = nav_and_qr[-2]
        open_tap  = nav_and_qr[-1]
    elif len(nav_and_qr) == 1:
        close_tap = nav_and_qr[0]
        open_tap  = nav_and_qr[0]
    else:
        close_tap = launch_tap
        open_tap  = launch_tap

    payload = {
        "device_size": {"width": dev_w, "height": dev_h},
        "clicks": clicks,
        "launcher_banner_dismiss": {"x": banner_x, "y": banner_y} if banner_clicks else None,
        "launch_app": {"x": launch_x, "y": launch_y},
        "app_popup_dismiss": {"x": popup_x, "y": popup_y} if popup_clicks else None,
        "close_qr": {"x": close_tap["dev_x"], "y": close_tap["dev_y"]},
        "reopen_qr": {"x": open_tap["dev_x"], "y": open_tap["dev_y"]},
    }

    os.makedirs(os.path.dirname(OUT_JSON), exist_ok=True)
    with open(OUT_JSON, "w", encoding="utf-8") as f:
        json.dump(payload, f, indent=2)

    updated = update_ps1_defaults(
        banner_x, banner_y,
        launch_x, launch_y,
        popup_x, popup_y,
        close_tap["dev_x"], close_tap["dev_y"],
        open_tap["dev_x"], open_tap["dev_y"],
    )

    print(f"\nSaved {len(clicks)} clicks to {OUT_JSON}")
    print(f"  1) Launcher banner : ({banner_x}, {banner_y})")
    print(f"  2) Launch GREEN app: ({launch_x}, {launch_y})")
    print(f"  3) App popup       : ({popup_x}, {popup_y})")
    print(f"  4) Close / Re-open : ({close_tap['dev_x']}, {close_tap['dev_y']}) -> ({open_tap['dev_x']}, {open_tap['dev_y']})")
    print(f"Updated sync_acct4_loop.ps1 defaults: {updated}")

if __name__ == "__main__":
    main()