"""Synthetic ZIPs and SDK reports. No signing, keys, certificates or device."""
from contextlib import redirect_stderr, redirect_stdout
import hashlib
from io import BytesIO, StringIO
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET
import zipfile
import zlib

import check
from test_backup import TABLE, TREE
import verify_update


PIN = "ab" * 32
MARKER = "synthetic-detail"
LIBRARIES = ("libapp.so", "libflutter.so", "libsqlite3.so")
REPORT = f"""Verifies
Verified using v1 scheme (JAR signing): false
Verified using v2 scheme (APK Signature Scheme v2): true
Verified using v3 scheme (APK Signature Scheme v3): false
Verified using v3.1 scheme (APK Signature Scheme v3.1): false
Verified using v4 scheme (APK Signature Scheme v4): false
Verified for SourceStamp: false
Number of signers: 1
Signer #1 certificate DN: {MARKER}
Signer #1 certificate SHA-256 digest: {PIN}
Signer #1 public key SHA-256 digest: {PIN}
"""


def result(report=REPORT, code=0, error=""):
    return subprocess.CompletedProcess([], code, report, error)


def write_split(path, abi, libraries=LIBRARIES):
    elf_class, machine = check.TARGETS[abi]
    elf = b"\x7fELF" + bytes([elf_class, 1]) + bytes(12) + machine.to_bytes(2, "little")
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("res/a1.xml", b"")
        for name in libraries:
            archive.writestr(f"lib/{abi}/{name}", elf)


