"""Validate the work queue, source boundaries and local documentation links."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parents[1]
GATES = [f"P{i:02}" for i in range(10)]
GUIDES = {"docs/mac-quick-start.pdf"}


def validate(tasks, release=False):
    if not isinstance(tasks, list) or [t["id"] for t in tasks] != GATES:
        raise ValueError("Expected each release gate P00 through P09 exactly once, in order")
    active = 0
    unfinished = []
    for task in tasks:
        key, state = task["id"], task["status"]
        if not task["title"].strip() or not task["accept"].strip():
            raise ValueError(f"{key} needs a title and acceptance criteria")
        if state not in {"pending", "active", "blocked", "done"}:
            raise ValueError(f"{key} unknown status")
        if (state == "blocked") != bool(task.get("blocker", "").strip()):
            raise ValueError(f"{key} only blocked tasks must have a blocker")
        active += state == "active"
        if state == "done":
            if not isinstance(task.get("result"), str) or not task["result"].strip():
                raise ValueError(f"{key} needs a result describing what was verified")
        else:
            unfinished.append(key)
    if active > 1:
        raise ValueError("Keep only one task active")
    if release and unfinished:
        raise ValueError("Release incomplete. Open gates " + ", ".join(unfinished))


def private(name):
    if name in GUIDES:
        return False
    path = Path(name.lower())
    return (bool({".local", ".build", "dist"}.intersection(path.parts))
            or path.name == ".env" or (path.name.startswith(".env.") and path.name != ".env.example")
            or any(part.endswith(".app") for part in path.parts)
            or bool(re.search(r"\.(sqlite\w*|db)(-|$)|\.(pdf|epub|mobi|pem|p8|p12|cer|key|"
                              r"mobileprovision|provisionprofile|zip|dmg|log)$", path.name)))


def check_sources():
    output = subprocess.check_output([ROOT / "scripts/project-git", "ls-files", "-co",
                                      "--exclude-standard", "-z"], cwd=ROOT)
    paths = set(output.decode().split("\0")) - {""}
    for name in sorted(paths):
        if private(name):
            raise ValueError(f"Private or generated file in source set: {name}")
        if not name.endswith(".md") or not (ROOT / name).is_file():
            continue
        doc = ROOT / name
        for link in re.findall(r"\]\(([^)\s]+)\)", doc.read_text()):
            url = urlsplit(link)
            if url.scheme or url.netloc or not url.path:
                continue
            target = (doc.parent / unquote(url.path)).resolve()
            if ROOT not in target.parents or target.relative_to(ROOT).as_posix() not in paths or not target.exists():
                raise ValueError(f"{name} broken or untracked local link {link}")
    print(f"PASS: queue, source policy and local Markdown links ({len(paths)} paths)")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("status", "check", "release"))
    action = parser.parse_args().action
    tasks = json.loads((ROOT / "harness/tasks.json").read_text())
    validate(tasks, release=action == "release")
    if action != "status":
        check_sources()
        return
    for task in tasks:
        print(f"{task['id']}  {task['status']:8}  {task['title']}")
        if task.get("blocker"):
            print("              " + task["blocker"])
    for state in ("active", "pending"):
        for task in tasks:
            if task["status"] == state:
                print("\nNext", task["id"], task["accept"])
                return
    print("\nResolve remaining blockers or run make release-check.")


if __name__ == "__main__":
    try:
        main()
    except (KeyError, ValueError, OSError, AttributeError, TypeError, subprocess.CalledProcessError) as exc:
        sys.exit(f"Harness failed: {exc}")
