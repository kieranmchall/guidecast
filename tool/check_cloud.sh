#!/usr/bin/env bash
# Private Guidecast validation only. Never run on an unreviewed checkout.
set -euo pipefail
if [[ $# != 0 || -v CI || -v GITHUB_ACTIONS ]]; then
  echo 'Provider not run (refused)'
  exit 64
fi
cd "$(dirname "$0")/.."
(
  unset XTREAM_BASE_URL XTREAM_USERNAME XTREAM_PASSWORD
  ./tool/check.sh
)
exec build/provider/bundle/bin/xtream_provider
