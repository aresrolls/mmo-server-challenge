#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$HERE"
export PORT="${PORT:-7000}"
export HOTSPOT_SEED="${HOTSPOT_SEED:-42}"
exec ./src/subota
