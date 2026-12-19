"""Read-only verification of an externally signed, same-certificate TV update."""
import os
from pathlib import Path
import re
import subprocess
import sys

from check import MIN_SDK, NS, TARGETS, checksum, inspect_apk, require


def sdk_root():
    sdk = Path(os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT") or "")
    require(sdk.is_absolute(), "Set ANDROID_HOME to the trusted Android SDK directory")
    return sdk


def check_report(report, pin, minimum_only):
    lines = report.splitlines()
    require(lines[:1] == ["Verifies"], "Missing Android verification result")
    fields = {}
    for line in lines[1:]:
        name, separator, value = line.partition(": ")
        require(separator and name not in fields, "Ambiguous Android verification result")
        fields[name] = value

    # Accept only the known Build Tools 36 report. No additional signers,
    # rotation records, source stamps or substitute public key fingerprints.
    details = {
        "Signer #1 certificate DN", "Signer #1 certificate SHA-1 digest",
        "Signer #1 certificate MD5 digest", "Signer #1 key algorithm",
        "Signer #1 key size (bits)", "Signer #1 public key SHA-256 digest",
        "Signer #1 public key SHA-1 digest", "Signer #1 public key MD5 digest",
    }
    expected = {
        "Verified using v1 scheme (JAR signing)": {"true", "false"},
        "Verified using v2 scheme (APK Signature Scheme v2)": {"true"},
        "Verified using v3 scheme (APK Signature Scheme v3)": {"false"} if minimum_only
                                                               else {"true", "false"},
        "Verified using v3.1 scheme (APK Signature Scheme v3.1)": {"false"},
        "Verified using v4 scheme (APK Signature Scheme v4)": {"false"},
        "Verified for SourceStamp": {"false"},
        "Number of signers": {"1"},
        "Signer #1 certificate SHA-256 digest": {pin.lower()},
    }
    require(fields.keys() - details == expected.keys() and
            all(fields[name] in allowed for name, allowed in expected.items()),
            "Expected one unrotated APK signer matching the trusted certificate")


def verify_signature(signer, path, pin):
    # Check the v2 signer seen on API 25 separately. A newer Android version
    # could select a different signer via a v3 proof of rotation.
    for limit in (["--max-sdk-version", MIN_SDK], []):
        result = subprocess.run(
            [signer, "verify", "--min-sdk-version", MIN_SDK, *limit,
             "--verbose", "--print-certs", "-Werr", path],
            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60,
        )
        if result.returncode == 1 and "DOES NOT VERIFY" in result.stderr.splitlines():
            raise SystemExit("Android rejected the APK signature")
        require(result.returncode == 0 and not result.stderr.strip(),
                "Unable to verify the APK with Android build tools 36.0.0")
        check_report(result.stdout, pin, minimum_only=bool(limit))


def verify_update(directory, previous, build, pin):
    require(all(re.fullmatch(r"[1-9][0-9]{0,8}", value) for value in (previous, build)),
            "Supply positive build numbers of up to nine digits")
    require(int(build) > int(previous), "Update build must exceed the last trusted build")
    require(re.fullmatch(r"[0-9a-fA-F]{64}", pin), "Supply the trusted certificate SHA-256 in hex")
    sdk = sdk_root()
    tools = sdk / "build-tools/36.0.0"
    analyzer = sdk / "cmdline-tools/latest/bin/apkanalyzer"
    paths = {abi: directory.absolute() / f"app-{abi}-release.apk" for abi in TARGETS}
    require(all(not path.is_symlink() and path.is_file() for path in paths.values()),
            "Supply both TV APKs as regular files")
    before = [checksum(path) for path in paths.values()]
    for abi, path in paths.items():
        verify_signature(tools / "apksigner", path, pin)
        root = inspect_apk(path, abi, analyzer, tools / "aapt2", build)
        require(root.get(NS + "versionName") == "0.0." + build and
                root.get(NS + "versionCodeMajor", "0") == "0", "Unexpected update version")
        require(root.find("application").get(NS + "testOnly", "false") == "false",
                "Test-only APK")
    after = [checksum(path) for path in paths.values()]
    require(after == before, "TV APKs changed during verification")
    return after


def main(args):
    require(len(args) == 4, "Usage: verify_update.py DIRECTORY PREVIOUS_BUILD BUILD CERTIFICATE_SHA256")
    try:
        lines = verify_update(Path(args[0]), *args[1:])
    except Exception:
        # ZIP codecs, XML parsers and SDK tools can embed input details in
        # errors. Only deliberate SystemExit messages may cross the CLI boundary.
        raise SystemExit("Cannot inspect the APK pair with the configured Android SDK") from None
    print("\n".join(lines))


if __name__ == "__main__":
    main(sys.argv[1:])
