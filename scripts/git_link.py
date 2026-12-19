"""Attach this workspace's existing Git metadata from a writable terminal."""
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
pointer = root / ".git"
repo = root / ".local/repository"
if pointer.exists() or pointer.is_symlink():
    print("Existing .git left untouched.")
elif (repo / "HEAD").is_file() and not repo.is_symlink():
    top = subprocess.check_output(["git", "--git-dir", str(repo), "rev-parse", "--show-toplevel"],
                                  cwd=root, text=True).strip()
    if Path(top).resolve() != root:
        raise SystemExit("Separate Git metadata belongs to another working tree.")
    with pointer.open("x") as stream:
        stream.write("gitdir: .local/repository\n")
else:
    raise SystemExit("No separate repository found. Use git init -b main for a fresh source copy.")
subprocess.run(["git", "status", "--short", "--branch"], cwd=root, check=True)
