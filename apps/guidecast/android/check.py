"""Local Android TV checks. APK mode additionally inspects both compiled outputs."""
from pathlib import Path
import argparse
import hashlib
import subprocess
import tempfile
import xml.etree.ElementTree as ET
import zipfile

ANDROID = Path(__file__).resolve().parent
SOURCE = ANDROID / "app/src/main"
APP = "com.kieranmchall.guidecast"
NS = "{http://schemas.android.com/apk/res/android}"
TARGETS = {"armeabi-v7a": (1, 40), "arm64-v8a": (2, 183)}


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def manifest(root, build=None):
    app = root.find("application")
    require(app is not None, "Missing application")
    require(app.get(NS + "allowBackup") == "false", "Backups enabled")
    require(app.get(NS + "fullBackupContent") == "false", "Full backups enabled")
    require(app.get(NS + "dataExtractionRules"), "Missing transfer policy")
    require(app.get(NS + "banner"), "Missing TV banner")
    require(app.get(NS + "usesCleartextTraffic") == "false", "Cleartext enabled")
    features = {f.get(NS + "name"): f.get(NS + "required", "true")
                for f in root.findall("uses-feature")}
    require(features.get("android.software.leanback") == "true", "TV feature missing")
    require(features.get("android.hardware.touchscreen") == "false", "Touch required")
    require(any(p.get(NS + "name") == "android.permission.INTERNET"
                for p in root.findall("uses-permission")), "Network unavailable")
    launchers = [activity for activity in app.findall("activity")
                 if activity.get(NS + "name") in (".MainActivity", APP + ".MainActivity")]
    require(len(launchers) == 1 and launchers[0].get(NS + "exported") == "true",
            "TV activity missing")
    require(any(
        any(a.get(NS + "name") == "android.intent.action.MAIN" for a in f.findall("action"))
        and {"android.intent.category.LEANBACK_LAUNCHER",
             "android.intent.category.LAUNCHER"} <= {c.get(NS + "name")
                                                     for c in f.findall("category")}
        for f in launchers[0].findall("intent-filter")
    ), "Leanback launcher missing")
    if build is not None:
        require(root.get("package") == APP, "Unexpected APK identity")
        require(root.get(NS + "versionCode") == str(build), "Unexpected version code")
        sdk = root.find("uses-sdk")
        require(sdk is not None and sdk.get(NS + "minSdkVersion") == "26",
                "APK minimum SDK mismatch")
        require(app.get(NS + "debuggable", "false") == "false", "Debuggable APK")


def sources():
    root = ET.parse(SOURCE / "AndroidManifest.xml").getroot()
    manifest(root)
    require(root.find("application").get(NS + "dataExtractionRules") ==
            "@xml/data_extraction_rules", "Transfer rules not linked")
    for resource in (SOURCE / "res/drawable").glob("*.xml"):
        ET.parse(resource)
    rules = ET.parse(SOURCE / "res/xml/data_extraction_rules.xml").getroot()
    domains = {"root", "file", "database", "sharedpref", "external",
               "device_root", "device_file", "device_database", "device_sharedpref"}
    for mode in ("cloud-backup", "device-transfer"):
        excluded = {item.get("domain") for item in rules.findall(mode + "/exclude")
                    if item.get("path") == "."}
        require(domains == excluded, "Incomplete exclusions for " + mode)
    require("force-version-code-ignoring-abi=true" in
            (ANDROID / "gradle.properties").read_text().splitlines(),
            "Split version codes must share the requested build number")
    script = (ANDROID / "app/build.gradle.kts").read_text()
    for entry in ('applicationId = "' + APP + '"', "minSdk = 26", "signingConfig = null",
                  'target = "lib/main_android.dart"'):
        require(entry in script, "Android build configuration mismatch")
    native = SOURCE / "java" / APP.replace(".", "/")
    with tempfile.TemporaryDirectory() as work:
        subprocess.run(["java", "-m", "jdk.compiler/com.sun.tools.javac.Main",
                        "-source", "17", "-target", "17", "-Xlint:-options",
                        "-d", work, native / "VaultStore.java",
                        ANDROID / "test/VaultStoreTest.java"], check=True)
        subprocess.run(["java", "-cp", work, APP + ".VaultStoreTest", work], check=True)
    print("TV launcher, SDK, backup and storage checks passed.")


def apk(path, abi, analyzer, build):
    xml = subprocess.check_output([analyzer, "manifest", "print", path])
    manifest(ET.fromstring(xml), build)
    elf_class, machine = TARGETS[abi]
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        require(not any(n.upper().startswith("META-INF/") and
                        n.upper().endswith((".SF", ".RSA", ".DSA", ".EC"))
                        for n in names), "Unexpected JAR signature")
        with path.open("rb") as binary:
            binary.seek(archive.start_dir - 16)
            require(binary.read(16) != b"APK Sig Block 42", "Unexpected APK signature")
        libs = [n for n in names if n.startswith("lib/") and n.endswith(".so")]
        require({n.split("/")[1] for n in libs} == {abi}, "Unexpected ABI in split")
        require({"libapp.so", "libflutter.so", "libsqlite3.so"} <=
                {Path(n).name for n in libs}, "Missing native library")
        for name in libs:
            with archive.open(name) as binary:
                elf = binary.read(20)
            require(elf[:4] == b"\x7fELF" and elf[4:6] == bytes([elf_class, 1])
                    and int.from_bytes(elf[18:20], "little") == machine,
                    "Wrong native architecture")
    with path.open("rb") as binary:
        return hashlib.file_digest(binary, "sha256").hexdigest() + "  " + path.name


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--apkanalyzer", type=Path)
    parser.add_argument("--build", type=int)
    args = parser.parse_args()
    if args.apkanalyzer is None:
        sources()
        return
    require(args.build is not None, "Missing build number")
    output = ANDROID.parent / "build/app/outputs/flutter-apk"
    lines = [apk(output / f"app-{abi}-release.apk", abi, args.apkanalyzer, args.build)
             for abi in TARGETS]
    (output / "SHA256SUMS.unsigned").write_text("\n".join(lines) + "\n")
    print("Both unsigned TV APKs and their ARM libraries passed inspection.")


if __name__ == "__main__":
    main()
