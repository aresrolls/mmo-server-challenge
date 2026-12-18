#!/usr/bin/env bash
set -euo pipefail

raise() {
  local key="$1" wanted="$2" current
  current="$(sysctl -n "$key" 2>/dev/null || echo 0)"
  if [ "$current" -lt "$wanted" ]; then
    sysctl -q -w "$key=$wanted"
  fi
}

raise net.core.rmem_max 33554432
raise net.core.wmem_max 33554432
raise net.core.netdev_max_backlog 250000
