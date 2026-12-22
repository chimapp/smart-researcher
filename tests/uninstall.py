#!/usr/bin/env python3
"""Uses a copy of the app under its own bundle ID with updates on, then uninstalls it and looks for leftovers.

Only the test bundle ID and a disposable profile are touched. The app window appears briefly.
"""
import functools
import hashlib
import http.server
import os
import plistlib
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from hardening import DRIVER, ROOT, write_pdf  # noqa: E402

PACKAGED = ROOT / "dist/Smart Researcher.app"
WORK = ROOT / ".build/uninstall-test"
TEST_BUNDLE_ID = "local.smartresearcher.uninstalltest"
LIBRARY = Path.home() / "Library"
# Other apps' private data, which a search for our bundle ID must not wander into.
SKIPPED_FOLDERS = {"Containers", "Group Containers", "Mail", "Messages", "Safari", "Metadata", "Biome"}


def leftovers() -> list:
    found = []
    for folder in LIBRARY.iterdir():
        if folder.name in SKIPPED_FOLDERS or not folder.is_dir():
            continue
        try:
            found += [str(path.relative_to(LIBRARY)) for path in folder.glob("*") if TEST_BUNDLE_ID in path.name]
        except PermissionError:
            continue
    for name in ["DARWIN_USER_CACHE_DIR", "DARWIN_USER_TEMP_DIR"]:
        folder = Path(subprocess.run(["getconf", name], capture_output=True, text=True, check=True).stdout.strip())
        found += [str(path) for path in folder.glob(f"{TEST_BUNDLE_ID}*")]
    if subprocess.run(["defaults", "read", TEST_BUNDLE_ID], capture_output=True).returncode == 0:
        found.append(f"defaults domain {TEST_BUNDLE_ID}")
    return found


def quit_app():
    subprocess.run(
        ["xcrun", "swift", "-module-cache-path", str(ROOT / ".build/module-cache"), "-e",
         f'import AppKit; NSRunningApplication.runningApplications(withBundleIdentifier: "{TEST_BUNDLE_ID}")'
         ".forEach { _ = $0.terminate() }"], check=True, capture_output=True)


def main():
    if WORK.exists():
        shutil.rmtree(WORK)
    app = WORK / "Smart Researcher.app"
    shutil.copytree(PACKAGED, app, symlinks=True)
    info_file = app / "Contents/Info.plist"
    info = plistlib.loads(info_file.read_bytes())
    info["CFBundleIdentifier"] = TEST_BUNDLE_ID
    assert info.get("SUPublicEDKey"), "build with update settings so Sparkle's leftovers are exercised"
    info_file.write_bytes(plistlib.dumps(info))
    subprocess.run(["codesign", "--force", "--sign", "-", str(app)], check=True, capture_output=True)

    library = WORK / "Library folder"
    write_pdf(library / "Notes.pdf", ["Estuaries mix fresh and salt water."])
    original = hashlib.sha256((library / "Notes.pdf").read_bytes()).hexdigest()
    profile = WORK / "profile"
    environment = dict(os.environ, SR_TEST_HOME=str(profile),
                       SR_TEST_READER=str(app / "Contents/Helpers/PDFReader"))
    subprocess.run([DRIVER, "select", library], env=environment, check=True, capture_output=True)
    subprocess.run([DRIVER, "scan", library], env=environment, check=True, capture_output=True)

    served = WORK / "served"
    served.mkdir()
    (served / "appcast.xml").write_text(
        '<?xml version="1.0"?><rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/'
        'sparkle"><channel><title>Smart Researcher</title></channel></rss>')
    handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(served))
    handler.log_message = lambda *arguments: None
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    environment["SR_TEST_UPDATE_FEED"] = f"http://127.0.0.1:{server.server_address[1]}/appcast.xml"
    executable = str(app / "Contents/MacOS/SmartResearcher")
    try:
        process = subprocess.Popen([executable], env=environment,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(15)
        quit_app()
        process.wait(timeout=30)
        before = leftovers()
        assert any("Preferences" in path for path in before) and any("Caches" in path for path in before), (
            f"ordinary use should leave preferences and caches to clean up: {before}")

        process = subprocess.Popen([executable], env=dict(environment, SR_TEST_UNINSTALL="1"),
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        process.wait(timeout=90)
        deadline = time.time() + 30
        while (leftovers() or profile.exists()) and time.time() < deadline:
            time.sleep(1)
    finally:
        server.shutdown()

    assert not profile.exists(), "the index folder was not removed"
    assert not leftovers(), f"left behind: {leftovers()}"
    assert hashlib.sha256((library / "Notes.pdf").read_bytes()).hexdigest() == original
    print(f"PASS: uninstall removes the index, preferences, caches and update downloads "
          f"({len(before)} locations after normal use) and keeps the researcher's files")


if __name__ == "__main__":
    main()
