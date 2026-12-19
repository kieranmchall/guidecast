"""Local Android TV checks. APK mode additionally inspects both compiled outputs."""
from pathlib import Path
import argparse
import hashlib
import re
import struct
import sys
import subprocess
import tempfile
import xml.etree.ElementTree as ET
import zipfile

ANDROID = Path(__file__).resolve().parent
SOURCE = ANDROID / "app/src/main"
APP = "com.kieranmchall.guidecast"
NS = "{http://schemas.android.com/apk/res/android}"
MIN_SDK = "25"
TARGETS = {"armeabi-v7a": (1, 40), "arm64-v8a": (2, 183)}
TOUCH_FEATURES = ("android.hardware.touchscreen", "android.hardware.faketouch")


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def touch_free_group(group):
    # Android requires every member of a group, even with required="false".
    names = [f.get(NS + "name", "") for f in group.findall("uses-feature")]
    return bool(names) and not any(
        name == touch or name.startswith(touch + ".")
        for name in names for touch in TOUCH_FEATURES
    )


def manifest(root, build=None):
    app = root.find("application")
    require(app is not None, "Missing application")
    require(app.get(NS + "enabled", "true") == "true", "TV application disabled")
    require(app.get(NS + "allowBackup") == "false", "Backups enabled")
    require(app.get(NS + "fullBackupContent") == "false", "Full backups enabled")
    require(app.get(NS + "dataExtractionRules"), "Missing transfer policy")
    require(app.get(NS + "banner"), "Missing TV banner")
    require(app.get(NS + "usesCleartextTraffic") == "false", "Cleartext enabled")
    # A later optional declaration must not hide a required feature.
    features = {}
    for feature in root.findall("uses-feature"):
        name = feature.get(NS + "name", "")
        features.setdefault(name, set()).add(feature.get(NS + "required", "true"))
    require(features.get("android.software.leanback") == {"true"}, "TV feature missing")
    for touch in TOUCH_FEATURES:
        require(features.get(touch) == {"false"}, "Touch required")
        require(all(values == {"false"} for name, values in features.items()
                    if name.startswith(touch + ".")), "Multitouch required")
    # Groups are alternatives. Direct feature requirements apply to all of them.
    groups = root.findall("feature-group")
    require(not groups or any(touch_free_group(group) for group in groups),
            "Touch required by feature groups")
    # Configuration alternatives can also require a finger or stylus. SDK
    # dumps may use numeric values for undefined (0) and notouch (1).
    configs = root.findall("uses-configuration")
    require(not configs or any(
        re.fullmatch(r"notouch|(?:0x)?0*[01]", c.get(NS + "reqTouchScreen", "notouch"))
        for c in configs
    ), "Touch required by device configurations")
    require(any(p.get(NS + "name") == "android.permission.INTERNET"
                for p in root.findall("uses-permission")), "Network unavailable")
    launchers = [activity for activity in app.findall("activity")
                 if activity.get(NS + "name") in (".MainActivity", APP + ".MainActivity")]
    require(len(launchers) == 1 and launchers[0].get(NS + "exported") == "true",
            "TV activity missing")
    launcher = launchers[0]
    require(launcher.get(NS + "enabled", "true") == "true", "TV activity disabled")
    require(not launcher.get(NS + "permission", app.get(NS + "permission")),
            "TV launcher requires a permission")
    # TV Home supplies neither a URI nor a MIME type with MAIN.
    require(any(
        f.find("data") is None
        and any(a.get(NS + "name") == "android.intent.action.MAIN" for a in f.findall("action"))
        and {"android.intent.category.LEANBACK_LAUNCHER",
             "android.intent.category.LAUNCHER"} <= {c.get(NS + "name")
                                                     for c in f.findall("category")}
        for f in launcher.findall("intent-filter")
    ), "Leanback launcher missing")
    if build is not None:
        require(root.get("package") == APP, "Unexpected APK identity")
        require(root.get(NS + "versionCode") == str(build), "Unexpected version code")
        sdk = root.findall("uses-sdk")
        require(len(sdk) == 1 and sdk[0].get(NS + "minSdkVersion") == MIN_SDK,
                "APK minimum SDK mismatch")
        require(sdk[0].get(NS + "targetSdkVersion") == "36", "APK target SDK mismatch")
        require(app.get(NS + "debuggable", "false") == "false", "Debuggable APK")


