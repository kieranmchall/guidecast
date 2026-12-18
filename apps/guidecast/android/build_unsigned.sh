#!/usr/bin/env bash
# Run from the repository root after the locked workspace bootstrap.
set -euo pipefail
unset XTREAM_BASE_URL XTREAM_USERNAME XTREAM_PASSWORD
cd "$(dirname "$0")/.."

build="${1:-1}"
if [[ ! "$build" =~ ^[1-9][0-9]{0,8}$ || $# -gt 1 ]]; then
  echo 'Expected one positive Android build number (up to nine digits).' >&2
  exit 64
fi
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
analyzer="$sdk/cmdline-tools/latest/bin/apkanalyzer"
aapt2="$sdk/build-tools/36.0.0/aapt2"
if [[ -z "$sdk" || ! -x "$analyzer" || ! -d "$sdk/platforms/android-36" ||
      ! -d "$sdk/ndk/28.2.13676358" || ! -x "$aapt2" ]]; then
  echo 'Need Android SDK 36, build tools 36.0.0, NDK 28.2.13676358 and command-line tools.' >&2
  exit 69
fi
flutter pub get --offline --enforce-lockfile
# Flutter regenerates the native plugin registrant for release only when
# the build runs with pub enabled. The debug registrant loads integration_test,
# which Gradle correctly excludes from the release classpath.
lock_digest() {
  python3 -c 'import hashlib, pathlib; print(hashlib.sha256(pathlib.Path("../../pubspec.lock").read_bytes()).hexdigest())'
}
lock_before="$(lock_digest)"
flutter build apk --pub --release --split-per-abi \
  --target=lib/main_android.dart --target-platform=android-arm,android-arm64 \
  --build-name="0.0.$build" --build-number="$build"
if [[ "$(lock_digest)" != "$lock_before" ]]; then
  echo 'Release dependency resolution changed the locked workspace.' >&2
  exit 1
fi
python3 android/check.py --apkanalyzer "$analyzer" --aapt2 "$aapt2" --build "$build"
# Exercise the update verifier against the actual unsigned outputs.
(cd android && python3 -B -m unittest discover -s test -p unsigned_build.py)
