"""Exercise the checked-in gates with synthetic outcomes, without an app build."""

import ast
from fnmatch import fnmatchcase
from itertools import combinations
import os
from pathlib import Path
import re
import subprocess
import tempfile
from zoneinfo import ZoneInfo

import yaml

from select_mac import ALL, CI, plan


def require(ok, reason):
    if not ok:
        raise SystemExit(reason)


def load(path):
    return yaml.load(Path(path).read_text(), Loader=yaml.BaseLoader)


def lint_steps(steps):
    for step in steps:
        if "run" in step:
            subprocess.run(["bash", "-n"], input=step["run"], text=True, check=True)
        if step.get("uses", "").startswith("actions/checkout@"):
            require(step["with"]["persist-credentials"] == "false", "Checkout credentials")


def check_workflow():
    workflow = load(".github/workflows/checks.yml")
    require(workflow["on"] == {
        "pull_request": "",
        "schedule": [{"cron": "17 2 * * *", "timezone": "Europe/London"}],
    }, "Unexpected workflow trigger")
    ZoneInfo("Europe/London")
    require(workflow["permissions"] == {"contents": "read"}, "Workflow permissions")
    jobs = workflow["jobs"]
    for job in jobs.values():
        require("permissions" not in job, "Job permissions")
        lint_steps(job["steps"])
    full, checkout, diff, focused = jobs["mac-plan"]["steps"]
    require(all(text in full["if"] for text in (
        "github.event_name != 'pull_request'",
        "github.event.pull_request.head.repo.full_name != github.repository",
        "github.event.pull_request.user.login != github.repository_owner",
    )), "Non-owner or non-PR selection")
    require("suites=host,player,sqlite,vault" in full["run"], "Full nightly coverage")
    require(checkout["if"] == diff["if"] == "steps.full.outcome == 'skipped'", "Detector scope")
    require(checkout["with"]["fetch-depth"] == "0", "Incomplete history")
    require(focused["if"] == "steps.diff.outputs.suites == 'ci'", "Missing focused checks")
    require(jobs["linux"]["if"] == "needs.mac-plan.outputs.suites != 'ci'", "Linux condition")
    require(jobs["mac"]["if"] == "needs.mac-plan.outputs.suites != 'none' && "
            "needs.mac-plan.outputs.suites != 'ci'", "Mac condition")
    mac_steps = jobs["mac"]["steps"]
    conditions = {step["id"]: step["if"] for step in mac_steps if "id" in step}
    for name in (*ALL, "interruption"):
        suite = "vault" if name == "interruption" else name
        require(conditions[name] == f"contains(needs.mac-plan.outputs.suites, '{suite}')",
                "Unexpected native suite condition")
    require(conditions["bundle"] == "github.event_name == 'schedule'", "Release build must stay nightly")
    require(not any(re.search(r"\bcodesign\b|codesignidentity", step.get("run", ""), re.I)
                    for step in mac_steps), "Mac verification must not request code signing")
    require(jobs["mac"]["outputs"]["bundle"] == "${{ steps.bundle.outcome }}" and
            jobs["keychain"]["steps"][0]["env"]["BUNDLE"] == "${{ needs.mac.outputs.bundle }}",
            "Missing Mac release outcome")
    require(" ".join(jobs["mac"]["timeout-minutes"].split()) ==
            "${{ github.event_name == 'schedule' && 25 || " + conditions["host"] + " && 20 || 15 }}",
            "Unexpected Mac job budget")
    host = next(step for step in mac_steps if step.get("id") == "host")
    require(host["timeout-minutes"] == "12", "Unexpected Mac host step budget")
    require(host["working-directory"] == "apps/guidecast" and
            host["run"] == "flutter test --no-pub --reporter expanded" and
            "continue-on-error" not in host, "Run the full host suite once and propagate failures")
    require(jobs["mac"]["outputs"]["host"] == "${{ steps.host.outcome }}" and
            jobs["keychain"]["steps"][0]["env"]["HOST"] == "${{ needs.mac.outputs.host }}",
            "Missing Mac host outcome")
    installs = {s["run"]: s["if"] for s in mac_steps if s.get("run", "").startswith("brew ")}
    require(installs == {
        "brew install mpv ffmpeg": conditions["player"],
        "brew install mpv": conditions["host"] + " && !" + conditions["player"],
    }, "Native dependency installation")
    for name in ("verify", "keychain"):
        require(jobs[name]["if"] == "always()", "Missing result gate")
    if "concurrency" in workflow:
        policy = workflow["concurrency"]
        for marker in ("github.event.pull_request.number", "github.run_attempt",
                       "github.workflow", "github.run_id"):
            require(marker in policy["group"], "Missing concurrency isolation")
        require("github.event_name == 'pull_request'" in policy["cancel-in-progress"]
                and "github.run_attempt == '1'" in policy["cancel-in-progress"],
                "Unsafe cancellation")
    android_workflow = load(".github/workflows/android-tv.yml")
    lint_steps(android_workflow["jobs"]["android-tv"]["steps"])
    android = android_workflow["on"]["pull_request"]["paths"]
    for path, expected in [
        ("apps/guidecast/android/app/src/main/java/Media3Session.java", True),
        ("apps/guidecast/lib/android_playback.dart", True),
        ("apps/guidecast/lib/main_android.dart", True),
        ("apps/guidecast/test/android_playback_test.dart", True),
        ("apps/guidecast/integration_test/android_contracts_test.dart", True),
        ("packages/shared/player/player_core/lib/player_core.dart", True),
        ("packages/shared/player/player_mpv/src/presentation.m", False),
        ("packages/shared/player/player_mpv/lib/src/engine.dart", False),
        ("apps/guidecast/lib/video.dart", False),
        ("apps/guidecast/lib/media_controls.dart", False),
    ]:
        require(any(fnmatchcase(path, pattern) for pattern in android) == expected,
                "Unexpected Android workflow coverage for " + path)
    return jobs