def transfer_policy(rules):
    domains = {"root", "file", "database", "sharedpref", "external",
               "device_root", "device_file", "device_database", "device_sharedpref"}
    require(rules.tag == "data-extraction-rules" and
            sorted(section.tag for section in rules) == ["cloud-backup", "device-transfer"],
            "Expected one cloud and one device transfer policy")
    for section in rules:
        excluded = {item.get("domain") for item in section
                    if item.tag == "exclude" and item.get("path") == "." and not len(item)}
        require(domains == excluded and len(section) == len(domains),
                "Incomplete exclusions for " + section.tag)


def transfer_resource(tree, table, names):
    # Resolve the compiled reference, even if the optimizer renamed the file.
    refs = re.findall(r"^\s*A: http://schemas\.android\.com/apk/res/android:"
                      r"dataExtractionRules\(0x[0-9a-f]{8}\)=@(0x[0-9a-f]{8})(?=\s|$)",
                      tree, re.MULTILINE)
    require(len(refs) == 1, "Missing or ambiguous compiled transfer reference")
    rows = table.splitlines()
    entries = [i for i, row in enumerate(rows) if row.split()[:2] == ["resource", refs[0]]]
    require(len(entries) == 1 and rows[entries[0]].split()[2:3] == ["xml/data_extraction_rules"],
            "Wrong compiled transfer resource")

    # A configuration-specific override could restore backups on some devices.
    index = entries[0]
    indent = len(rows[index]) - len(rows[index].lstrip())
    values = []
    for row in rows[index + 1:]:
        if len(row) - len(row.lstrip()) <= indent:
            break
        values.append(row.strip())
    require(len(values) == 1, "Expected a single transfer resource configuration")
    match = re.fullmatch(r"\(\) \(file\) (res/[\w./-]+\.xml)(?: type=XML)?(?: src=.*)?", values[0])
    require(match and ".." not in match[1] and names.count(match[1]) == 1,
            "Missing or ambiguous default transfer file")
    return match[1]


