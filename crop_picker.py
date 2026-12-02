import json
import os
import re
import subprocess
import tempfile
import tkinter as tk
from tkinter import filedialog, messagebox

FULL_IMG = r"C:\qr-relay\cache\full_screen.png"
FALLBACK_IMG = r"C:\qr-relay\cache\acct_4.png"
CONFIG_PATH = r"C:\qr-relay\crop_config.json"
SCRIPT_PATH = r"C:\qr-relay\fetch_acct4.ps1"
PREFERRED_SERIAL = "127.0.0.1:5561"
PNG_MAGIC = b"\x89PNG\r\n\x1a\n"


def find_adb():
    candidates = [
        r"D:\LDPlayer\LDPlayer9\adb.exe",
        r"C:\LDPlayer\LDPlayer9\adb.exe",
        r"D:\LDPlayer\LDPlayer4.0\adb.exe",
        r"C:\LDPlayer\LDPlayer4.0\adb.exe",
        r"C:\Program Files\LDPlayer\LDPlayer9\adb.exe",
    ]
    for p in candidates:
        if os.path.exists(p):
            return p
    return "adb"


def run_cmd(args, timeout=15):
    return subprocess.run(
        args,
        capture_output=True,
        timeout=timeout,
    )


def list_connected_devices(adb):
    devices = []
    try:
        res = run_cmd([adb, "devices"], timeout=10)
        out = (res.stdout or b"").decode("utf-8", errors="replace")
        for line in out.splitlines()[1:]:
            parts = line.strip().split()
            if len(parts) >= 2 and parts[1] == "device":
                devices.append(parts[0])
    except Exception:
        pass
    return devices


def resolve_adb_target(adb):
    # Try connecting preferred serial first
    try:
        run_cmd([adb, "connect", PREFERRED_SERIAL], timeout=8)
    except Exception:
        pass

    devices = list_connected_devices(adb)
    if PREFERRED_SERIAL in devices:
        return PREFERRED_SERIAL, devices
    if devices:
        return devices[0], devices

    # Self-heal ADB server once if no devices are visible
    try:
        run_cmd([adb, "kill-server"], timeout=8)
        run_cmd([adb, "start-server"], timeout=10)
        run_cmd([adb, "connect", PREFERRED_SERIAL], timeout=8)
    except Exception:
        pass

    devices = list_connected_devices(adb)
    if PREFERRED_SERIAL in devices:
        return PREFERRED_SERIAL, devices
    if devices:
        return devices[0], devices
    return None, devices


def is_valid_png(path):
    try:
        if not os.path.exists(path) or os.path.getsize(path) < 64:
            return False
        with open(path, "rb") as f:
            return f.read(8) == PNG_MAGIC
    except Exception:
        return False


