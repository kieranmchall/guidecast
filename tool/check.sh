#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
flutter pub get --enforce-lockfile
dart pub workspace list
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos
dart run tool/check_design.dart

# Run every workspace suite, including all consumers of shared components.
while IFS= read -r package; do
  [[ -d "$package/test" ]] || continue
  if grep -q 'sdk: flutter' "$package/pubspec.yaml"; then
    (cd "$package" && flutter test --no-pub --reporter expanded)
  else
    (cd "$package" && dart test --reporter expanded)
  fi
done < <(dart pub workspace list | awk 'NR > 1 {print $2}')
