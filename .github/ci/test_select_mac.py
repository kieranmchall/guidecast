import unittest
from unittest.mock import patch

from select_mac import ALL, plan, selection

WIDGET = b"apps/guidecast/test/keyboard_test.dart"
DEVICE = b"final device = tv ? 'android' : 'macos';"
PRESS = b"await tester.sendKeyEvent(key, platform: device);"
INLINE = b"await tester.sendKeyEvent(code, platform: tv ? 'android' : 'macos');"


def widget(*lines):
    return b"\n".join((b"import 'package:flutter_test/flutter_test.dart';",
                       b"void main() {", b"  testWidgets('keys', (tester) async {",
                       *lines, b"  });", b"}"))


class Selection(unittest.TestCase):
    def test_representative_inputs_from_owner_replay(self):
        # Compact offline fixtures. The PR records the separate complete Git
        # diff replay, including every changed screenshot at the listed heads.
        golden = "apps/guidecast/test/goldens/desktop_guide.png"
        guide = "packages/features/guide/guide_presentation/lib/src_timeline.dart"
        database = "packages/shared/database/database_sqlite/"
        player = "packages/shared/player/player_mpv/"
        video = "packages/shared/design_system/lib/src/video.dart"
        tests = "apps/guidecast/test/"
        cases = {
            64: (["packages/shared/vault/vault_platform/src/keychain.m",
                  "packages/shared/vault/vault_platform/test/upgrade.m",
                  "packages/features/account/account_presentation/test/goldens/tv_recovery.png"], {"vault"}),
            76: ([golden, guide, database + "lib/database_sqlite.dart"], {"sqlite"}),
            80: ([tests + "artwork_test.dart", player + "lib/src/destination.dart"], {"player"}),
            81: ([guide, database + "test/sqlite_test.dart", golden], {"sqlite"}),
            82: ([video, player + "src/bridge.c", player + "test/fixtures.dart"], {"player"}),
            83: ([tests + "goldens/search_tv.png", tests + "search_availability_test.dart",
                  "packages/features/navigation/navigation_presentation/lib/src/navigation.dart"], set()),
            84: ([video, golden, "packages/features/playback/playback_presentation/lib/overlay.dart"], set()),
            85: (["packages/shared/design_system/lib/src/focus.dart", tests + "groups_test.dart",
                  "packages/features/library/library_application/lib/library_application.dart"], set()),
            86: ([guide, tests + "guide_logo_test.dart"], set()),
            91: ([video, "packages/shared/design_system/test/video_focus_test.dart"], set()),
            92: (["apps/guidecast/lib/library.dart", golden, database + "lib/database_sqlite.dart"], {"sqlite"}),
        }
        for number, (paths, expected) in cases.items():
            with self.subTest(pr=number):
                self.assertEqual(selection(paths)[0], expected)

    def test_playback_platform_boundaries(self):
        android = ["apps/guidecast/android/app/build.gradle.kts",
                   "apps/guidecast/android/app/src/main/java/Media3Session.java",
                   "apps/guidecast/android/test/media.json",
                   "apps/guidecast/lib/main_android.dart",
                   "apps/guidecast/lib/android_playback.dart",
                   "apps/guidecast/test/android_playback_test.dart",
                   "apps/guidecast/integration_test/android_contracts_test.dart"]
        core = "packages/shared/player/player_core/lib/player_core.dart"
        mac = "packages/shared/player/player_mpv/src/presentation.m"
        for paths, expected in [
            (android, set()), ([mac], {"player"}), (android + [core], {"player"}),
            (android + [mac], {"player"}), (android + ["pubspec.lock"], ALL),
            (android + ["apps/guidecast/lib/video.dart"], {"host", "player"}),
            (android + ["apps/guidecast/lib/guidecast.dart"], ALL),
            (["apps/guidecast/android_other/manifest.json"], ALL),
        ]:
            with self.subTest(paths=paths):
                self.assertEqual(selection(paths)[0], expected)

    def test_cloud_loop_is_root_documentation_only(self):
        runbook = "CLOUD_LOOP.md"
        for paths, expected in [
            ([runbook], set()),
            ([runbook, "packages/shared/player/player_mpv/src/bridge.c"], {"player"}),
            ([runbook, ".github/ci/select_mac.py"], ALL),
            (["docs/CLOUD_LOOP.md"], ALL),
            (["cloud_loop.md"], ALL),
            (["CLOUD_LOOP.md.bak"], ALL),
        ]:
            with self.subTest(paths=paths):
                self.assertEqual(selection(paths)[0], expected)

    def test_boundaries(self):
        cases = {
            "packages/features/account/account_data/lib/account_data.dart": set(),
            "packages/features/playback/playback_application/lib/playback_application.dart": set(),
            "packages/features/search/search_domain/lib/search.dart": set(),
            "packages/shared/network/network_core/lib/src/origin_policy.dart": {"player"},
            "packages/shared/player/player_mpv/lib/src/transport.dart": {"player"},
            "packages/shared/player/player_mpv/test/native_test.dart": {"player"},
            "packages/shared/vault/vault_platform/test/keychain_test.dart": {"vault"},
            "packages/shared/database/database_sqlite/lib/src/load.dart": {"sqlite"},
            "apps/guidecast/test/sign_in_test.dart": {"host", "vault"},
            "apps/guidecast/lib/video.dart": {"host", "player"},
            "apps/guidecast/lib/guidecast.dart": ALL,
            "packages/shared/player/player_mpv/hook/build.dart": ALL,
            "packages/shared/vault/vault_platform/pubspec.yaml": ALL,
            "apps/guidecast/macos/Runner/Info.plist": ALL,
            "packages/shared/player/unknown.bin": ALL,
            "pubspec.lock": ALL,
            "tool/check.sh": ALL,
            "unknown": ALL,
        }
        for path, expected in cases.items():
            with self.subTest(path=path):
                self.assertEqual(selection(["README.md", path])[0], expected)

    @patch("select_mac.git")
    def test_ci_boundary_across_deletions_and_moves(self, git):
        ci = b".github/workflows/checks.yml"
        helper = b".github/ci/select_mac.py"
        app = b"apps/guidecast/lib/library.dart"
        for paths, expected in [
            ([ci, b".github/workflows/android-tv.yml"], {"ci"}),
            ([ci], {"ci"}), ([helper], {"ci"}), ([ci, helper], {"ci"}),
            ([app, ci], ALL), ([ci, app], ALL), ([ci, b"README.md"], ALL),
            ([ci, b".github/ci/unknown.py"], ALL),
            ([helper, b"examples/gallery/lib/main.dart"], ALL),
        ]:
            git.side_effect = [b"false", b"b" * 40, b"\0".join(paths) + b"\0"]
            self.assertEqual(plan("a" * 40, "c" * 40)[0], expected)

    @patch("select_mac.git")
    def test_deleted_and_renamed_paths(self, git):
        old = b"packages/shared/vault/vault_platform/src/keychain.m"
        new = b"packages/shared/player/player_mpv/src/bridge.c"
        for raw, expected in [
            (old + b"\0", {"vault"}),
            (old + b"\0" + new + b"\0", {"vault", "player"}),
            (b"", ALL), (b"README.md", ALL), (b"\xff\x00", ALL),
        ]:
            git.side_effect = [b"false", b"b" * 40, raw]
            self.assertEqual(plan("a" * 40, "c" * 40)[0], expected)
            self.assertIn("--no-renames", git.call_args.args)
            self.assertIn("-z", git.call_args.args)

    @patch("select_mac.git")
    def test_missing_ambiguous_or_shallow_history(self, git):
        self.assertEqual(plan("", "")[0], ALL)
        for outputs in [[b"true"], [b"false", b"a\nb"], [OSError()]]:
            git.side_effect = outputs
            self.assertEqual(plan("a" * 40, "b" * 40)[0], ALL)

    @patch("select_mac.git")
    def test_android_path_still_checks_desktop_vault_references(self, git):
        test = b"apps/guidecast/test/android_contracts_test.dart\0"
        for sign in (b"+", b"-"):
            for line, expected in [
                (b"import 'package:vault_platform/vault_platform.dart';", ALL),
                (b"final vault = platform.createCredentialVault(account);", ALL),
                (b"final vault = createAndroidVault(account, transport);", set()),
            ]:
                with self.subTest(sign=sign, line=line):
                    git.side_effect = [b"false", b"b" * 40, test, sign + line]
                    self.assertEqual(plan("a" * 40, "c" * 40)[0], expected)

    @patch("select_mac.git")
    def test_native_boundaries_outside_adapters(self, git):
        lib = b"apps/guidecast/lib/library.dart\0"
        test = b"apps/guidecast/test/guide_logo_test.dart\0"
        sqlite = b"+import 'package:database_sqlite/database_sqlite.dart';"
        for path, delta, expected in [
            (b"apps/guidecast/lib/android_playback.dart\0", b"+const MethodChannel('media');", set()),
            (b"apps/guidecast/lib/main_android.dart\0", b"-const EventChannel('media');", set()),
            (b"apps/guidecast/lib/android_playback.dart\0", b"+if (Platform.isMacOS)", ALL),
            (b"apps/guidecast/lib/android_playback.dart\0", b"-import 'package:player_mpv/surface.dart';", ALL),
            (b"apps/guidecast/lib/not_android_playback.dart\0", b"+const MethodChannel('media');", ALL),
            (lib, b"+const MethodChannel('media');", ALL),
            (test, b"", ALL),
            (lib, b"+import 'dart:ffi';", ALL),
            (lib, sqlite, ALL),
            (lib, b"-import 'package:sqlite3/sqlite3.dart';", ALL),
            (lib, b"+if (Platform.operatingSystem == 'macos')", ALL),
            (test, b"-if (Platform.isMacOS)", ALL),
            (test, sqlite, set()),
        ]:
            with self.subTest(path=path, delta=delta):
                git.side_effect = [b"false", b"b" * 40, path, delta]
                self.assertEqual(plan("a" * 40, "c" * 40)[0], expected)

    @patch("select_mac.git")
    def test_simulated_keyboard_additions_and_removals(self, git):
        # #119 and #121 use a local device. #159 passes the platform inline.
        held = [b"await tester.sendKey" + kind + b"Event(down, platform: device);"
                for kind in (b"Down", b"Repeat", b"Up")]
        for sign, revision in [(b"-", "b" * 40), (b"+", "c" * 40)]:
            for line, source in [(DEVICE, widget(DEVICE, PRESS, *held)),
                                 (DEVICE, widget(DEVICE, PRESS)), (INLINE, widget(INLINE))]:
                with self.subTest(sign=sign, line=line):
                    git.side_effect = [b"false", b"b" * 40, WIDGET + b"\0", sign + b"  " + line, source]
                    self.assertEqual(plan("a" * 40, "c" * 40)[0], set())
                    git.assert_called_with("cat-file", "blob", revision + ":" + WIDGET.decode())

    @patch("select_mac.git")
    def test_ambiguous_callback_scope_on_either_side(self, git):
        cases = [
            (DEVICE, widget(PRESS).replace(b"void main", DEVICE + b"\nvoid main")),
            (DEVICE, widget(b"{", DEVICE, b"}", PRESS)),
            (INLINE, widget() + b"\nFuture<void> other() async {\n" + INLINE + b"\n}"),
        ]
        for lines in [(INLINE,), (DEVICE, PRESS)]:
            for source in [
                widget(b"final tester = NativeKeyboard(widgetTester);", *lines)
                .replace(b"(tester)", b"(widgetTester)"),
                widget(b"Future<void> key(NativeKeyboard tester) async {", *lines, b"}"),
                widget(b"tester = NativeKeyboard(tester);", *lines),
                widget(*lines).replace(b"void main", b"void testWidgets(String label, Function cb) {}\nvoid main"),
                widget(*lines).replace(b"  testWidgets", b"  native.\n  testWidgets"),
                widget(*lines).replace(b"  testWidgets", b"  native. // comment ;\n  testWidgets"),
                widget(*lines).replace(b"void main", b"class Case extends Harness {\nvoid main") + b"\n}",
                widget(*lines).replace(b"void main", b"void wrapper() {\nvoid main") + b"\n}",
                widget(*lines).replace(b"void main", b"void main() {\n}\nvoid other"),
                widget(*lines).replace(b"void main", b"void other"),
                widget(*lines).replace(b"void main", b"part 'helpers.dart';\nvoid main"),
                widget(b"/*", *lines, b"*/"),
                widget(b"const example = '''", *lines, b"''';"),
                widget(b'const example = """', *lines, b'""";'),
            ]:
                cases.append((lines[0], source))
        for sign in (b"+", b"-"):
            for line, source in cases:
                with self.subTest(sign=sign, source=source):
                    git.side_effect = [b"false", b"b" * 40, WIDGET + b"\0", sign + line, source]
                    self.assertEqual(plan("a" * 40, "c" * 40)[0], ALL)

    @patch("select_mac.git")
    def test_ambiguous_keyboard_input_needs_all_suites(self, git):
        for line, source in [
            (DEVICE, widget(DEVICE)),
            (DEVICE, widget(DEVICE, PRESS, b"if (device == actualPlatform) return;")),
            (DEVICE, widget(DEVICE, b"await other.sendKeyEvent(key, platform: device);")),
            (DEVICE, OSError()),
            (INLINE, INLINE),
            (INLINE, b"\xff"),
            (INLINE.replace(b"tester.", b"other."), None),
            (INLINE.replace(b"code", b"macOS"), None),
            (INLINE + b" check('macos');", None),
            (INLINE + b" if (Platform.isMacOS) return;", None),
            (DEVICE + b"\n+" + PRESS + b"\n+if (Platform.operatingSystem == 'macos')", None),
            (INLINE + b"\n-import 'dart:ffi';", None),
            (INLINE + b"\n+final target = TargetPlatform.macOS;", None),
            (INLINE + b"\n+final channel = MethodChannel('native');", None),
        ]:
            with self.subTest(line=line):
                git.side_effect = [b"false", b"b" * 40, WIDGET + b"\0", b"+" + line, source]
                self.assertEqual(plan("a" * 40, "c" * 40)[0], ALL)

    @patch("select_mac.git")
    def test_keyboard_input_does_not_mask_other_paths_or_moves(self, git):
        for other, delta, expected in [
            (b"apps/guidecast/lib/keyboard.dart", b"+" + INLINE, ALL),
            (b"apps/guidecast/test/helper.dart", b"+" + INLINE, ALL),
            (b"packages/shared/network/network_dio/test/client_test.dart", b"+" + INLINE, ALL),
            (b"apps/guidecast/test/other_test.dart", b"-if (Platform.isMacOS)", ALL),
            (b"apps/guidecast/test/other_test.dart", b"+import 'package:player_mpv/player_mpv.dart';", ALL),
            (b"packages/shared/database/database_sqlite/lib/search.dart", None, {"sqlite"}),
            (b"unknown/keyboard_test.dart", None, ALL),
            (b".github/ci/select_mac.py", None, ALL),
        ]:
            with self.subTest(other=other, delta=delta):
                paths = WIDGET + b"\0" + other + b"\0"
                git.side_effect = [b"false", b"b" * 40, paths, b"-" + INLINE, widget(INLINE), delta]
                self.assertEqual(plan("a" * 40, "c" * 40)[0], expected)


if __name__ == "__main__":
    unittest.main()
