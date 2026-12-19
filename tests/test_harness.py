import copy
import json
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import harness


class WorkflowTests(unittest.TestCase):
    def setUp(self):
        self.queue = json.loads((ROOT / "harness/tasks.json").read_text())

    def test_duplicate_or_missing_gate(self):
        for invalid in [self.queue + [self.queue[0]], self.queue[:-1], []]:
            with self.assertRaises(ValueError):
                harness.validate(invalid)

    def test_done_needs_result(self):
        for result in ["", "   ", None]:
            self.queue[0].update(status="done", result=result)
            with self.assertRaises(ValueError):
                harness.validate(self.queue)

    def test_single_focus_and_blockers(self):
        for status in ["active", "blocked", "unknown"]:
            tasks = copy.deepcopy(self.queue)
            for item in tasks[:2]:
                item.update(status=status, blocker="")
            with self.assertRaises(ValueError):
                harness.validate(tasks)

    def test_release_gate(self):
        for task in self.queue:
            task.update(status="done", result="Verified.", blocker="")
        harness.validate(self.queue, release=True)
        self.queue[-1].update(status="pending")
        harness.validate(self.queue)
        with self.assertRaises(ValueError):
            harness.validate(self.queue, release=True)

    def test_data_policy(self):
        for path in ["docs/private.PDF", "temp/data.sqlite-wal", ".local/repository/HEAD",
                     "private.key", "Sources/secret.epub", "dist/pilot.zip", ".env"]:
            self.assertTrue(harness.private(path), path)
        self.assertFalse(harness.private("docs/mac-quick-start.pdf"))
