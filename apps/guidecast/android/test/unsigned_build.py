"""Run only after unsigned assembly, using the SDK without any signing inputs."""
import unittest

import check
import verify_update


class UnsignedBuildChecks(unittest.TestCase):
    def test_sdk_rejects_each_unsigned_package_before_the_pin_check(self):
        signer = verify_update.sdk_root() / "build-tools/36.0.0/apksigner"
        output = check.ANDROID.parent / "build/app/outputs/flutter-apk"
        for abi in check.TARGETS:
            path = output / f"app-{abi}-release.apk"
            with self.subTest(abi=abi), self.assertRaisesRegex(
                    SystemExit, "^Android rejected the APK signature$"):
                verify_update.verify_signature(signer, path, "00" * 32)
