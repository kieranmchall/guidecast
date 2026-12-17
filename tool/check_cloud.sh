#!/usr/bin/env bash
# Private Guidecast validation only. Never run on an unreviewed checkout.
set -euo pipefail
if [[ $# != 0 || -n ${CI+x} || -n ${GITHUB_ACTIONS+x} ]]; then
  echo 'Provider not run (refused)'
  exit 64
fi
cd "${0%/*}/.."
(
  unset XTREAM_BASE_URL XTREAM_USERNAME XTREAM_PASSWORD
  ./tool/check.sh
)
exec build/provider/bundle/bin/xtream_provider
