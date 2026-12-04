"""Exercise the explicit no-highlight exception and retained archive rules."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


CHECKER = Path(__file__).with_name("check_release_notes_archive.py")


class ReleaseNotesExemptionTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.repo = Path(self.scratch.name)
        self.git("init", "-q")
        (self.repo / "Resources").mkdir()
        (self.repo / "Sources").mkdir()
        self.entries = [{
            "id": "pending", "marketingVersion": "0.1.0",
            "highlights": [{"id": "example", "symbol": "info.circle",
                            "title": "Example", "detail": "Existing pending highlight."}],
        }]
        self.write_notes()
        (self.repo / "Sources/Example.swift").write_text("// initial\n")
        self.base = self.commit("Initial fixture")

    def git(self, *args):
        return subprocess.check_output(
            ["git", "-C", str(self.repo), "-c", "user.name=Fixture",
             "-c", "user.email=fixture@example.invalid", *args], text=True).strip()

    def commit(self, message):
        self.git("add", ".")
        self.git("commit", "--allow-empty", "-qm", message)
        return self.git("rev-parse", "HEAD")

    def write_notes(self):
        (self.repo / "Resources/HarklightReleaseNotes.json").write_text(
            json.dumps({"entries": self.entries}))

    def check(self, *, message_head=None, prepare=False):
        env = dict(os.environ)
        env.pop("HARKLIGHT_RELEASE_NOTES_HEAD_COMMIT", None)
        if message_head:
            env["HARKLIGHT_RELEASE_NOTES_HEAD_COMMIT"] = message_head
        return subprocess.run(
            ["python3", str(CHECKER), "--repo", str(self.repo), "--commit", "HEAD",
             *(["--prepare-archive"] if prepare else [])],
            env=env, text=True, capture_output=True)

    def change_source(self):
        (self.repo / "Sources/Example.swift").write_text("// changed fixture\n")

    def test_source_change_still_requires_fresh_highlights_without_a_reason(self):
        self.change_source()
        self.commit("Change fixture\n\nNo-Whats-New:   ")
        result = self.check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unchanged text", result.stderr)

    def test_nonempty_trailer_exempts_source_change_and_logs_reason(self):
        self.change_source()
        self.commit("Change fixture\n\nNo-Whats-New: DEBUG-only fixture")
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("No in-app What's New required: DEBUG-only fixture", result.stdout)

    def test_pr_head_trailer_is_used_for_synthetic_merge_checkout(self):
        self.change_source()
        pr_head = self.commit("Change fixture\n\nNo-Whats-New: Isolated test data")
        self.git("checkout", "-q", "--detach", self.base)
        self.git("merge", "--no-ff", "-qm", "Synthetic merge without a trailer", pr_head)
        result = self.check(message_head=pr_head)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Isolated test data", result.stdout)

    def test_main_merge_retains_the_merged_pr_head_exception(self):
        self.change_source()
        pr_head = self.commit("Change fixture\n\nNo-Whats-New: Isolated test data")
        self.git("checkout", "-q", "--detach", self.base)
        self.git("merge", "--no-ff", "-qm", "Merge fixture PR", pr_head)
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Isolated test data", result.stdout)

    def test_exception_does_not_allow_multiple_pending_entries(self):
        self.entries.append(dict(self.entries[0], id="second-pending"))
        self.write_notes()
        self.commit("Change fixture\n\nNo-Whats-New: Test-only")
        result = self.check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("at most one pending", result.stderr)

    def test_exception_does_not_allow_invalid_stamped_build_numbers(self):
        self.entries.append(dict(self.entries[0], id="released", testFlightBuildNumber=0))
        self.write_notes()
        self.commit("Change fixture\n\nNo-Whats-New: Test-only")
        result = self.check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("positive integer TestFlight number", result.stderr)

    def test_archive_still_omits_carried_pending_and_preserves_stamped_history(self):
        released = dict(self.entries[0], id="released", testFlightBuildNumber=42)
        self.entries.append(released)
        self.write_notes()
        self.commit("Record stamped history")
        self.change_source()
        self.commit("Change fixture\n\nNo-Whats-New: DEBUG-only fixture")
        result = self.check(prepare=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        archive = json.loads((self.repo / "Resources/HarklightReleaseNotes.json").read_text())
        self.assertEqual(archive["entries"], [released])


if __name__ == "__main__":
    unittest.main()
