#!/bin/bash
# Makes `paperlens` available in every terminal and teaches Claude Code and Codex when to use it.
# Only makes links, so a rebuilt app or an edited skill is used at once.
#   ~/.local/bin/paperlens      -> <app>/Contents/Helpers/paperlens
#   ~/.claude/skills/paperlens  -> agent/paperlens      (when ~/.claude exists)
#   ~/.codex/skills/paperlens   -> agent/paperlens      (when ~/.codex exists)
# Usage: scripts/install_command.sh [path to PaperLens.app]   (default: build/PaperLens.app)
set -euo pipefail
cd "$(dirname "$0")/.."
APP="$(cd "${1:-build/PaperLens.app}" && pwd)"
COMMAND="$APP/Contents/Helpers/paperlens"
[[ -x "$COMMAND" ]] || { echo "This app has no command in it: $APP" >&2; exit 1; }

link() { # link <target> <place>: replaces our own link, never a real file or folder
    if [[ -e "$2" && ! -L "$2" ]]; then echo "Skipped, something else is there: $2" >&2; return; fi
    mkdir -p "$(dirname "$2")"
    ln -sfn "$1" "$2"
    echo "$2 -> $1"
}

link "$COMMAND" "$HOME/.local/bin/paperlens"
[[ -d "$HOME/.claude" ]] && link "$PWD/agent/paperlens" "$HOME/.claude/skills/paperlens"
[[ -d "$HOME/.codex" ]] && link "$PWD/agent/paperlens" "$HOME/.codex/skills/paperlens"
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo "Note: ~/.local/bin is not in the PATH of this terminal." ;; esac