def sources():
    root = ET.parse(SOURCE / "AndroidManifest.xml").getroot()
    manifest(root)
    require(root.find("application").get(NS + "dataExtractionRules") ==
            "@xml/data_extraction_rules", "Transfer rules not linked")
    for resource in (SOURCE / "res/drawable").glob("*.xml"):
        ET.parse(resource)
    transfer_policy(ET.parse(SOURCE / "res/xml/data_extraction_rules.xml").getroot())
    subprocess.run([sys.executable, "-B", "-m", "unittest", "discover",
                    "-s", "test", "-p", "test_*.py"], cwd=ANDROID, check=True)
    require("force-version-code-ignoring-abi=true" in
            (ANDROID / "gradle.properties").read_text().splitlines(),
            "Split version codes must share the requested build number")
    script = (ANDROID / "app/build.gradle.kts").read_text()
    for entry in ('applicationId = "' + APP + '"', f"minSdk = {MIN_SDK}", "signingConfig = null",
                  "compileSdk = flutter.compileSdkVersion", "targetSdk = flutter.targetSdkVersion",
                  'fatal += "NewApi"',
                  'target = "lib/main_android.dart"'):
        require(entry in script, "Android build configuration mismatch")
    require('val media3 = "1.6.1"' in script and
            all(f'implementation("androidx.media3:{name}:$media3")' in script
                for name in ("media3-exoplayer", "media3-exoplayer-hls")),
            "Expected pinned ExoPlayer and HLS")
    native = SOURCE / "java" / APP.replace(".", "/")
    require(not any((native / name).exists() for name in
                    ("AndroidAudioDecode.java", "PcmOutput.java", "AndroidPcmTrack.java")),
            "Custom PCM path must remain outside production")
    with tempfile.TemporaryDirectory() as work:
        subprocess.run(["java", "-m", "jdk.compiler/com.sun.tools.javac.Main",
                        "-source", "17", "-target", "17", "-Xlint:-options",
                        "-d", work, native / "VaultStore.java",
                        native / "PlaybackFocus.java", native / "ControlledMedia.java",
                        ANDROID / "test/ControlledMediaTest.java",
                        native / "Media3Input.java", ANDROID / "test/Media3InputTest.java",
                        native / "Media3Failure.java", ANDROID / "test/Media3FailureTest.java",
                        native / "FlutterVideoTexture.java",
                        native / "Media3Host.java", ANDROID / "test/Media3HostTest.java",
                        native / "Media3Session.java", ANDROID / "test/Media3SessionTest.java",
                        *sorted((ANDROID / "test/framework/io").rglob("*.java")),
                        *sorted((ANDROID / "test/framework/androidx").rglob("*.java")),
                        ANDROID / "test/VaultStoreTest.java", ANDROID / "test/legacy/MediaFocus.java",
                        ANDROID / "test/MediaFocusTest.java", native / "VideoOutput.java",
                        ANDROID / "test/VideoOutputTest.java", native / "VideoDecode.java",
                        native / "ProbeClose.java", native / "ProbeSource.java",
                        native / "ProbeAudio.java", ANDROID / "test/ProbeAudioTest.java",
                        *sorted((ANDROID / "test/framework/android").rglob("*.java")),
                        ANDROID / "test/legacy/AndroidAudioDecode.java", ANDROID / "test/AndroidAudioDecodeTest.java",
                        ANDROID / "test/legacy/PcmOutput.java", ANDROID / "test/PcmOutputTest.java",
                        ANDROID / "test/VideoDecodeTest.java"], check=True)
        subprocess.run(["java", "-cp", work, APP + ".Media3HostTest"], check=True,
                       timeout=10)
        subprocess.run(["java", "-cp", work, APP + ".Media3SessionTest"], check=True,
                       timeout=10)
        subprocess.run(["java", "-cp", work, APP + ".Media3FailureTest"], check=True,
                       timeout=10)
        subprocess.run(["java", "-cp", work, APP + ".ControlledMediaTest"], check=True,
                       timeout=10)
        subprocess.run(["java", "-cp", work, APP + ".Media3InputTest"], check=True,
                       timeout=10)
        subprocess.run(["java", "-cp", work, APP + ".AndroidAudioDecodeTest"], check=True,
                       timeout=10)
        subprocess.run(["java", "-cp", work, APP + ".PcmOutputTest"], check=True,
                       timeout=10)
        subprocess.run(["java", "-cp", work, APP + ".ProbeAudioTest"], check=True,
                       timeout=10)
        subprocess.run(["java", "-cp", work, APP + ".VideoDecodeTest"], check=True,
                       timeout=10)
        subprocess.run(["java", "-cp", work, APP + ".VideoOutputTest"], check=True,
                       timeout=10)
        subprocess.run(["java", "-cp", work, APP + ".MediaFocusTest"], check=True)
        subprocess.run(["java", "-cp", work, APP + ".VaultStoreTest", work], check=True)
    print("TV launcher, SDK, backup and storage checks passed.")


def native_minimum(elf):
    # The two pinned NDK libraries carry one Android NT_VERSION note in a
    # PT_NOTE segment near the ELF header. Inspect only the bounded prefix.
    # Dart's generated libapp.so is an AOT snapshot with no NDK note.
    small = elf[4] == 1
    table = struct.unpack_from("<I" if small else "<Q", elf, 28 if small else 32)[0]
    size, count = struct.unpack_from("<HH", elf, 42 if small else 54)
    invalid = "Invalid native SDK metadata"
    require(size == (32 if small else 56) and 0 < count <= 128 and
            table + count * size <= len(elf), invalid)
    minimum = None
    for entry in range(table, table + count * size, size):
        if struct.unpack_from("<I", elf, entry)[0] != 4:  # PT_NOTE
            continue
        offset, length = struct.unpack_from("<I8xI" if small else "<4xQ16xQ", elf, entry + 4)
        end = offset + length
        require(end <= len(elf), invalid)
        while offset < end:
            require(offset + 12 <= end, invalid)
            names, data, kind = struct.unpack_from("<III", elf, offset)
            start = offset + 12
            payload = start + ((names + 3) & ~3)
            offset = payload + ((data + 3) & ~3)
            require(offset <= end, invalid)
            if kind == 1 and elf[start:start + names] == b"Android\0":
                require(data >= 4 and minimum is None, invalid)
                minimum = struct.unpack_from("<I", elf, payload)[0]
    require(minimum, invalid)
    require(minimum <= int(MIN_SDK), "Native library requires newer Android")


