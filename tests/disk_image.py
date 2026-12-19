"""Verify the download disk image: the signed app, an Applications link and the window layout files."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
image = root / "dist/Smart-Researcher.dmg"

with tempfile.TemporaryDirectory(dir=root / ".build") as mount_point:
    subprocess.run(["hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount_point, image],
                   check=True, capture_output=True)
    try:
        volume = Path(mount_point)
        visible = sorted(name for name in os.listdir(volume) if not name.startswith("."))
        if visible != ["Applications", "Smart Researcher.app"]:
            raise SystemExit(f"Unexpected disk image content: {visible}")
        if os.readlink(volume / "Applications") != "/Applications":
            raise SystemExit("Applications is not a link to /Applications")
        if not (volume / ".DS_Store").is_file() or not (volume / ".background.tiff").is_file():
            raise SystemExit("The window layout is missing")
        subprocess.run(["codesign", "--verify", "--deep", "--strict", volume / "Smart Researcher.app"], check=True)
        built = subprocess.run(["diff", "-r", root / "dist/Smart Researcher.app", volume / "Smart Researcher.app"],
                               capture_output=True, text=True)
        if built.returncode != 0:
            raise SystemExit("The app in the disk image differs from the built app")
    finally:
        subprocess.run(["hdiutil", "detach", mount_point], check=True, capture_output=True)
print("PASS: disk image holds the signed app, an Applications link and its window layout")
