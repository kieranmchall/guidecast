"""Select Mac suites from a complete local Git diff. Never print PR paths."""

import os
import re
import subprocess

ALL = frozenset({"vault", "player", "sqlite", "host"})
CI = {
    ".github/workflows/checks.yml",
    ".github/ci/select_mac.py",
    ".github/ci/test_select_mac.py",
    ".github/ci/check_workflow.py",
    ".github/actions/toolchain/action.yml",
    ".github/actions/toolchain/flutter.sh",
    ".github/actions/toolchain/packages.py",
}
DOCS = {"AGENTS.md", "ARCHITECTURE.md", "DESIGN_SYSTEM.md", "PLAN.md", "README.md"}
# Leaf Dart logic with no native calls. Linux runs its unit and host tests.
PURE = {
    "packages/features/library/library_domain/lib/library_domain.dart",
    "packages/features/catalogue/catalogue_domain/lib/catalogue_domain.dart",
}


def suites(path):
    if path in DOCS or re.fullmatch(
        r"packages/(features/(account|catalogue|navigation)|shared/(database|network|player|vault))/README\.md",
        path,
    ):
        return set(), "documentation"
    if path in PURE:
        return set(), "pure Dart domain"
    if re.fullmatch(r"examples/gallery/(lib|test)/\w+\.dart", path):
        return set(), "Linux-only gallery"
    if re.fullmatch(
        r"packages/features/(catalogue|library)/\1_(domain|application|presentation)/test/\w+_test\.dart",
        path,
    ):
        return set(), "Linux-only feature tests"

    # Allow only recognised source trees. Manifests, assets, tools, fixtures,
    # CI, unknown packages and ambiguous paths all fall through to full checks.
    if path.startswith("packages/shared/") and not re.fullmatch(
        r"packages/shared/(?:vault/vault_(?:core|platform|testing)|"
        r"database/database_(?:core|sqlite|testing)|player/player_(?:core|mpv|testing)|"
        r"network/network_(?:core|dio|testing)|design_system)/"
        r"(?:(?:lib|test|hook)/(?:src/)?\w+\.dart|src/(?:bridge\.c|keychain\.m)|test/interruption\.m)",
        path,
    ):
        return ALL, "unknown shared file"
    # These boundaries also guard private fields, redirects or echoed
    # credentials. Retain the owning suite as well as the vault checks.
    if path in {
        "packages/shared/design_system/lib/design_system.dart",
        "packages/shared/design_system/lib/src/controls.dart",
        "packages/shared/player/player_core/lib/player_core.dart",
        "packages/shared/player/player_mpv/lib/src/transport.dart",
    }:
        return {"vault", "player", "host"}, "private inputs or media handoff"
    if path == "packages/shared/database/database_core/lib/database_core.dart":
        return {"vault", "sqlite", "host"}, "credential redaction and recovery"
    if path.startswith("packages/shared/vault/"):
        return {"vault", "host"}, "vault or native Keychain"
    if path.startswith("packages/shared/player/"):
        return {"player", "host"}, "player or transport"
    if path.startswith("packages/shared/database/"):
        return {"sqlite", "host"}, "database or migration"
    if path.startswith("packages/shared/network/"):
        return {"vault", "player", "host"}, "network shared by authentication and playback"
    if path.startswith("packages/shared/design_system/"):
        return {"player", "host"}, "shared design and player surface"
    if re.fullmatch(r"apps/guidecast/(lib|test)/\w+\.dart", path):
        return ALL, "app composition or integration"
    feature = re.fullmatch(
        r"packages/features/(account|protection|playback|guide|catalogue|library|navigation)/"
        r"\1_(domain|application|data|presentation)/(lib|test)/(?:src/)?\w+\.dart",
        path,
    )
    if feature:
        area, layer, _ = feature.groups()
        if area in {"account", "protection"}:
            return {"vault", "host"}, "authentication or access control"
        # The extra-guide address passes through every guide layer.
        # Keep the wider data-layer selection below.
        if area == "guide" and layer != "data":
            return {"vault", "host"}, "private guide address"
        if area == "playback":
            return {"player", "vault", "sqlite", "host"}, "playback integration"
        if layer == "data":
            return ALL, "feature database, transport or credential handling"
        return {"host"}, "host consumer"
    return ALL, "unknown or integration input"


def selection(paths):
    if paths and all(path in CI for path in paths):
        return {"ci"}, {"only recognised CI files, no app tests"}
    selected = set()
    reasons = set()
    for path in paths:
        if not path or path.endswith((".yaml", ".yml", ".lock", ".json", ".fixture")):
            required, reason = ALL, "manifest, lockfile or fixture"
        else:
            required, reason = suites(path)
        selected.update(required)
        reasons.add(reason)
    if not reasons:
        return ALL, {"incomplete or empty diff"}
    return selected, reasons


def git(*args):
    return subprocess.check_output(["git", *args], stderr=subprocess.DEVNULL)


def plan(base, head):
    if not all(re.fullmatch("[0-9a-f]{40}", sha) for sha in (base, head)):
        return ALL, {"missing PR context"}
    try:
        if git("rev-parse", "--is-shallow-repository").strip() != b"false":
            return ALL, {"shallow history"}
        ancestor, = git("merge-base", "--all", base, head).decode().splitlines()
        # Disabling rename detection includes both deletion and addition,
        # independent of similarity thresholds and rename limits.
        raw = git("diff", "--no-ext-diff", "--no-renames", "--name-only", "-z",
                  ancestor, head, "--")
        if not raw.endswith(b"\0"):
            return ALL, {"incomplete diff"}
        paths = raw[:-1].decode().split("\0")
        for path in PURE.intersection(paths):
            for rev in (ancestor, head):
                source = git("show", f"{rev}:{path}").decode()
                source = source.replace("import 'dart:typed_data';", "")
                if re.search(r"\b(import|export|part|external|native)\b", source):
                    return ALL, {"changed domain dependencies"}
        return selection(paths)
    except (ValueError, OSError, subprocess.CalledProcessError):
        return ALL, {"ambiguous base, unavailable history or invalid path"}


if __name__ == "__main__":
    selected, reasons = plan(os.environ.get("BASE_SHA", ""), os.environ.get("HEAD_SHA", ""))
    value = ",".join(sorted(selected)) or "none"
    print("Verification plan", value, "because", ", ".join(sorted(reasons)))
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print(f"suites={value}", file=output)