def check_actions(jobs):
    for name in CI:
        path = Path(name)
        if path.is_file() and path.suffix == ".py":
            ast.parse(path.read_text())
        if path.is_file() and path.suffix == ".sh":
            subprocess.run(["bash", "-n", path], check=True)
    root = Path(".github/actions/toolchain")
    if not root.exists():
        for job in jobs.values():
            require(not any(s.get("uses", "").startswith("./") for s in job["steps"]),
                    "Missing local action")
        return
    steps = load(root / "action.yml")["runs"]["steps"]
    lint_steps(steps)
    saves = [s for s in steps if s.get("uses", "").startswith("actions/cache/save@")]
    require(len(saves) == 2 and all("steps.keys.outputs.save == 'true'" in s["if"]
                                    for s in saves), "Cache write gate")
    trust = steps[0]["env"]["SAVE"]
    for marker in ("github.event_name == 'schedule'", "github.ref == 'refs/heads/main'",
                   "github.event.pull_request.head.repo.full_name == github.repository",
                   "github.event.pull_request.user.login == github.repository_owner",
                   "github.actor == github.repository_owner",
                   "github.triggering_actor == github.repository_owner"):
        require(marker in trust, "Cache trust boundary")
    require("shasum -a 256 -c" in (root / "flutter.sh").read_text(), "SDK integrity")
    require("hashlib.sha256" in (root / "packages.py").read_text(), "Package integrity")


def outcome(script, expected, **overrides):
    env = dict(PLAN="success", RESULT="success", GITHUB_EVENT_NAME="pull_request",
               SUITES="host,player,sqlite,vault", FOCUSED="skipped", HOST="success", BUNDLE="skipped",
               PLAYER="success", VAULT="success", SQLITE="success",
               INTERRUPTION="success", APP="success")
    env.update(overrides)
    result = subprocess.run(["bash", "-c", script], env=env, capture_output=True)
    require((result.returncode == 0) == expected, "Unexpected outcome for synthetic gate")


