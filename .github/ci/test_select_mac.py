import unittest
from unittest.mock import patch

from select_mac import ALL, plan, selection


class Selection(unittest.TestCase):
    def test_input_matrix(self):
        cases = {
            "README.md": set(),
            "packages/features/library/library_domain/lib/library_domain.dart": set(),
            "examples/gallery/lib/main.dart": set(),
            "packages/shared/vault/vault_platform/src/keychain.m": {"host", "vault"},
            "packages/features/account/account_data/lib/account_data.dart": {"host", "vault"},
            "packages/shared/player/player_mpv/src/bridge.c": {"host", "player"},
            "packages/shared/network/network_core/lib/network_core.dart": {"host", "player", "vault"},
            "packages/shared/database/database_sqlite/lib/database_sqlite.dart": {"host", "sqlite"},
            "packages/shared/design_system/lib/src/video.dart": {"host", "player"},
            "apps/guidecast/lib/library.dart": ALL,
            "apps/guidecast/test/goldens/image.png": ALL,
            "pubspec.lock": ALL,
            ".github/workflows/checks.yml": ALL,
            "packages/shared/player/unknown.bin": ALL,
            "unrecognised": ALL,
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

    def test_private_input_and_credential_dependencies(self):
        cases = {
            "features/guide/guide_domain/lib/guide_domain.dart": set(),
            "features/guide/guide_application/lib/guide_application.dart": set(),
            "features/guide/guide_presentation/lib/guide_presentation.dart": set(),
            "features/guide/guide_presentation/lib/src_extra.dart": set(),
            "features/guide/guide_presentation/test/extra_test.dart": set(),
            "features/guide/guide_data/lib/src/extra.dart": {"player", "sqlite"},
            "shared/design_system/lib/src/controls.dart": {"player"},
            "shared/design_system/lib/design_system.dart": {"player"},
            "shared/database/database_core/lib/database_core.dart": {"sqlite"},
            "shared/player/player_core/lib/player_core.dart": {"player"},
            "shared/player/player_mpv/lib/src/transport.dart": {"player"},
        }
        for path, additional in cases.items():
            with self.subTest(path=path):
                self.assertEqual(selection(["packages/" + path])[0], {"vault", "host"} | additional)

    @patch("select_mac.git")
    def test_deleted_and_renamed_paths(self, git):
        old = b"packages/shared/vault/vault_platform/src/keychain.m"
        new = b"packages/shared/player/player_mpv/src/bridge.c"
        for raw, expected in [
            (old + b"\0", {"vault", "host"}),
            (old + b"\0" + new + b"\0", {"vault", "player", "host"}),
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
    def test_new_platform_import_forces_full_checks(self, git):
        path = b"packages/features/library/library_domain/lib/library_domain.dart\0"
        git.side_effect = [b"false", b"b" * 40, path, b"", b"import 'dart:io';"]
        self.assertEqual(plan("a" * 40, "c" * 40)[0], ALL)


if __name__ == "__main__":
    unittest.main()
