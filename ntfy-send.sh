#!/usr/bin/env bash
# Publish a message to an ntfy server, skipping messages already sent in the last 24 hours.
# Run with --help for usage.
set -euo pipefail
set +x # tracing would print the bearer token

resend_after=86400 # seconds before the same message is sent again

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

usage() {
    cat <<EOL
Usage: NTFY_HOST=ntfy.sh NTFY_BEARER_TOKEN=foo ./${0##*/} --topic=... [options] [--] MESSAGE

MESSAGE is the final argument, or - to read it from stdin.
A message already sent in the last 24 hours is skipped.

Options:
  --help               Show this help.
  --topic=TOPIC        Topic to publish to (required): 1-64 letters, digits, - or _.
  --host=HOST          Server, default \$NTFY_HOST. https:// is assumed if no scheme is given.
  --hash=DIR           Directory recording sent messages (default
                       \${XDG_STATE_HOME:-\$HOME/.local/state}/ntfy).
  --title=TITLE        Notification title.
  --priority=PRIORITY  min, low, default, high or max.
  --tags=TAGS          Comma-separated tags.
  --markdown           Treat the message as Markdown.
  --click=URL          URL opened when the notification is clicked.
  --icon=URL           Notification icon URL.

Presets (default title, priority and tags; explicit options win):
  --trace, --debug, --notice, --info, --information, --warn, --warning,
  --err, --error, --crit, --critical

NTFY_BEARER_TOKEN is optional.

EOL
}

# The C locale keeps the ranges to ASCII.
valid_topic() {
    local LC_ALL=C
    [[ $1 =~ ^[-_A-Za-z0-9]{1,64}$ ]]
}

# One header per line. A line break inside a value would start another header.
header() {
    local value=${2//$'\r'/ }
    printf '%s: %s\n' "$1" "${value//$'\n'/ }"
}

declare -A opt=() preset=()
while (($#)); do
    case $1 in
        --) shift; break ;;
        --help | --markdown) opt[${1#--}]=1 ;;
        --trace | --debug | --notice | --info | --information | --warn | --warning | \
            --err | --error | --crit | --critical) preset[${1#--}]=1 ;;
        --hash=* | --host=* | --topic=* | --title=* | --priority=* | --tags=* | --click=* | --icon=*)
            name=${1%%=*}
            [[ -n ${1#*=} ]] || fail "Missing value for $name."
            opt[${name#--}]=${1#*=} ;;
        --hash | --host | --topic | --title | --priority | --tags | --click | --icon)
            (($# > 1)) || fail "Missing value for $1."
            opt[${1#--}]=$2
            shift ;;
        -?*) fail "Unknown option: ${1%%=*}" ;;
        *) break ;;
    esac
    shift
done

if [[ -n ${opt[help]-} ]]; then
    usage
    exit 0
fi

host=${opt[host]-${NTFY_HOST-}}
scheme=https
if [[ $host =~ ^([Hh][Tt][Tt][Pp][Ss]?):// ]]; then
    scheme=${BASH_REMATCH[1],,}
    host=${host#*://}
fi
while [[ $host == */ ]]; do host=${host%/}; done
topic=${opt[topic]-}

[[ -n $host ]] || fail 'Please specify host.'
[[ -n $topic ]] || fail 'Please specify a topic.'
valid_topic "$topic" || fail 'Invalid topic: use 1-64 letters, digits, - or _.'
(($# == 1)) || fail 'Please specify exactly one message (or - for stdin) after the options.'

# Hash and send from a file, so that stdin is kept byte for byte.
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
trap 'exit 129' HUP # without this, a hangup can skip the EXIT trap
body=$tmp/body
(umask 077 && touch "$body" "$tmp/response" "$tmp/error") # all 0600
if [[ $1 == - ]]; then
    cat >"$body"
else
    printf '%s' "$1" >"$body"
fi
[[ -s $body ]] || fail 'The message is empty.'

sum=$(sha256sum <"$body")
sum=${sum%% *}
state_dir=${XDG_STATE_HOME:-${HOME:+$HOME/.local/state}}
hash_dir=${opt[hash]-${state_dir:+$state_dir/ntfy}}
[[ -n $hash_dir ]] || fail 'Neither XDG_STATE_HOME nor HOME is set. Please specify --hash.'
# -d is checked again in case another process created the directory first.
[[ -d $hash_dir ]] || (umask 077 && mkdir -p -- "$hash_dir") 2>/dev/null || [[ -d $hash_dir ]] ||
    fail 'Could not create hash directory.'
[[ -v opt[hash] || -O $hash_dir ]] || fail "Hash directory is not owned by the current user: $hash_dir"
marker=$hash_dir/${sum^^}
if [[ -e $marker ]]; then
    age=$(($(date +%s) - $(stat -L -c %Y -- "$marker")))
    # A marker dated in the future does not count: it could suppress messages indefinitely.
    ((age < 0 || age >= resend_after)) || exit 0
fi

title=Notice priority=default tags=memo
for name in trace debug notice info information warn warning err error crit critical; do
    [[ -n ${preset[$name]-} ]] || continue
    case $name in
        trace) title=Trace priority=min tags=pencil2 ;;
        debug) title=Debug priority=low tags=bug ;;
        warn | warning) title=Warning priority=high tags=warning ;;
        err | error) title=Error priority=high tags=rotating_light ;;
        crit | critical) title=Critical priority=max tags=skull ;;
    esac
    break
done

# Keep the token out of child environments and, below, out of every argv and file.
token=${NTFY_BEARER_TOKEN-}
export -n token
unset NTFY_BEARER_TOKEN

markdown=false
[[ -z ${opt[markdown]-} ]] || markdown=true

headers() {
    header X-Title "${opt[title]-$title}"
    header X-Priority "${opt[priority]-$priority}"
    header X-Tags "${opt[tags]-$tags}"
    header X-Markdown "$markdown"
    [[ -z $token ]] || header Authorization "Bearer $token"
    [[ ! -v opt[click] ]] || header X-Click "${opt[click]}"
    [[ ! -v opt[icon] ]] || header X-Icon "${opt[icon]}"
}

url=$scheme://$host/$topic
# Errors name only the host: the topic can act as a secret.
server=${host%%/*}
server=${server##*@}
if [[ $server == \[* ]]; then
    server=${server%%]*}] # IPv6
else
    server=${server%%:*}
fi

# -q (which must come first) ignores ~/.curlrc. Redirects are not followed.
rc=0
code=$(curl -q --silent --show-error --globoff --connect-timeout 10 --max-time 30 \
    --header @<(headers) --data-binary @"$body" \
    --output "$tmp/response" --write-out '%{http_code}' "$url" 2>"$tmp/error") || rc=$?
if ((rc != 0)); then
    error=$(<"$tmp/error")
    error=${error//"$url"/[redacted]}
    fail "Could not send to $server: ${error//"/$topic"/[redacted]}"
fi
[[ $code == 200 ]] || fail "Received code $code from $server"

# Record before printing, so that a closed stdout cannot cause a second send.
# This also refreshes the time of an old marker.
recorded=1
{ : >"$marker"; } 2>/dev/null || recorded=0
cat -- "$tmp/response"
((recorded)) || fail 'The message was sent but could not be recorded.'
