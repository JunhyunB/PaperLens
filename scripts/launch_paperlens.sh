#!/bin/zsh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h}"
export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"
HOST="${PAPERLENS_HOST:-127.0.0.1}"
PORT="${PAPERLENS_PORT:-3210}"
URL="http://${HOST}:${PORT}"
PID_FILE="${REPO_ROOT}/.omx/paperlens-app.pid"
SESSION_FILE="${REPO_ROOT}/.omx/paperlens-app.session"
LOG_DIR="${REPO_ROOT}/.omx/logs"
LOG_FILE="${LOG_DIR}/paperlens-server.log"
NPM_BIN="${NPM_BIN:-$(command -v npm || true)}"
TMUX_BIN="${TMUX_BIN:-$(command -v tmux || true)}"
SESSION_NAME="${PAPERLENS_TMUX_SESSION:-paperlens-app}"

mkdir -p "$LOG_DIR"

is_live() {
  curl -fsS "$URL" >/dev/null 2>&1
}

stop_port_owner() {
  local pids
  pids="$(lsof -tiTCP:$PORT -sTCP:LISTEN 2>/dev/null || true)"
  if [[ -z "$pids" ]]; then
    return
  fi

  for pid in ${(f)pids}; do
    if kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null || true
    fi
  done

  sleep 1

  pids="$(lsof -tiTCP:$PORT -sTCP:LISTEN 2>/dev/null || true)"
  if [[ -n "$pids" ]]; then
    for pid in ${(f)pids}; do
      if kill -0 "$pid" 2>/dev/null; then
        kill -9 "$pid" 2>/dev/null || true
      fi
    done
  fi
}

record_pid_if_live() {
  local pids
  pids="$(lsof -tiTCP:$PORT -sTCP:LISTEN 2>/dev/null || true)"
  if [[ -n "$pids" ]]; then
    print -r -- "${${(f)pids}[1]}" > "$PID_FILE"
    return 0
  fi
  return 1
}

session_is_live() {
  if [[ -z "$TMUX_BIN" ]]; then
    return 1
  fi
  "$TMUX_BIN" has-session -t "$SESSION_NAME" 2>/dev/null
}

if [[ -f "$PID_FILE" ]]; then
  EXISTING_PID="$(<"$PID_FILE")"
  if kill -0 "$EXISTING_PID" 2>/dev/null && is_live; then
    print -r -- "$URL"
    exit 0
  fi
  rm -f "$PID_FILE"
fi

if [[ -f "$SESSION_FILE" ]]; then
  if session_is_live && is_live; then
    print -r -- "$URL"
    exit 0
  fi
  rm -f "$SESSION_FILE"
fi

if is_live; then
  record_pid_if_live || true
  print -r -- "$URL"
  exit 0
fi

cd "$REPO_ROOT"

if [[ -z "$NPM_BIN" ]]; then
  print -r -- "npm was not found. Current PATH: $PATH" >&2
  exit 1
fi

if [[ ! -d node_modules ]]; then
  print -r -- "node_modules is missing. Run npm install in $REPO_ROOT first." >&2
  exit 1
fi

stop_port_owner
rm -f "$PID_FILE"
rm -f "$SESSION_FILE"

if [[ -n "$TMUX_BIN" ]]; then
  "$TMUX_BIN" kill-session -t "$SESSION_NAME" 2>/dev/null || true
  "$TMUX_BIN" new-session -d -s "$SESSION_NAME" "cd '$REPO_ROOT' && '$NPM_BIN' run dev -- --hostname '$HOST' --port '$PORT' >>'$LOG_FILE' 2>&1"
  print -r -- "$SESSION_NAME" > "$SESSION_FILE"
else
  nohup "$NPM_BIN" run dev -- --hostname "$HOST" --port "$PORT" >>"$LOG_FILE" 2>&1 &
  LAUNCH_PID=$!
fi

for _ in {1..60}; do
  if is_live; then
    record_pid_if_live || true
    print -r -- "$URL"
    exit 0
  fi

  if [[ -z "$TMUX_BIN" ]] && ! kill -0 "$LAUNCH_PID" 2>/dev/null; then
    break
  fi
  sleep 1
done

print -r -- "PaperLens did not start successfully. Check $LOG_FILE" >&2
exit 1
