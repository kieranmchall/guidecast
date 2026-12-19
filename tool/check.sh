#!/usr/bin/env bash
set -euo pipefail
unset XTREAM_BASE_URL XTREAM_USERNAME XTREAM_PASSWORD
# Fixed wall time for Linux schedule captures.
export TZ=UTC
cd "$(dirname "$0")/.."
flutter pub get --enforce-lockfile
dart pub workspace list
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos
dart run tool/check_design.dart

# Flutter tests can resolve dart:ui even if the standalone storage probe
# cannot. Compile its real entry point without running the large import.
dart compile kernel --no-link-platform --no-embed-sources \
  --output=.dart_tool/library_scale.dill apps/guidecast/test/library_scale_benchmark.dart

# Run every workspace suite, including all consumers of shared components.
while IFS= read -r package; do
  [[ -d "$package/test" ]] || continue
  if grep -q 'sdk: flutter' "$package/pubspec.yaml"; then
    (cd "$package" && flutter test --no-pub --reporter expanded)
  else
    (cd "$package" && dart test --reporter expanded)
  fi
done < <(dart pub workspace list | awk 'NR > 1 {print $2}')

# Compile without credentials. The simulator runs the same standalone command
# as the trusted Cloud job, in a child with a synthetic environment only.
dart build cli --target=apps/guidecast/integration_test/xtream_provider.dart \
  --output=build/provider --verbosity=error
(cd apps/guidecast && dart test integration_test/xtream_provider_test.dart --reporter expanded)

dart build cli --target=apps/guidecast/integration_test/xtream_playback.dart \
  --output=build/playback --verbosity=error
(cd apps/guidecast && dart test integration_test/xtream_playback_test.dart --reporter expanded)
dart build cli --target=apps/guidecast/integration_test/provider_guide.dart \
  --output=build/guide --verbosity=error
(cd apps/guidecast && dart test integration_test/provider_guide_test.dart --reporter expanded)
dart build cli --target=apps/guidecast/integration_test/private_playback_fixture.dart \
  --output=build/private-fixture --verbosity=error
(cd apps/guidecast && dart test integration_test/private_playback_test.dart --reporter expanded)
