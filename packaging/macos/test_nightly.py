"""Exercise the release script with synthetic metadata and no network or token.

Run from the repository root with Python 3, PyYAML, Bash, jq and sha256sum.
"""
import hashlib
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

import yaml

workflow = yaml.load(Path(".github/workflows/nightly.yml").read_text(), Loader=yaml.BaseLoader)
package = workflow["jobs"]["package"]
publish = workflow["jobs"]["publish"]

FAKE_GH = r"""
echo "$*" >>calls
case "$*" in
  api*/git/matching-refs/tags/nightly*)
    if [[ $CASE != first ]]; then echo 1111111111111111111111111111111111111111; fi ;;
  api*/releases/tags/nightly)
    echo '{"name":"Guidecast Nightly for Apple silicon","draft":false,"prerelease":true,
      "assets":[{"name":"Guidecast-Nightly-arm64-111111111111-10-1.dmg"},{"name":"keep.txt"}]}' |
      jq --arg mode "$CASE" '.prerelease = ($mode != "stable")' ;;
  api*/compare/*) if [[ $CASE == stale ]]; then echo behind; else echo ahead; fi ;;
  "release download nightly "*)
    mkdir verified
    cp "$5" verified/
    if [[ $CASE == corrupt ]]; then echo bad >> "verified/$5"; fi ;;
  "release upload nightly "*) [[ $CASE != failed ]] ;;
  "release create nightly "*|"release edit nightly "*|api*PATCH*|"release delete-asset nightly "*) ;;
  *) exit 99 ;;
esac
"""


class Nightly(unittest.TestCase):
    def test_trust_boundary(self):
        self.assertEqual(workflow["permissions"], {"contents": "read"})
        self.assertNotIn("permissions", package)
        self.assertEqual(publish["needs"], "package")
        self.assertEqual(publish["permissions"], {"contents": "write"})
        self.assertEqual(workflow["on"]["workflow_run"], {
            "workflows": ["Guidecast checks"], "branches": ["main"], "types": ["completed"]
        })
        for condition in ["event_name == 'workflow_run'", "workflow_run.event == 'schedule'",
                          "workflow_run.head_branch == 'main'", "workflow_run.conclusion == 'success'"]:
            self.assertIn(condition, package["if"])
            self.assertIn(condition, publish["if"])
        self.assertNotIn("||", publish["if"])
        self.assertIn("workflow_run.head_repository.full_name == github.repository", package["if"])
        self.assertIn("workflow_run.path == '.github/workflows/checks.yml'", package["if"])
        self.assertNotIn("actions/checkout", str(publish))
        self.assertNotIn("secrets.", str(workflow))

    def exercise(self, case, success):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            gh = folder / "gh"
            gh.write_text("#!/bin/bash\nset -eu\n" + FAKE_GH)
            gh.chmod(0o700)
            data = b"synthetic image"
            (folder / "Guidecast-Nightly-arm64.dmg").write_bytes(data)
            result = subprocess.run(
                ["bash", "-c", publish["steps"][-1]["run"]], cwd=folder,
                env=dict(PATH=f"{tmp}:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin",
                         CASE=case, GH_REPO="example/test", REVISION="2" * 40,
                         DIGEST=hashlib.sha256(data).hexdigest() if case != "checksum" else "0" * 64,
                         GITHUB_RUN_ID="12", GITHUB_RUN_ATTEMPT="1"),
                capture_output=True, text=True)
            self.assertEqual(result.returncode == 0, success, result.stderr)
            return (folder / "calls").read_text() if (folder / "calls").exists() else ""

    def test_first_release(self):
        calls = self.exercise("first", True)
        self.assertIn("release create nightly", calls)
        self.assertIn("--prerelease --latest=false", calls)
        self.assertNotIn("delete-asset", calls)

    def test_rollover(self):
        calls = self.exercise("update", True)
        actions = ["release upload", "release download", "PATCH", "release edit", "delete-asset"]
        offsets = [calls.index(action) for action in actions]
        self.assertEqual(offsets, sorted(offsets))
        self.assertNotIn("keep.txt", calls)

    def test_preserves_previous(self):
        for case in ["stale", "stable", "failed", "corrupt", "checksum"]:
            with self.subTest(case=case):
                calls = self.exercise(case, False)
                for change in ["delete-asset", "PATCH", "release edit", "release create"]:
                    self.assertNotIn(change, calls)
                if case in ["stale", "stable", "checksum"]:
                    self.assertNotIn("release upload", calls)


if __name__ == "__main__":
    unittest.main()
