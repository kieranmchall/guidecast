import unittest
from unittest.mock import patch

from select_mac import ALL, plan, selection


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
    def test_native_boundaries_outside_adapters(self, git):
        lib = b"apps/guidecast/lib/library.dart\0"
        test = b"apps/guidecast/test/guide_logo_test.dart\0"
        sqlite = b"+import 'package:database_sqlite/database_sqlite.dart';"
        for path, delta, expected in [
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


if __name__ == "__main__":
    unittest.main()
