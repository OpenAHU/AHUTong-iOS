#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: upload-sentry-symbols.sh <dSYM directory or .xcarchive>" >&2
  exit 2
fi

if [[ -n "${SENTRY_CONFIG_FILE:-}" ]]; then
  if [[ ! -f "${SENTRY_CONFIG_FILE}" ]]; then
    echo "SENTRY_CONFIG_FILE is missing." >&2
    exit 2
  fi
  while IFS=$'\t' read -r key value; do
    case "$key" in
      SENTRY_AUTH_TOKEN) [[ -z "${SENTRY_AUTH_TOKEN:-}" ]] && export SENTRY_AUTH_TOKEN="$value" ;;
      SENTRY_ORG) [[ -z "${SENTRY_ORG:-}" ]] && export SENTRY_ORG="$value" ;;
      SENTRY_PROJECT) [[ -z "${SENTRY_PROJECT:-}" ]] && export SENTRY_PROJECT="$value" ;;
      SENTRY_URL|SENTRY_BASE_URL) [[ -z "${SENTRY_URL:-}" ]] && export SENTRY_URL="$value" ;;
    esac
  done < <(python3 - "${SENTRY_CONFIG_FILE}" <<'PY'
import json, sys
data = json.loads(open(sys.argv[1], encoding="utf-8").read())
for key in ("SENTRY_AUTH_TOKEN", "SENTRY_ORG", "SENTRY_PROJECT", "SENTRY_URL", "SENTRY_BASE_URL"):
    value = data.get(key)
    if isinstance(value, str) and value:
        print(f"{key}\t{value}")
PY
)
fi

if [[ -z "${SENTRY_AUTH_TOKEN:-}" ]]; then
  echo "::warning::SENTRY_AUTH_TOKEN is not configured; debug symbols remain in the build artifact."
  exit 0
fi

symbol_dir="$1"
if [[ -d "$symbol_dir/dSYMs" ]]; then
  symbol_dir="$symbol_dir/dSYMs"
fi

if [[ ! -d "$symbol_dir" ]]; then
  echo "Debug symbol directory is missing." >&2
  exit 2
fi

if ! command -v sentry-cli >/dev/null 2>&1; then
  echo "sentry-cli must be installed before uploading debug symbols." >&2
  exit 2
fi

shopt -s nullglob
symbols=("$symbol_dir"/*.dSYM)
if [[ ${#symbols[@]} -eq 0 ]]; then
  echo "No dSYM bundles were produced for this build." >&2
  exit 2
fi

# The credential is read from the environment, never a command-line argument.
# Upload symbol files only; do not bundle source files with --include-sources.
sentry-cli debug-files upload \
  --org "${SENTRY_ORG:-ratatoskr}" \
  --project "${SENTRY_PROJECT:-ahutong-ios}" \
  --wait "${symbols[@]}"
