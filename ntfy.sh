#!/bin/bash

if [[ -z "${NTFY_HOST}" ]]; then
  echo 'Missing NTFY_HOST environment variable.' >&2
  exit 1;
fi

if [[ -z "${NTFY_BEARER_TOKEN}" ]]; then
  echo 'Missing NTFY_BEARER_TOKEN environment variable.' >&2
  exit 1;
fi

# Send a message: topic, message, then extra curl arguments. Fails on transport and HTTP errors.
# The token is passed through a file descriptor to keep it out of curl's argv.
_ntfy_send() {
    local url=$NTFY_HOST topic=$1 message=$2 response code
    shift 2
    [[ $url == http://* || $url == https://* ]] || url="https://$url"

    # The status code is appended to the response body, on a line of its own.
    response=$(curl --silent --show-error --write-out '\n%{http_code}' --connect-timeout 10 --max-time 30 \
        "${url%/}/$topic" \
        --header @<(builtin printf 'Authorization: Bearer %s\n' "$NTFY_BEARER_TOKEN") \
        "$@" \
        --data-raw "$message") || return
    code=${response##*$'\n'}
    printf '%s' "${response%$'\n'*}"

    # Redirects are not followed, so they are failures too.
    if [[ $code != 2* ]]; then
        echo "ntfy: received HTTP code $code" >&2
        return 1
    fi
}

ntfy_trace() {
    _ntfy_send "$1" "$2" \
        -H "Priority: min" \
        -H "Title: Notice"
}

ntfy_debug() {
    _ntfy_send "$1" "$2" \
        -H "Priority: low" \
        -H "Title: Notice"
}

ntfy_notice() {
    _ntfy_send "$1" "$2" \
        -H "Priority: default" \
        -H "Title: Notice"
}

ntfy_info() {
    ntfy_notice "$@"
}

ntfy_warning() {
    _ntfy_send "$1" "$2" \
        -H "Priority: high" \
        -H "Title: Warning" \
        -H "Tags: warning"
}

ntfy_warn() {          
    ntfy_warning "$@"
}


ntfy_critical() {
    _ntfy_send "$1" "$2" \
        -H "Priority: max" \
        -H "Title: Critical" \
        -H "Tags: rotating_light"
}

ntfy_crit() {          
    ntfy_critical "$@"
}