def exercise(jobs):
    # Create controlled Git diffs locally. No extra PRs, commits or branches
    # are created in the real checkout.
    def commit(path):
        file = Path(path)
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text("fixture")
        subprocess.run(["git", "add", "--", path], check=True)
        subprocess.run(["git", "-c", "user.name=CI", "-c", "user.email=ci@invalid",
                        "commit", "-qm", "fixture"], check=True)
        return subprocess.check_output(["git", "rev-parse", "HEAD"]).decode().strip()

    linux, mac = (jobs[name]["steps"][0]["run"] for name in ("verify", "keychain"))
    here = Path.cwd()
    with tempfile.TemporaryDirectory() as temp:
        try:
            os.chdir(temp)
            subprocess.run(["git", "init", "-q"], check=True)
            base = commit("base")
            for path, expected in [
                (".github/ci/select_mac.py", "ci"),
                ("README.md", "none"),
                ("apps/guidecast/lib/library.dart", "none"),
                ("apps/guidecast/android/app/src/main/java/Media3Session.java", "none"),
                ("apps/guidecast/lib/android_playback.dart", "none"),
                ("packages/shared/player/player_core/lib/player_core.dart", "player"),
                ("packages/shared/vault/vault_platform/src/keychain.m", "vault"),
                ("packages/shared/player/player_mpv/lib/src/transport.dart", "player"),
                ("packages/shared/database/database_sqlite/lib/src/load.dart", "sqlite"),
                ("pubspec.lock", "host,player,sqlite,vault"),
            ]:
                head = commit(path)
                selected, _ = plan(base, head)
                actual = ",".join(sorted(selected)) or "none"
                require(actual == expected, "Unexpected synthetic Git plan")
                outcome(linux, True, SUITES=actual,
                        RESULT="skipped" if actual == "ci" else "success", FOCUSED="success")
                outcome(mac, True, SUITES=actual,
                        RESULT="skipped" if actual in ("ci", "none") else "success", FOCUSED="success")
                print("Synthetic Git selection and both gates passed", actual)
                base = head
        finally:
            os.chdir(here)
    for count in range(1, len(ALL) + 1):
        for names in combinations(sorted(ALL), count):
            selected = ",".join(names)
            steps = {name.upper(): "success" if name in names else "skipped" for name in ALL}
            steps["INTERRUPTION"] = steps["VAULT"]
            outcome(linux, True, SUITES=selected)
            outcome(mac, True, SUITES=selected, **steps)
            for step in steps:
                if steps[step] == "success":
                    outcome(mac, False, SUITES=selected, **{**steps, step: "skipped"})
            if count != len(ALL):
                for gate in (linux, mac):
                    outcome(gate, False, SUITES=selected, GITHUB_EVENT_NAME="schedule")
    for malformed in ("host,", "vault,player", "player,player", ",sqlite", "ci,vault", "none,host"):
        for gate in (linux, mac):
            outcome(gate, False, SUITES=malformed)
    print("All 15 nonempty native subsets and required step outcomes passed")
    for gate in (linux, mac):
        outcome(gate, True, GITHUB_EVENT_NAME="schedule", BUNDLE="success")
        outcome(gate, False, GITHUB_EVENT_NAME="schedule", SUITES="ci", RESULT="skipped", FOCUSED="success")
        outcome(gate, False, GITHUB_EVENT_NAME="schedule", SUITES="none")
        outcome(gate, False, SUITES="unknown")
        outcome(gate, False, SUITES="")
        for failure in ("failure", "cancelled", "skipped", ""):
            outcome(gate, False, PLAN=failure)
            outcome(gate, False, RESULT=failure)
            outcome(gate, False, SUITES="ci", RESULT="skipped", FOCUSED=failure)
    for failure in ("failure", "cancelled", "skipped", ""):
        outcome(mac, False, GITHUB_EVENT_NAME="schedule", BUNDLE=failure)
    # A timeout during the host suite must fail the nightly even when
    # native playback, vault and SQLite all succeeded.
    outcome(mac, False, GITHUB_EVENT_NAME="schedule", RESULT="cancelled", HOST="cancelled", BUNDLE="success")
    outcome(mac, False, GITHUB_EVENT_NAME="schedule", HOST="failure", BUNDLE="success")
    outcome(mac, False, SUITES="none", RESULT="success")
    for key in ("HOST", "PLAYER", "VAULT", "SQLITE", "INTERRUPTION"):
        for failure in ("failure", "cancelled", "skipped", ""):
            outcome(mac, False, **{key: failure})
    outcome(linux, False, APP="skipped")
    print("Full nightly, skipped, failed, cancelled and unknown outcome checks passed")


if __name__ == "__main__":
    jobs = check_workflow()
    check_actions(jobs)
    exercise(jobs)
