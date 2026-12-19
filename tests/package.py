"""Verify the actual unzipped pilot including the complete file list."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
framework = "Contents/Frameworks/Sparkle.framework"
pinned = next((root / ".build/sparkle").glob("*/Sparkle.framework"))
archive = root / "dist/Smart-Researcher-Mac-pilot.zip"
expected = {
    "Contents/Info.plist",
    "Contents/Resources/AppIcon.icns",
    "Contents/Resources/Getting Started.pdf",
    "Contents/Resources/Sparkle License.txt",
    "Contents/MacOS/SmartResearcher",
    "Contents/Helpers/smart-researcher",
    "Contents/Helpers/PDFReader",
    "Contents/_CodeSignature/CodeResources",
}

with tempfile.TemporaryDirectory(dir=root / ".build") as work:
    subprocess.run(["ditto", "-x", "-k", archive, work], check=True)
    app = Path(work) / "Smart Researcher.app"
    if list(Path(work).iterdir()) != [app] or app.is_symlink():
        raise SystemExit("Unexpected top-level ZIP content")
    contents = list(app.rglob("*"))
    files = {str(p.relative_to(app)) for p in contents if p.is_file() and not p.is_symlink()}
    own_files = {name for name in files if not name.startswith(framework + "/")}
    if own_files != expected:
        raise SystemExit("Pilot file list changed. Inspect the package before updating the allowed files.")
    # Sparkle may only contain files from the pinned release; re-signing changes the binaries and signatures.
    for name in files - own_files:
        inside = name[len(framework) + 1:]
        if not (pinned / inside).is_file():
            raise SystemExit(f"Unexpected file in Sparkle: {inside}")
        is_signed_code = "_CodeSignature" in inside or inside.endswith(("/Autoupdate", "/Sparkle", "MacOS/Updater"))
        if not is_signed_code and (app / name).read_bytes() != (pinned / inside).read_bytes():
            raise SystemExit(f"Sparkle file differs from the pinned release: {inside}")
    for link in (p for p in contents if p.is_symlink()):
        target = link.resolve()
        if not str(link.relative_to(app)).startswith(framework + "/") or not target.is_relative_to(app / framework):
            raise SystemExit(f"Symlink outside the Sparkle framework: {link.relative_to(app)}")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    print("PASS: unzipped ad hoc pilot signature and contents")
