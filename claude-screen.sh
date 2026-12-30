#!/usr/bin/env bash
# Start `claude --remote-control` in a detached screen session, unless it is already running.
# Usage: claude-screen.sh [name] [dir]
# To keep it running, from `crontab -e`:  */5 * * * * ~/scripts/claude-screen.sh >/dev/null
set -euo pipefail

name="${1:-claude}"
dir="${2:-$HOME/git}"

# cron's PATH does not include ~/.local/bin
PATH="$HOME/.local/bin:$PATH"

# screen -dmS exits 0 even when the command cannot be run
command -v claude >/dev/null || { echo "claude not found in PATH: $PATH" >&2; exit 1; }

# One run at a time, so that overlapping cron runs cannot start duplicates. Locks this file itself.
exec 9<"$0"
flock 9

# screen -ls can exit non-zero in normal use, so capture it instead of piping.
# "tached)" matches attached and detached sessions, but not dead sockets.
sessions=$(screen -ls || true)
if [[ $sessions =~ $'\t'[0-9]+\."$name"$'\t'[^$'\n']*"tached)" ]]; then
    echo "screen session '$name' already exists: screen -r $name"
    exit 0
fi

getent hosts api.anthropic.com >/dev/null || { echo "network not up: cannot resolve api.anthropic.com" >&2; exit 1; }

cd "$dir"

# --continue exits 1 when there is no conversation to resume: start a new one then.
# Any other exit ends the session.
# shellcheck disable=SC2016  # $1 is for the inner sh
run='claude --continue --remote-control "$1"; rc=$?
[ "$rc" -eq 1 ] || exit "$rc"
exec claude --remote-control "$1"'

# -U: cron has no locale, and the UI is UTF-8
# 9<&-: the session must not inherit the lock
screen -U -dmS "$name" sh -c "$run" sh "$name" 9<&-
# screen returns before the session is listed, so hold the lock a little longer
sleep 1
echo "started, reattach with: screen -r $name"