class UpdateChecks(unittest.TestCase):
    def setUp(self):
        directory = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.args = [str(directory), "1", "2", PIN.upper()]
        self.paths = []
        for abi in check.TARGETS:
            path = directory / f"app-{abi}-release.apk"
            self.paths.append(path)
            write_split(path, abi)

        self.manifest = ET.parse(check.SOURCE / "AndroidManifest.xml").getroot()
        self.manifest.set("package", check.APP)
        self.manifest.set(check.NS + "versionCode", "2")
        self.manifest.set(check.NS + "versionName", "0.0.2")
        ET.SubElement(self.manifest, "uses-sdk", {check.NS + "minSdkVersion": "26"})
        self.rules = (check.SOURCE / "res/xml/data_extraction_rules.xml").read_bytes()
        self.enterContext(patch("verify_update.sdk_root", return_value=Path("/fake/sdk")))
        self.run = self.enterContext(patch("subprocess.run", return_value=result()))
        self.read = self.enterContext(patch("subprocess.check_output", side_effect=self.sdk))

    def sdk(self, command, **options):
        self.assertEqual(options["stderr"], subprocess.PIPE)
        return {
            ("manifest", "print"): ET.tostring(self.manifest),
            ("dump", "xmltree", "--file", "AndroidManifest.xml"): TREE,
            ("dump", "resources"): TABLE,
            ("resources", "xml", "--file", "/res/a1.xml"): self.rules,
        }[command[1:-1]]

    def rejected(self, *args):
        output = StringIO()
        with redirect_stdout(output), redirect_stderr(output), self.assertRaises(SystemExit) as error:
            verify_update.main(args or self.args)
        self.assertFalse(output.getvalue())
        self.assertFalse(any(value in str(error.exception).lower() for value in (MARKER, PIN)))
        return str(error.exception)

    def test_both_final_hashes_only_after_verification_on_26_and_26_plus(self):
        expected = "".join(hashlib.sha256(p.read_bytes()).hexdigest() + "  " + p.name + "\n"
                           for p in self.paths)
        newer = REPORT.replace("Scheme v3): false", "Scheme v3): true")
        self.run.side_effect = [result(), result(newer)] * 2
        output = StringIO()
        with redirect_stdout(output), redirect_stderr(output):
            verify_update.main(self.args)
        self.assertEqual(output.getvalue(), expected)
        signer = Path("/fake/sdk/build-tools/36.0.0/apksigner")
        self.assertEqual([call.args[0] for call in self.run.call_args_list], [
            [signer, "verify", "--min-sdk-version", "26", *limit,
             "--verbose", "--print-certs", "-Werr", path]
            for path in self.paths for limit in (["--max-sdk-version", "26"], [])
        ])
        self.assertEqual(self.read.call_count, 8)
        self.assertCountEqual(self.paths[0].parent.iterdir(), self.paths)

    def test_missing_or_invalid_trusted_inputs_and_rollback(self):
        for previous, build, pin in (("0", "2", PIN), ("1", "02", PIN), ("2", "2", PIN),
                                     ("3", "2", PIN), ("1", "1000000000", PIN),
                                     ("1", "2", PIN[:-1]), ("1", "2", MARKER)):
            self.rejected(self.args[0], previous, build, pin)
        self.rejected(*self.args[:-1])
        self.paths[1].rename(self.paths[1].with_suffix(".other"))
        self.rejected()
        self.run.assert_not_called()

    def test_wrong_certificate_on_either_abi_or_platform_even_with_matching_public_key(self):
        for index in range(4):
            self.run.side_effect = [result()] * index + [result(REPORT.replace(PIN, "cd" * 32, 1))]
            self.rejected()

    def test_unsigned_failed_ambiguous_or_rotated_report(self):
        for invalid in (
            result(code=1, error="DOES NOT VERIFY\n" + MARKER),
            result(code=2, error=MARKER),
            result(error=MARKER),
            result(REPORT.replace("Verifies\n", "")),
            result(REPORT.replace("Scheme v2): true", "Scheme v2): false")),
            result(REPORT.replace("Scheme v3): false", "Scheme v3): true")),
            result(REPORT.replace("Scheme v3.1): false", "Scheme v3.1): true")),
            result(REPORT.replace("signers: 1", "signers: 2")),
            result(REPORT.replace("certificate SHA-256", "public key SHA-256")),
            result(REPORT + "Verified using v3 scheme (APK Signature Scheme v3): true\n"),
            result(REPORT + f"Signer #1 certificate SHA-256 digest: {PIN}\n"),
            result(REPORT + f"Signer #2 certificate SHA-256 digest: {PIN}\n"),
            result(REPORT + "Signer #1 certificate lineage: " + MARKER),
        ):
            self.run.return_value = invalid
            self.rejected()
        self.read.assert_not_called()

    def test_wrong_app_version_debug_and_sdk(self):
        for node, key, value in (
            (self.manifest, "package", MARKER),
            (self.manifest, check.NS + "versionCode", "3"),
            (self.manifest, check.NS + "versionCodeMajor", "1"),
            (self.manifest, check.NS + "versionName", "0.0.3"),
            (self.manifest.find("application"), check.NS + "debuggable", "true"),
            (self.manifest.find("application"), check.NS + "testOnly", "true"),
            (self.manifest.find("uses-sdk"), check.NS + "minSdkVersion", "27"),
        ):
            with patch.dict(node.attrib, {key: value}):
                self.rejected()

    def test_tv_home_rejects_disabled_or_permission_guarded_launchers(self):
        for path in ("application", "application/activity"):
            node = self.manifest.find(path)
            for key, value, message in (
                ("enabled", "false", f"TV {node.tag} disabled"),
                ("permission", MARKER, "TV launcher requires a permission"),
            ):
                change = {check.NS + key: value}
                with self.subTest(path=path, key=key), patch.dict(node.attrib, change):
                    self.assertEqual(self.rejected(), message)

    def test_tv_home_must_resolve_without_a_uri_or_mime_type(self):
        activity = self.manifest.find("application/activity")
        launcher = activity.find("intent-filter")
        for key, value in (("scheme", "https"), ("mimeType", "video/mp4")):
            data = ET.SubElement(launcher, "data", {check.NS + key: value})
            with self.subTest(key=key):
                self.assertEqual(self.rejected(), "Leanback launcher missing")
            launcher.remove(data)

        # A separate deep link does not constrain the launcher.
        link = ET.SubElement(activity, "intent-filter")
        ET.SubElement(link, "action", {check.NS + "name": "android.intent.action.VIEW"})
        ET.SubElement(link, "data", {check.NS + "scheme": "https"})
        activity.set(check.NS + "name", check.APP + ".MainActivity")
        activity.set(check.NS + "enabled", "true")
        self.manifest.find("application").set(check.NS + "enabled", "true")
        check.manifest(self.manifest, 2)

    def test_remote_setup_requires_explicitly_optional_touch_features(self):
        for name in ("android.hardware.touchscreen", "android.hardware.faketouch"):
            feature = self.manifest.find(f"uses-feature[@{check.NS}name='{name}']")
            for key, value in (("name", MARKER), ("required", "true")):
                change = {check.NS + key: value}
                with self.subTest(name=name, key=key), patch.dict(feature.attrib, change):
                    self.assertEqual(self.rejected(), "Touch required")
            # An omitted required attribute defaults to true, even if a later
            # declaration for the same hardware makes it optional.
            for required, message in (
                (name, "Touch required"),
                (name + ".multitouch.distinct", "Multitouch required"),
            ):
                extra = ET.Element("uses-feature", {check.NS + "name": required})
                self.manifest.insert(0, extra)
                with self.subTest(default_required=required):
                    self.assertEqual(self.rejected(), message)
                self.manifest.remove(extra)

    def test_incomplete_backup_rules_and_wrong_native_split(self):
        with patch.object(self, "rules", b"<data-extraction-rules/>"):
            self.rejected()
        self.paths[1].write_bytes(self.paths[0].read_bytes())
        self.rejected()

    def test_nested_or_duplicate_native_libraries_withhold_both_hashes(self):
        for abi, path in zip(check.TARGETS, self.paths):
            for lib in LIBRARIES:
                with self.subTest(abi=abi, nested=lib):
                    write_split(path, abi, [f"{MARKER}/{n}" if n == lib else n for n in LIBRARIES])
                    self.assertEqual(self.rejected(), "Nested native library")
                with self.subTest(abi=abi, duplicate=lib):
                    with self.assertWarns(UserWarning):
                        write_split(path, abi, (*LIBRARIES, lib))
                    self.assertEqual(self.rejected(), "Duplicate native library")
            write_split(path, abi)

    def test_malformed_native_entries_withhold_both_hashes_and_member_names(self):
        path = self.paths[1]
        name = f"lib/arm64-v8a/{MARKER}.so"
        with zipfile.ZipFile(path, "a") as archive:
            archive.writestr(name, b"\xff")  # Invalid DEFLATE block type.
        data = bytearray(path.read_bytes())
        # Set the flags and compression method on the last local and central headers.
        local = data.rindex(b"PK\x03\x04") + 6
        central = data.rindex(b"PK\x01\x02") + 8
        for flags, method, failure in (
            (1, zipfile.ZIP_STORED, RuntimeError),
            (0, 255, NotImplementedError),
            (0, zipfile.ZIP_DEFLATED, zlib.error),
        ):
            with self.subTest(method=method):
                for offset in (local, central):
                    struct.pack_into("<HH", data, offset, flags, method)
                path.write_bytes(data)
                with zipfile.ZipFile(path) as archive, self.assertRaises(failure):
                    archive.read(name)
                self.assertEqual(self.rejected(),
                                 "Cannot inspect the APK pair with the configured Android SDK")

    def test_unknown_resource_encoding_is_redacted(self):
        self.rules = f'<?xml version="1.0" encoding="{MARKER}"?><rules/>'.encode()
        self.assertEqual(self.rejected(), "Cannot inspect the APK pair with the configured Android SDK")

    def test_unsigned_checks_still_exclude_signature_entries(self):
        path = self.paths[0]
        args = (path, "armeabi-v7a", "analyzer", "aapt2", 2)
        self.assertEqual(check.apk(*args), check.checksum(path))
        with zipfile.ZipFile(path) as archive:
            names = archive.namelist()
            header = BytesIO()
            header.seek(archive.start_dir - 16)
            header.write(b"APK Sig Block 42")
        with patch.object(zipfile.ZipFile, "namelist", return_value=names + ["META-INF/TEST.SF"]):
            with self.assertRaisesRegex(SystemExit, "Unexpected JAR signature"):
                check.apk(*args)
        with patch.object(Path, "open", return_value=header):
            with self.assertRaisesRegex(SystemExit, "Unexpected APK signature"):
                check.apk(*args)

    def test_sdk_errors_are_private_and_changed_bytes_withhold_both_hashes(self):
        self.run.side_effect = subprocess.TimeoutExpired(MARKER, 60)
        self.rejected()

        def replace_first_during_second(command, **options):
            if command[-1] == self.paths[1]:
                with zipfile.ZipFile(self.paths[0], "a") as archive:
                    archive.comment = b"changed"
            return result()

        self.run.side_effect = replace_first_during_second
        self.rejected()
