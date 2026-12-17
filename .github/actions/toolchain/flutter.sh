#!/usr/bin/env bash
set -euo pipefail
case "$RUNNER_OS-$RUNNER_ARCH" in
  Linux-X64) source="linux/flutter_linux_${SDK_VERSION}-stable.tar.xz" ;;
  macOS-ARM64) source="macos/flutter_macos_arm64_${SDK_VERSION}-stable.zip" ;;
  *) echo "Unsupported Flutter platform" >&2; exit 1 ;;
esac

archive=guidecast-sdk.archive
test ! -L "$archive"
if [[ ! -f "$archive" ]]; then
  curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 \
    "https://storage.googleapis.com/flutter_infra_release/releases/stable/$source" -o "$archive"
fi
echo "$SDK_SHA256  $archive" | shasum -a 256 -c -
case "$source" in
  *.zip) unzip -q "$archive" ;;
  *.tar.xz) tar -xJf "$archive" ;;
esac
echo "$PWD/flutter/bin" >> "$GITHUB_PATH"
