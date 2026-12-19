"""Select Mac suites from a complete local Git diff. Never print PR paths."""

import os
import re
import subprocess

ALL = frozenset({"vault", "player", "sqlite", "host"})
CI = {
    ".github/workflows/checks.yml",
    ".github/workflows/android-tv.yml",
    ".github/ci/select_mac.py",
    ".github/ci/test_select_mac.py",
    ".github/ci/check_workflow.py",
    ".github/actions/toolchain/action.yml",
    ".github/actions/toolchain/flutter.sh",
    ".github/actions/toolchain/packages.py",
}
DOCS = {"AGENTS.md", "ARCHITECTURE.md", "CLOUD_LOOP.md", "DESIGN_SYSTEM.md", "PLAN.md", "README.md"}
# Each adapter consumes its core contracts and runs its reusable contract
# tests on macOS. A feature using a public interface doesn't change the
# adapter. The network policy is also used by the native player transport.
NATIVE = {
    "vault": ("vault_core", "vault_platform", "vault_testing"),
    "sqlite": ("database_core", "database_sqlite", "database_testing"),
    "player": ("player_core", "player_mpv", "player_testing", "network_core"),
}
HOST = {
    "lib/account.dart": {"host", "vault"},
    "lib/main.dart": {"host", "vault", "sqlite"},
    "lib/guidecast.dart": ALL,
    "lib/video.dart": {"host", "player"},
    "test/sign_in_test.dart": {"host", "vault"},
    "test/session_test.dart": ALL,
}
DEVICE = "final device = tv ? 'android' : 'macos';"
INLINE_KEY = re.compile(
    r"await tester\.sendKeyEvent\((?:key|code), platform: tv \? 'android' : 'macos'\);"
)
DEVICE_KEY = re.compile(r"await tester\.sendKey(?:Down|Repeat|Up)?Event\(\w+, platform: device\);")


def android_only(path):
    # Match the dedicated Android workflow. Do not exempt shared bindings,
    # lockfiles, or files with incidental "android" substrings.
    return (path == ".github/workflows/android-tv.yml"
            or path.startswith("apps/guidecast/android/")
            or re.fullmatch(r"apps/guidecast/(?:lib|test|integration_test)/"
                            r"(?:main_android|android_\w+)\.dart", path) is not None)


def suites(path):
    if android_only(path):
        return set(), "Android TV workflow"
    if path in DOCS or re.fullmatch(
        r"packages/(features/(account|catalogue|navigation)|shared/(database|network|player|vault))/README\.md",
        path,
    ):
        return set(), "documentation"
    # Native build hooks and all platform configuration stay conservative.
    if path.startswith("apps/guidecast/"):
        binding = HOST.get(path.removeprefix("apps/guidecast/"))
        if binding:
            return binding, "Mac host binding or integration test"
    shared = re.fullmatch(
        r"packages/shared/(vault|player|database|network)/(\w+)/"
        r"(?:(lib|test)/(?:src/)?\w+\.dart|(src|test)/\w+\.(?:m|c|h))", path,
    )
    if shared:
        area, package, dart, native = shared.groups()
        if package.startswith(area + "_"):
            for suite, packages in NATIVE.items():
                if package in packages and (dart or package in {"player_mpv", "vault_platform"}):
                    return {suite}, f"{suite} adapter, shared contract or adapter test"
            if dart and package in {"network_dio", "network_testing"}:
                return set(), "cross-platform network adapter or tests"
    if re.fullmatch(
        r"(?:apps/guidecast|examples/gallery|packages/shared/design_system|"
        r"packages/features/(account|catalogue|guide|library|navigation|playback|protection|search)/"
        r"\1_(?:domain|application|data|presentation))/"
        r"(?:(?:lib|test)/(?:src/)?\w+\.dart|test/goldens/[\w-]+\.png)", path,
    ):
        return set(), "cross-platform app, feature, design, widget test or golden"
    return ALL, "unknown path, native build input or integration configuration"


def selection(paths):
    if paths and all(path in CI for path in paths):
        return {"ci"}, {"only recognised CI files, no app tests"}
    selected = set()
    reasons = set()
    for path in paths:
        manifest = path.endswith((".yaml", ".yml", ".lock", ".json", ".fixture"))
        if not path or (manifest and not android_only(path)):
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