def inspect_apk(path, abi, analyzer, aapt2, build):
    # Keep raw SDK diagnostics, including any input paths, out of the report.
    def read(*command, text=False):
        return subprocess.check_output(command, text=text, stderr=subprocess.PIPE)

    root = ET.fromstring(read(analyzer, "manifest", "print", path))
    manifest(root, build)
    elf_class, machine = TARGETS[abi]
    header_size = 52 if elf_class == 1 else 64
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        tree = read(aapt2, "dump", "xmltree", "--file", "AndroidManifest.xml", path, text=True)
        table = read(aapt2, "dump", "resources", path, text=True)
        resource = transfer_resource(tree, table, names)
        rules = read(analyzer, "resources", "xml", "--file", "/" + resource, path)
        transfer_policy(ET.fromstring(rules))
        libs = [n for n in names if n.startswith("lib/") and n.endswith(".so")]
        require({n.split("/")[1] for n in libs} == {abi}, "Unexpected ABI in split")
        require(all(n.count("/") == 2 for n in libs), "Nested native library")
        paths = set(libs)
        require(len(libs) == len(paths), "Duplicate native library")
        required = ("libapp.so", "libflutter.so", "libsqlite3.so")
        require(all(f"lib/{abi}/{name}" in paths for name in required), "Missing native library")
        for name in libs:
            with archive.open(name) as binary:
                dependency = name in (f"lib/{abi}/libflutter.so", f"lib/{abi}/libsqlite3.so")
                elf = binary.read(65536 if dependency else header_size)
            require(len(elf) >= header_size, "Truncated native ELF header")
            require(elf[:4] == b"\x7fELF" and elf[4:6] == bytes([elf_class, 1])
                    and int.from_bytes(elf[18:20], "little") == machine,
                    "Wrong native architecture")
            if dependency:
                native_minimum(elf)
    return root


def checksum(path):
    with path.open("rb") as binary:
        return hashlib.file_digest(binary, "sha256").hexdigest() + "  " + path.name


def apk(path, abi, analyzer, aapt2, build):
    inspect_apk(path, abi, analyzer, aapt2, build)
    with zipfile.ZipFile(path) as archive:
        require(not any(n.upper().startswith("META-INF/") and
                        n.upper().endswith((".SF", ".RSA", ".DSA", ".EC"))
                        for n in archive.namelist()), "Unexpected JAR signature")
        with path.open("rb") as binary:
            binary.seek(archive.start_dir - 16)
            require(binary.read(16) != b"APK Sig Block 42", "Unexpected APK signature")
    return checksum(path)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--apkanalyzer", type=Path)
    parser.add_argument("--aapt2", type=Path)
    parser.add_argument("--build", type=int)
    args = parser.parse_args()
    if args.apkanalyzer is None and args.aapt2 is None and args.build is None:
        sources()
        return
    require(args.apkanalyzer and args.aapt2 and args.build is not None,
            "APK checks require apkanalyzer, aapt2 and build number")
    output = ANDROID.parent / "build/app/outputs/flutter-apk"
    sums = output / "SHA256SUMS.unsigned"
    try:
        # Remove a previous build's checksums before inspecting either split.
        sums.unlink(missing_ok=True)
        lines = [apk(output / f"app-{abi}-release.apk", abi, args.apkanalyzer, args.aapt2, args.build)
                 for abi in TARGETS]
        with tempfile.TemporaryDirectory(dir=output) as staging:
            pending = Path(staging) / sums.name
            pending.write_text("\n".join(lines) + "\n")
            pending.replace(sums)
    except Exception:
        # SDK, ZIP and XML exceptions can contain input details. Preserve
        # only the fixed SystemExit messages from the deliberate checks.
        raise SystemExit("Cannot inspect the APK pair with the configured Android SDK") from None
    print("Both unsigned TV APKs and their ARM libraries passed inspection.")


if __name__ == "__main__":
    main()
