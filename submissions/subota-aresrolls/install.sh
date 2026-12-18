#!/usr/bin/env bash
set -euo pipefail

GOOSE_REPO="https://github.com/aardappel/goose"
GOOSE_COMMIT="be0d98b28070d8b6538fd9ea295ee9ea14f0747d"
PREFIX="${GOOSE_PREFIX:-/usr/local}"
JOBS="${GOOSE_BUILD_JOBS:-$(nproc)}"
STAMP="$PREFIX/share/goose/COMMIT"

if [ -x "$PREFIX/bin/goose" ] && [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$GOOSE_COMMIT" ]; then
  "$PREFIX/bin/goose" --version
  exit 0
fi

if [ "${GOOSE_SKIP_APT:-0}" != "1" ]; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends ca-certificates git build-essential cmake
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

git init -q "$WORK/goose"
git -C "$WORK/goose" fetch -q --depth 1 "$GOOSE_REPO" "$GOOSE_COMMIT"
git -C "$WORK/goose" -c advice.detachedHead=false checkout -q FETCH_HEAD
GOT="$(git -C "$WORK/goose" rev-parse HEAD)"
if [ "$GOT" != "$GOOSE_COMMIT" ]; then
  echo "install.sh: fetched $GOT, expected $GOOSE_COMMIT" >&2
  exit 1
fi

cmake -S "$WORK/goose" -B "$WORK/build" -DCMAKE_BUILD_TYPE=Release
cmake --build "$WORK/build" --target goose -j "$JOBS"
cmake --install "$WORK/build" --prefix "$PREFIX"
printf '%s\n' "$GOOSE_COMMIT" > "$STAMP"
chmod -R a+rX "$PREFIX/bin/goose" "$PREFIX/lib/goose" "$PREFIX/share/goose"

"$PREFIX/bin/goose" --version
"$PREFIX/bin/goose" toolchain
