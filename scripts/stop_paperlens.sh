#!/bin/zsh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h}"
PID_FILE="${REPO_ROOT}/.omx/paperlens-app.pid"
SESSION_FILE="${REPO_ROOT}/.omx/paperlens-app.session"
TMUX_BIN="${TMUX_BIN:-$(command -v tmux || true)}"

if [[ -f "$PID_FILE" ]]; then
  PID="$(<"$PID_FILE")"
  if kill -0 "$PID" 2>/dev/null; then
    kill "$PID" 2>/dev/null || true
  fi
fi

if [[ -n "$TMUX_BIN" && -f "$SESSION_FILE" ]]; then
  SESSION_NAME="$(<"$SESSION_FILE")"
  "$TMUX_BIN" kill-session -t "$SESSION_NAME" 2>/dev/null || true
fi

EXISTING_PIDS="$(lsof -tiTCP:3210 -sTCP:LISTEN 2>/dev/null || true)"
for pid in ${(f)EXISTING_PIDS}; do
  if kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
  fi
done

rm -f "$PID_FILE"
rm -f "$SESSION_FILE"
