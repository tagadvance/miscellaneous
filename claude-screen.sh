#!/usr/bin/env bash
# Start `claude --remote-control` inside a running Docker container, in a detached screen session
# on the host, unless it is already running.
# Usage: claude-screen.sh [name] [dir]    (dir is a path inside the container)
# To keep it running, from `crontab -e`:  */5 * * * * ~/scripts/claude-screen.sh >/dev/null
set -euo pipefail

# Set these to your container and the user inside it.
container="sandbox"
user="user"

name="${1:-claude}"
dir="${2:-/home/$user/git}"

# screen -ls can exit non-zero in normal use, so capture it instead of piping.
# "tached)" matches attached and detached sessions, but not dead sockets.
sessions=$(screen -ls || true)
if [[ $sessions =~ $'\t'[0-9]+\."$name"$'\t'[^$'\n']*"tached)" ]]; then
    echo "screen session '$name' already exists: screen -r $name"
    exit 0
fi

# --continue exits 1 when there is no conversation to resume: start a new one then.
# shellcheck disable=SC2016  # expanded by the sh in the container
run='PATH="$HOME/.local/bin:$PATH"
claude --continue --remote-control "$1"; rc=$?
[ "$rc" -eq 1 ] || exit "$rc"
exec claude --remote-control "$1"'

# -U: cron has no locale, and the UI is UTF-8
screen -U -dmS "$name" docker exec -it -u "$user" -w "$dir" "$container" sh -c "$run" sh "$name"

# screen returns even when the command fails, so check that the session is still there
sleep 1
sessions=$(screen -ls || true)
if [[ ! $sessions =~ $'\t'[0-9]+\."$name"$'\t'[^$'\n']*"tached)" ]]; then
    echo "session '$name' ended at once: check the container, user and dir" >&2
    exit 1
fi
echo "started, reattach with: screen -r $name"
