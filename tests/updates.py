#!/usr/bin/env python3
"""Installs version 1 of the packaged app, serves a signed version 2 from localhost and checks the update.

Uses a disposable EdDSA key, a separate bundle identifier and an isolated profile, so no live settings,
keys or data are touched. The app window appears briefly while the test runs.
"""
import functools
import http.server
import os
import plistlib
import re
import shutil
import subprocess
import tempfile
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PACKAGED = ROOT / "dist/Smart Researcher.app"
# Outside the project: macOS holds an installer that works in Documents until someone allows it.
WORK = Path(tempfile.gettempdir()).resolve() / "smart-researcher-update-test"
TEST_BUNDLE_ID = "local.smartresearcher.updatetest"


def disposable_key_pair():
    script = (
        "import CryptoKit; let key = Curve25519.Signing.PrivateKey(); "
        "print(key.rawRepresentation.base64EncodedString()); "
        "print(key.publicKey.rawRepresentation.base64EncodedString())"
    )
    output = subprocess.run(
        ["xcrun", "swift", "-module-cache-path", str(ROOT / ".build/module-cache"), "-e", script],
        check=True, capture_output=True, text=True).stdout.split()
    return output[0], output[1]


def make_version(target: Path, build: int, public_key: str):
    shutil.copytree(PACKAGED, target, symlinks=True)
    info_file = target / "Contents/Info.plist"
    info = plistlib.loads(info_file.read_bytes())
    info.update({
        "CFBundleIdentifier": TEST_BUNDLE_ID,
        "CFBundleVersion": str(build),
        "CFBundleShortVersionString": f"0.{build}.0",
        "SUPublicEDKey": public_key,
        "SUEnableAutomaticChecks": True,
        "SUAutomaticallyUpdate": True,
    })
    info_file.write_bytes(plistlib.dumps(info))
    subprocess.run(["codesign", "--force", "--sign", "-", str(target)], check=True, capture_output=True)


def bundle_version(app: Path) -> str:
    return plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleVersion"]


def installer_running() -> bool:
    """Sparkle's installer runs as Autoupdate with the bundle ID as its first argument."""
    return subprocess.run(["pgrep", "-f", f"Autoupdate {TEST_BUNDLE_ID}"], capture_output=True).returncode == 0


def wait_for_installer_to_finish(timeout_seconds: int):
    deadline = time.time() + timeout_seconds
    while installer_running():
        assert time.time() < deadline, "Sparkle's installer did not finish"
        time.sleep(1)


def reset_updater_state():
    """A previous run's installer or staged download must not act on this run's copy."""
    wait_for_installer_to_finish(300)
    subprocess.run(["defaults", "delete", TEST_BUNDLE_ID], capture_output=True)
    shutil.rmtree(Path.home() / "Library/Caches" / TEST_BUNDLE_ID, ignore_errors=True)


def run_installed(app: Path, feed_url: str, profile: Path, requests: list, wait_seconds: int) -> bool:
    """Runs the installed copy until the update is downloaded and staged, quits it, and reports whether
    version 3 replaced it once Sparkle's installer has exited."""
    reset_updater_state()
    requests.clear()
    environment = dict(os.environ, SR_TEST_HOME=str(profile), SR_TEST_UPDATE_FEED=feed_url)
    process = subprocess.Popen(
        [str(app / "Contents/MacOS/SmartResearcher")], env=environment,
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    deadline = time.time() + wait_seconds
    while time.time() < deadline and not any(path.endswith(".zip") for path in requests):
        time.sleep(1)
    assert any(path.endswith(".zip") for path in requests), "the app never downloaded the update"
    # Sparkle extracts and checks the download, then its installer waits for the app to quit.
    staging_deadline = time.time() + 60
    while time.time() < staging_deadline and not installer_running():
        time.sleep(1)
    time.sleep(5)
    process.terminate()
    process.wait(timeout=10)
    wait_for_installer_to_finish(300)
    return bundle_version(app) == "3"


def main():
    if WORK.exists():
        shutil.rmtree(WORK)
    served = WORK / "served"
    served.mkdir(parents=True)
    private_key, public_key = disposable_key_pair()
    key_file = WORK / "disposable-ed25519.key"
    key_file.write_text(private_key)

    requests = []

    class RecordingHandler(http.server.SimpleHTTPRequestHandler):
        def log_message(self, *arguments):
            requests.append(self.path)

    handler = functools.partial(RecordingHandler, directory=str(served))
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        # The release script packages, signs and describes version 3, exactly as for a real release.
        make_version(WORK / "v3/Smart Researcher.app", 3, public_key)
        subprocess.run(
            ["python3", str(ROOT / "scripts/release.py"), "package", "--app", str(WORK / "v3/Smart Researcher.app"),
             "--download-url", f"http://127.0.0.1:{port}/Smart-Researcher.zip", "--output", str(served),
             "--feed", str(served / "appcast.xml"), "--key-file", str(key_file)], check=True)
        # A feed whose archive signature does not match must leave version 2 in place.
        feed = (served / "appcast.xml").read_text()
        (served / "forged.xml").write_text(
            re.sub(r'sparkle:edSignature="[^"]+"', 'sparkle:edSignature="' + "A" * 86 + '=="', feed))
        installed = WORK / "Applications/Smart Researcher.app"
        make_version(installed, 2, public_key)
        replaced = run_installed(installed, f"http://127.0.0.1:{port}/forged.xml", WORK / "profile-forged", requests, 25)
        assert not replaced and bundle_version(installed) == "2", "an update with a bad signature was installed"

        replaced = run_installed(installed, f"http://127.0.0.1:{port}/appcast.xml", WORK / "profile", requests, 90)
        assert replaced, "version 2 did not install the signed version 3 after quitting"
    finally:
        server.shutdown()

    helper = installed / "Contents/Helpers/smart-researcher"
    assert helper.is_file(), "the helper path ChatGPT uses must survive the update"
    subprocess.run(["codesign", "--verify", "--strict", "--deep", str(installed)], check=True)
    attributes = subprocess.run(["xattr", str(installed)], capture_output=True, text=True).stdout
    assert "com.apple.quarantine" not in attributes, "the updated app must not need Open Anyway again"
    reset_updater_state()
    shutil.rmtree(WORK)
    print("PASS: signed update installs in place, keeps the helper path, rejects a forged signature")


if __name__ == "__main__":
    main()
