#!/usr/bin/env python3
"""Prepares a release: bumps the version, then zips, signs and describes the built app in an update feed.

Nothing is uploaded. Publishing is a separate, explicit step in docs/maintainers/releasing.md.
"""
import argparse
import plistlib
import re
import subprocess
import sys
from pathlib import Path
from xml.sax.saxutils import escape, quoteattr

ROOT = Path(__file__).resolve().parents[1]
INFO_PLIST = ROOT / "packaging/Info.plist"
ARCHIVE_NAME = "Smart-Researcher.zip"


def sparkle_tool(name: str) -> Path:
    return next((ROOT / ".build/sparkle").glob(f"*/bin/{name}"))


def version_tuple(version: str) -> tuple:
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        sys.exit(f"Version must look like 1.2.3, not {version!r}")
    return tuple(int(part) for part in version.split("."))


def bump(version: str):
    """Sets the visible version and raises the build number, which Sparkle compares."""
    info = plistlib.loads(INFO_PLIST.read_bytes())
    if version_tuple(version) <= version_tuple(info["CFBundleShortVersionString"]):
        sys.exit(f"{version} is not newer than {info['CFBundleShortVersionString']}")
    text = INFO_PLIST.read_text()
    text = re.sub(r"(<key>CFBundleShortVersionString</key>\s*<string>)[^<]*", rf"\g<1>{version}", text)
    text = re.sub(r"(<key>CFBundleVersion</key>\s*<string>)[^<]*",
                  rf"\g<1>{int(info['CFBundleVersion']) + 1}", text)
    INFO_PLIST.write_text(text)
    print(f"Version {version}, build {int(info['CFBundleVersion']) + 1}")


def sign(archive: Path, key_account: str | None, key_file: Path | None) -> str:
    """Returns the feed attributes sparkle:edSignature and length."""
    command = [str(sparkle_tool("sign_update"))]
    command += ["--ed-key-file", str(key_file)] if key_file else ["--account", key_account]
    return subprocess.run(command + [str(archive)], check=True, capture_output=True, text=True).stdout.strip()


def keychain_public_key(key_account: str) -> str:
    return subprocess.run([str(sparkle_tool("generate_keys")), "--account", key_account, "-p"],
                          check=True, capture_output=True, text=True).stdout.strip()


def write_feed(feed: Path, info: dict, download_url: str, signature_attributes: str):
    short_version = escape(info["CFBundleShortVersionString"])
    feed.write_text(f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel>
<title>Smart Researcher</title>
<item>
<title>Version {short_version}</title>
<sparkle:version>{escape(info["CFBundleVersion"])}</sparkle:version>
<sparkle:shortVersionString>{short_version}</sparkle:shortVersionString>
<sparkle:minimumSystemVersion>{escape(info["LSMinimumSystemVersion"])}</sparkle:minimumSystemVersion>
<enclosure url={quoteattr(download_url)} type="application/octet-stream" {signature_attributes}/>
</item>
</channel>
</rss>
""")


def package(app: Path, download_url: str, output: Path, feed: Path, key_account: str | None, key_file: Path | None):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if key_account and info.get("SUPublicEDKey") != keychain_public_key(key_account):
        sys.exit("The app's SUPublicEDKey does not match the signing key; installed copies would reject it")
    subprocess.run(["codesign", "--verify", "--strict", "--deep", str(app)], check=True)
    output.mkdir(parents=True, exist_ok=True)
    archive = output / ARCHIVE_NAME
    archive.unlink(missing_ok=True)
    subprocess.run(["ditto", "-c", "-k", "--keepParent", str(app), str(archive)], check=True)
    signature_attributes = sign(archive, key_account, key_file)
    if not re.fullmatch(r'sparkle:edSignature="[A-Za-z0-9+/=]+" length="\d+"', signature_attributes):
        sys.exit(f"Unexpected signing output: {signature_attributes}")
    feed.parent.mkdir(parents=True, exist_ok=True)
    write_feed(feed, info, download_url, signature_attributes)
    print(f"Signed {archive.relative_to(ROOT) if archive.is_relative_to(ROOT) else archive}, "
          f"version {info['CFBundleShortVersionString']} (build {info['CFBundleVersion']})")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    bump_command = commands.add_parser("bump")
    bump_command.add_argument("version")
    package_command = commands.add_parser("package")
    package_command.add_argument("--app", type=Path, required=True)
    package_command.add_argument("--download-url", required=True)
    package_command.add_argument("--output", type=Path, required=True)
    package_command.add_argument("--feed", type=Path, required=True)
    keys = package_command.add_mutually_exclusive_group(required=True)
    keys.add_argument("--key-account", help="login Keychain account holding the release key")
    keys.add_argument("--key-file", type=Path, help="disposable key file, for tests only")
    arguments = parser.parse_args()
    if arguments.command == "bump":
        bump(arguments.version)
    else:
        package(arguments.app, arguments.download_url, arguments.output, arguments.feed,
                arguments.key_account, arguments.key_file)


if __name__ == "__main__":
    main()
