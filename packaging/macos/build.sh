#!/bin/bash
# Build from the checked-out tree only. Never copy an installed app or profile.
set -euo pipefail
umask 022
unset XTREAM_BASE_URL XTREAM_USERNAME XTREAM_PASSWORD
cd "$(dirname "$0")/../.."
[[ "$(uname -m)" == arm64 && "$(uname -s)" == Darwin ]]
revision=$(git rev-parse HEAD)
[[ "$revision" == "${BUILD_SHA:-$revision}" ]]
[[ -f /opt/homebrew/opt/mpv/lib/libmpv.2.dylib ]]
dest="$PWD/dist"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
assets="$work/release"
volume="$work/volume"
app="$volume/Guidecast Nightly.app"
contents="$app/Contents"
frameworks="$contents/Frameworks"
mkdir -p "$assets" "$contents"/{MacOS,Resources,Frameworks} "$dest"
flutter pub get --enforce-lockfile
(
  cd apps/guidecast
  flutter assemble -o "$assets" -dTargetPlatform=darwin -dDarwinArchs=arm64 \
    -dBuildMode=release -dTargetFile=lib/main.dart -dTreeShakeIcons=false \
    -dDartObfuscation=false -dTrackWidgetCreation=false -dCodesignIdentity=- \
    release_macos_bundle_flutter_assets
)
cp -R "$assets/"*.framework "$assets/native_assets/"*.framework "$frameworks/"
python3 - "$contents/Info.plist" "$revision" <<'PY'
from datetime import datetime, timezone
import plistlib
import sys
stamp = datetime.now(timezone.utc)
info = dict(
    CFBundleIdentifier="io.github.kieranmchall.guidecast.nightly",
    CFBundleName="Guidecast Nightly",
    CFBundleExecutable="GuidecastNightly",
    CFBundlePackageType="APPL",
    CFBundleShortVersionString=stamp.strftime("%Y.%m.%d"),
    CFBundleVersion=str(int(stamp.timestamp())),
    GuidecastRevision=sys.argv[2],
    LSMinimumSystemVersion="15.0",
    NSHighResolutionCapable=True,
    NSPrincipalClass="NSApplication",
    NSApplicationSupportsAutomaticTermination=False,
)
with open(sys.argv[1], "wb") as file:
    plistlib.dump(info, file)
PY
clang -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 -isysroot "$(xcrun --sdk macosx --show-sdk-path)" \
  -F"$frameworks" -framework FlutterMacOS -Wl,-needed_framework,App -framework Cocoa \
  -Wl,-rpath,@executable_path/../Frameworks packaging/macos/main.m -o "$contents/MacOS/GuidecastNightly"
chmod -R a+rX "$app"
for framework in "$frameworks/"*.framework; do
  binary=$(plutil -extract CFBundleExecutable raw "$framework/Resources/Info.plist")
  lipo "$framework/$binary" -verify_arch arm64
  codesign --force --sign - --timestamp=none "$framework"
done
test -s "$frameworks/App.framework/Resources/flutter_assets/NOTICES.Z"
otool -L "$frameworks/guidecast_mpv.framework/guidecast_mpv" > "$work/deps"
grep -Fq '/opt/homebrew/opt/mpv/lib/libmpv.2.dylib' "$work/deps"
for required in FlutterMacOS App guidecast_keychain sqlite3; do
  test -f "$frameworks/$required.framework/$required"
done
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --deep "$app"
codesign -dv "$app" 2>&1 | grep -F 'Signature=adhoc'
ln -s /Applications "$volume/Applications"
cp packaging/macos/INSTALL.md "$volume/INSTALL.txt"
image="$dest/Guidecast-Nightly-arm64.dmg"
hdiutil create -quiet -ov -volname "Guidecast Nightly" -srcfolder "$volume" -format UDZO "$image"
hdiutil verify -quiet "$image"
(cd "$dest" && shasum -a 256 Guidecast-Nightly-arm64.dmg)
