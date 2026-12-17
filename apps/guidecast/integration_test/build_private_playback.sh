#!/usr/bin/env bash
# Build without any account values. The separately authorised invocation
# must present the same externally reviewed revision to this executable.
set -euo pipefail
umask 077
if [[ $# != 0 || -n ${XTREAM_BASE_URL+x} || -n ${XTREAM_USERNAME+x} ||
      -n ${XTREAM_PASSWORD+x} ]]; then
  echo 'Private playback build refused' >&2
  exit 64
fi
cd "$(dirname "$0")/../../.."
head=$(git rev-parse --verify HEAD)
status=$(git status --porcelain)
[[ $head =~ ^[0-9a-f]{40}$ && -z $status ]]
mkdir -p build
cat >build/private_playback.dart <<DART
import '../apps/guidecast/integration_test/private_playback.dart';

Future<void> main(List<String> args) =>
    verifyPlayback(args, '$head');
DART
dart build cli --target=build/private_playback.dart --root-package=guidecast \
  --output=build/private --verbosity=error
status=$(git status --porcelain)
[[ $(git rev-parse HEAD) == "$head" && -z $status ]]