def widget_callback(source):
    # Recognise one final Flutter callback. Reject ambiguous bindings,
    # multiline strings and block comments instead of trying to parse Dart.
    if ("import 'package:flutter_test/flutter_test.dart';" not in source.split("\n")
            or source.count("testWidgets") != 1
            or any(token in source for token in ("/*", "'''", '"""'))):
        return False
    callback = re.search(
        r"^[ \t]*testWidgets\(\s*'[^'\\\n]*',\s*\(\s*tester,?\s*\) async (?P<open>\{)\n",
        source, re.M,
    )
    if not callback:
        return False
    prefix = source[:callback.start()].rstrip()
    # A line comment may conceal a qualified call. A type may inherit a
    # different testWidgets implementation without declaring it here.
    if (not prefix.endswith(("{", ";")) or "//" in prefix
            or re.search(r"\b(?:tester|device|part|class|mixin|extension|enum)\b", prefix)):
        return False
    if re.search(r"\btester\b(?!\.)", source[callback.end():]):
        return False
    # Require a top-level main enclosing the callback and a device local
    # to that callback. Skip only simple strings and line comments.
    depth = 0
    in_main = False
    scope = None
    for token in re.finditer(
        r"""^void main\(\) \{$|//.*|'[^'\\\n]*'|[{}'"]|final device =""", source, re.M,
    ):
        if token[0] == "void main() {":
            if depth:
                return False
            in_main = True
            depth = 1
        elif token[0] == "{":
            depth += 1
            if token.start() == callback.start("open"):
                if not in_main:
                    return False
                scope = depth
        elif token[0] == "}":
            if depth == scope:
                tail = source[token.end():]
                return bool(re.fullmatch(r",?\s*\);[\s}]*", tail) and tail.count("}") == depth - 1)
            depth -= 1
            if depth < 0 or (in_main and not depth):
                return False
        elif token[0] in ("'", '"') or (token[0] == "final device =" and depth != scope):
            return False
    return False


def native_mac_reference(path, delta, ancestor, head):
    # Only exact synthetic keyboard statements in ordinary widget tests are
    # exempt. Check removals against the old blob, additions against the new.
    for marker, revision in (("-", ancestor), ("+", head)):
        lines = re.findall(rf"^[{marker}](.*\bmacOS\b.*)$", delta, re.M | re.I)
        if not lines:
            continue
        if not re.fullmatch(
            r"(?:apps/guidecast|examples/gallery|packages/shared/design_system|"
            r"packages/features/\w+/\w+_presentation)/test/\w+_test\.dart", path,
        ):
            return True
        statements = [line.strip() for line in lines]
        if any(line != DEVICE and not INLINE_KEY.fullmatch(line) for line in statements):
            return True
        source = git("cat-file", "blob", f"{revision}:{path}").decode()
        if not widget_callback(source):
            return True
        if DEVICE in statements:
            # Include unchanged uses too. Sharing the value with anything
            # other than tester key events makes the assignment ambiguous.
            uses = [line.strip() for line in source.split("\n") if re.search(r"\bdevice\b", line)]
            if (len(uses) < 2 or uses[0] != DEVICE
                    or not all(DEVICE_KEY.fullmatch(line) for line in uses[1:])):
                return True
    return False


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
        selected, reasons = selection(paths)
        if selected == ALL or selected == {"ci"}:
            return selected, reasons
        # Catch native code moving into an otherwise cross-platform source.
        # Inspect both added and removed lines without invoking textconv.
        ordinary = [path for path in paths if path.endswith(".dart") and not suites(path)[0]]
        for path in ordinary:
            delta = git("diff", "--no-ext-diff", "--no-textconv", "--no-renames",
                        "-U0", ancestor, head, "--", path).decode()
            if not delta:
                return ALL, {"incomplete diff"}
            # Android playback uses platform channels. The shared vault package
            # can reach Mac Keychain even from an Android-named test.
            channels = "" if android_only(path) else r"MethodChannel|EventChannel|"
            native = re.search(
                r"^Binary files |^(?:old|new(?: file)?|deleted file) mode 1[26]0000|"
                r"^[+-].*(?:" + channels + r"dart:ffi|package:ffi/|DynamicLibrary|"
                r"@Native\b|\bisMacOS\b|\boperatingSystem(?:Version)?\b|"
                r"package:(?:player_mpv|vault_platform)/|\bcreateCredentialVault\b)", delta, re.M | re.I,
            )
            if native or native_mac_reference(path, delta, ancestor, head):
                return ALL, {"native dependency outside a known adapter"}
            # Host tests deliberately exercise temporary SQLite on Linux.
            # A production adapter dependency outside normal wiring is ambiguous.
            if "/lib/" in path and re.search(r"^[+-].*package:(?:database_sqlite|sqlite3)/", delta, re.M):
                return ALL, {"native database dependency outside normal wiring"}
        return selected, reasons
    except (ValueError, OSError, subprocess.CalledProcessError):
        return ALL, {"ambiguous base, unavailable history or invalid path"}


if __name__ == "__main__":
    selected, reasons = plan(os.environ.get("BASE_SHA", ""), os.environ.get("HEAD_SHA", ""))
    value = ",".join(sorted(selected)) or "none"
    print("Verification plan", value, "because", ", ".join(sorted(reasons)))
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print(f"suites={value}", file=output)