def atomic_write_text(path, text, encoding="utf-8"):
    parent = os.path.dirname(path)
    if parent:
        os.makedirs(parent, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(prefix=".tmp_", dir=parent or ".")
    os.close(fd)
    try:
        with open(tmp_path, "w", encoding=encoding, newline="\n") as f:
            f.write(text)
        os.replace(tmp_path, path)
    finally:
        if os.path.exists(tmp_path):
            try:
                os.remove(tmp_path)
            except Exception:
                pass


def atomic_write_bytes(path, data):
    parent = os.path.dirname(path)
    if parent:
        os.makedirs(parent, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(prefix=".tmp_", dir=parent or ".")
    os.close(fd)
    try:
        with open(tmp_path, "wb") as f:
            f.write(data)
        os.replace(tmp_path, path)
    finally:
        if os.path.exists(tmp_path):
            try:
                os.remove(tmp_path)
            except Exception:
                pass


class CropPicker:
    def __init__(self, root):
        self.root = root
        self.root.title("QR Crop Picker")
        self.root.resizable(False, False)

        self.orig_img = None
        self.disp_img = None
        self.w = 540
        self.h = 960
        self.scale = 1.0
        self.start_x = None
        self.start_y = None
        self.rect_id = None
        self.crop_box = None

        self.canvas = tk.Canvas(
            root,
            width=540,
            height=720,
            bg="#222222",
            highlightthickness=1,
            highlightbackground="#666666",
            cursor="crosshair",
        )
        self.canvas.pack(padx=8, pady=(8, 4))
        self.img_item = self.canvas.create_image(0, 0, anchor="nw")

        self.status_var = tk.StringVar(value="Initializing...")
        tk.Label(root, textvariable=self.status_var, font=("Consolas", 9), wraplength=560, justify="center").pack(pady=(2, 4))

        self.info_var = tk.StringVar(value="Drag a box around the QR code only")
        tk.Label(root, textvariable=self.info_var, font=("Consolas", 10, "bold")).pack(pady=(0, 6))

        bf = tk.Frame(root)
        bf.pack(pady=(0, 10))
        tk.Button(bf, text="Pull Full Screen via ADB", command=self.pull_full_screen, padx=8, pady=6).pack(side="left", padx=3)
        tk.Button(bf, text="Load PNG...", command=self.load_png_file, padx=8, pady=6).pack(side="left", padx=3)
        tk.Button(bf, text="Save and Update ps1", command=self.save_and_update, padx=10, pady=6).pack(side="left", padx=3)
        tk.Button(bf, text="Reset", command=self.reset_box, padx=8, pady=6).pack(side="left", padx=3)

        self.canvas.bind("<ButtonPress-1>", self.on_press)
        self.canvas.bind("<B1-Motion>", self.on_drag)
        self.canvas.bind("<ButtonRelease-1>", self.on_release)

        initial = self._pick_initial_image()
        if initial:
            self._load_image_safe(initial)
        else:
            self.status_var.set("No valid PNG found yet. Click 'Pull Full Screen via ADB' or 'Load PNG...'.")

        self._load_existing_config()

    def _pick_initial_image(self):
        for p in [FULL_IMG, FALLBACK_IMG]:
            if is_valid_png(p):
                return p
        return None

    def _make_display_image(self, orig_img, w, h):
        max_h = 720.0
        max_w = 560.0
        scale = min(1.0, max_h / max(1, h), max_w / max(1, w))
        # Use integer/rational zoom/subsample cleanly for Tk PhotoImage
        if scale < 0.999:
            denom = max(2, int(round(1.0 / scale)))
            disp = orig_img.subsample(denom, denom)
            actual_scale = 1.0 / denom
        else:
            disp = orig_img
            actual_scale = 1.0
        return disp, actual_scale

    def _load_image_safe(self, path):
        if not is_valid_png(path):
            messagebox.showwarning("Invalid PNG", f"File is not a valid PNG image:\n{path}")
            return False
        try:
            img = tk.PhotoImage(file=path)
            w, h = img.width(), img.height()
            if w <= 0 or h <= 0:
                raise ValueError("Image has zero width or height.")
            disp, scale = self._make_display_image(img, w, h)
            self.orig_img = img
            self.disp_img = disp
            self.w, self.h = w, h
            self.scale = scale
            self.canvas.config(width=disp.width(), height=disp.height())
            self.canvas.itemconfig(self.img_item, image=self.disp_img)

            if w < 400 or h < 700:
                self.status_var.set(
                    f"Loaded {os.path.basename(path)} ({w}x{h}) — looks already cropped! "
                    "Click 'Pull Full Screen via ADB' for full screen."
                )
            else:
                self.status_var.set(f"Loaded {os.path.basename(path)} ({w}x{h}) full capture.")
            self.reset_box()
            return True
        except Exception as e:
            messagebox.showerror("Image Load Error", f"Could not display image:\n{e}")
            return False

    def _load_existing_config(self):
        if not os.path.exists(CONFIG_PATH):
            return
        try:
            with open(CONFIG_PATH, "r", encoding="utf-8-sig") as f:
                cfg = json.load(f)
            x = max(0, min(int(cfg["x"]), max(0, self.w - 1)))
            y = max(0, min(int(cfg["y"]), max(0, self.h - 1)))
            bw = max(1, min(int(cfg["width"]), self.w - x))
            bh = max(1, min(int(cfg["height"]), self.h - y))
            self.crop_box = (x, y, bw, bh)
            self._draw_box(*self.crop_box)
            self.info_var.set(self._format_box())
        except Exception:
            pass

    def load_png_file(self):
        p = filedialog.askopenfilename(
            title="Select Screenshot PNG",
            initialdir=r"C:\qr-relay\cache" if os.path.exists(r"C:\qr-relay\cache") else r"C:\qr-relay",
            filetypes=[("PNG Images", "*.png"), ("All Files", "*.*")],
        )
        if p:
            self._load_image_safe(p)

    def pull_full_screen(self):
        self.status_var.set("Checking ADB devices and capturing screen...")
        self.root.update()
        adb = find_adb()

        try:
            serial, devices = resolve_adb_target(adb)
            if not serial:
                messagebox.showerror(
                    "No ADB Device Found",
                    "No active LDPlayer / ADB device was detected.\n\n"
                    "1. Open LDPlayer manually (avoid Run as Administrator).\n"
                    "2. Enable ADB debugging in LDPlayer settings if disabled.\n"
                    "3. Click 'Pull Full Screen via ADB' again.",
                )
                self.status_var.set("No ADB device found. Start LDPlayer and retry.")
                return

            raw_png = None
            errors = []

            # Method 1: screencap to /sdcard/full_cap.png + adb pull
            try:
                cap = run_cmd([adb, "-s", serial, "shell", "screencap -p /sdcard/full_cap.png"], timeout=15)
                if cap.returncode == 0:
                    pull = run_cmd([adb, "-s", serial, "pull", "/sdcard/full_cap.png", FULL_IMG], timeout=15)
                    run_cmd([adb, "-s", serial, "shell", "rm -f /sdcard/full_cap.png"], timeout=8)
                    if pull.returncode == 0 and is_valid_png(FULL_IMG):
                        with open(FULL_IMG, "rb") as f:
                            raw_png = f.read()
                    else:
                        errors.append((pull.stderr or b"").decode("utf-8", errors="replace").strip() or "pull failed")
                else:
                    errors.append((cap.stderr or b"").decode("utf-8", errors="replace").strip() or "screencap shell failed")
            except Exception as e:
                errors.append(str(e))

            # Method 2: fallback to exec-out screencap -p
            if raw_png is None:
                try:
                    eo = run_cmd([adb, "-s", serial, "exec-out", "screencap", "-p"], timeout=15)
                    if eo.returncode == 0 and eo.stdout and eo.stdout.startswith(PNG_MAGIC):
                        raw_png = eo.stdout
                    else:
                        errors.append((eo.stderr or b"").decode("utf-8", errors="replace").strip() or "exec-out invalid PNG")
                except Exception as e:
                    errors.append(str(e))

            if not raw_png:
                messagebox.showerror(
                    "Capture Failed",
                    f"Could not capture screen from '{serial}'.\n"
                    f"Connected devices: {devices}\n\nDetails:\n" + "\n".join(errors),
                )
                self.status_var.set(f"Capture failed on {serial}.")
                return

            atomic_write_bytes(FULL_IMG, raw_png)
            if self._load_image_safe(FULL_IMG):
                note = "" if serial == PREFERRED_SERIAL else f" (using {serial} instead of {PREFERRED_SERIAL})"
                messagebox.showinfo("Captured", f"Loaded full screen ({self.w}x{self.h}){note}.\nDrag a box around the QR code.")

        except subprocess.TimeoutExpired:
            messagebox.showerror("ADB Timeout", "ADB timed out while communicating with the emulator.")
            self.status_var.set("ADB command timed out.")
        except OSError as e:
            messagebox.showerror("OS Error", f"{e}\n\nMake sure LDPlayer is running normally.")
            self.status_var.set("OS error running ADB.")
        except Exception as e:
            messagebox.showerror("Unexpected Error", str(e))
            self.status_var.set("Error during capture.")

    def _format_box(self):
        if not self.crop_box:
            return "Drag a box around the QR code only"
        x, y, w, h = self.crop_box
        return f"X={x}, Y={y}, Width={w}, Height={h}  |  Bottom Y+H={y + h}"

    def _draw_box(self, x, y, w, h):
        if self.rect_id:
            self.canvas.delete(self.rect_id)
            self.rect_id = None
        x1 = x * self.scale
        y1 = y * self.scale
        x2 = (x + w) * self.scale
        y2 = (y + h) * self.scale
        self.rect_id = self.canvas.create_rectangle(x1, y1, x2, y2, outline="#00c853", width=2)

    def on_press(self, event):
        if self.orig_img is None:
            return
        self.start_x = max(0, min(event.x, self.disp_img.width()))
        self.start_y = max(0, min(event.y, self.disp_img.height()))
        if self.rect_id:
            self.canvas.delete(self.rect_id)
            self.rect_id = None

    def on_drag(self, event):
        if self.orig_img is None or self.start_x is None:
            return
        cur_x = max(0, min(event.x, self.disp_img.width()))
        cur_y = max(0, min(event.y, self.disp_img.height()))
        if self.rect_id:
            self.canvas.delete(self.rect_id)
        self.rect_id = self.canvas.create_rectangle(
            self.start_x, self.start_y, cur_x, cur_y, outline="#00c853", width=2
        )

        x1, x2 = sorted([self.start_x, cur_x])
        y1, y2 = sorted([self.start_y, cur_y])

        ox1 = max(0, min(int(round(x1 / self.scale)), self.w - 1))
        oy1 = max(0, min(int(round(y1 / self.scale)), self.h - 1))
        ox2 = max(ox1 + 1, min(int(round(x2 / self.scale)), self.w))
        oy2 = max(oy1 + 1, min(int(round(y2 / self.scale)), self.h))

        self.crop_box = (ox1, oy1, ox2 - ox1, oy2 - oy1)
        self.info_var.set(self._format_box())

    def on_release(self, event):
        self.on_drag(event)
        if self.crop_box and (self.crop_box[2] < 5 or self.crop_box[3] < 5):
            self.reset_box()

    def reset_box(self):
        self.crop_box = None
        if self.rect_id:
            self.canvas.delete(self.rect_id)
            self.rect_id = None
        self.info_var.set(self._format_box())

    def _read_existing_ps1(self):
        if not os.path.exists(SCRIPT_PATH):
            return None
        for enc in ("utf-8-sig", "utf-8", "cp1252", "latin-1"):
            try:
                with open(SCRIPT_PATH, "r", encoding=enc) as f:
                    return f.read()
            except Exception:
                continue
        return None

    def update_ps1(self, x, y, w, h):
        rect_line = f"$cropRect = New-Object System.Drawing.Rectangle({x}, {y}, {w}, {h})"
        crop_block = (
            "\n# Crop to QR box only\n"
            "Add-Type -AssemblyName System.Drawing\n"
            '$tmpCrop = "$outPng.tmp.png"\n'
            "$srcImg = [System.Drawing.Image]::FromFile($outPng)\n"
            "try {\n"
            f"    {rect_line}\n"
            "    $cropBmp = $srcImg.Clone($cropRect, $srcImg.PixelFormat)\n"
            "    try {\n"
            "        $cropBmp.Save($tmpCrop, [System.Drawing.Imaging.ImageFormat]::Png)\n"
            "    } finally {\n"
            "        $cropBmp.Dispose()\n"
            "    }\n"
            "} finally {\n"
            "    $srcImg.Dispose()\n"
            "}\n"
            "if (Test-Path $tmpCrop) { Move-Item -Path $tmpCrop -Destination $outPng -Force }\n"
        )

        existing = self._read_existing_ps1()
        if existing is None:
            starter = (
                '$outPng = "C:\\qr-relay\\cache\\acct_4.png"\n'
                'if (-not (Test-Path $outPng)) { Write-Error "Missing $outPng"; exit 1 }\n'
                + crop_block
            )
            atomic_write_text(SCRIPT_PATH, starter, encoding="utf-8-sig")
            return "created new fetch_acct4.ps1"

        pattern = r"\$cropRect\s*=\s*New-Object\s+System\.Drawing\.Rectangle\([^)]+\)"
        if re.search(pattern, existing):
            updated = re.sub(pattern, rect_line, existing)
            action = "updated existing Rectangle in fetch_acct4.ps1"
        else:
            anchor = "& $adb -s $serial pull /sdcard/qr.png $outPng"
            if anchor in existing:
                updated = existing.replace(anchor, anchor + "\n" + crop_block, 1)
            else:
                updated = existing + "\n" + crop_block
            action = "appended crop block to fetch_acct4.ps1"

        atomic_write_text(SCRIPT_PATH, updated, encoding="utf-8-sig")
        return action

    def save_and_update(self):
        if not self.crop_box:
            messagebox.showwarning("No Box Selected", "Drag a rectangle around the QR code first.")
            return
        x, y, w, h = self.crop_box
        try:
            payload = json.dumps({"x": int(x), "y": int(y), "width": int(w), "height": int(h)}, indent=2)
            atomic_write_text(CONFIG_PATH, payload, encoding="utf-8")
            action = self.update_ps1(x, y, w, h)
            messagebox.showinfo(
                "Saved",
                f"Saved {CONFIG_PATH}:\nX={x}, Y={y}, Width={w}, Height={h}\n\nResult: {action}",
            )
            self.root.destroy()
        except Exception as e:
            messagebox.showerror("Save Failed", f"Could not save crop settings:\n{e}")


if __name__ == "__main__":
    try:
        root = tk.Tk()
        CropPicker(root)
        root.mainloop()
    except Exception as e:
        print("Fatal error starting CropPicker:", e)