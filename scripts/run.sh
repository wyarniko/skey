#!/usr/bin/env bash
# Builds a debug skey.app, quits a running skey and opens the new build.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"$ROOT/scripts/build-app.sh" debug

# PIDs of running skey apps. The Hyperkey crash guardian (`skey --hyperkey-guardian <pid>`) has the same process
# name; it is left alone: it ends by itself shortly after its app, and removes the Caps Lock remap if the app
# could not.
app_pids() {
  local pid
  for pid in $(pgrep -x skey 2>/dev/null || true); do
    if ! ps -o args= -p "$pid" 2>/dev/null | grep -q -- '--hyperkey-guardian'; then
      echo "$pid"
    fi
  done
}

if [[ -n "$(app_pids)" ]]; then
  echo "==> Quitting the running skey"
  # Only ask to quit when it runs: `tell application` would otherwise launch it.
  osascript -e 'tell application id "dev.skey.app" to quit' >/dev/null 2>&1 || true
  for _ in $(seq 1 30); do
    [[ -z "$(app_pids)" ]] && break
    sleep 0.1
  done
  pids="$(app_pids)"
  if [[ -n "$pids" ]]; then
    # SIGTERM: skey quits cleanly (and removes the Caps Lock remap) even when its main thread is stuck.
    # shellcheck disable=SC2086
    kill $pids 2>/dev/null || true
    sleep 0.3
  fi
fi

echo "==> Opening $ROOT/build/skey.app"
open "$ROOT/build/skey.app"
