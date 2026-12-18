#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$HERE"

CC_BASE="${SUBOTA_CC:-cc}"
CC_FLAGS="${SUBOTA_CFLAGS:--O3 -march=native}"

mkdir -p .build
printf '#!/bin/sh\nexec %s "$@" %s\n' "$CC_BASE" "$CC_FLAGS" > .build/subota-cc
chmod 755 .build/subota-cc

rm -f src/subota
goose build -O2 --cc "$HERE/.build/subota-cc" src/subota.goose
test -x src/subota
