#!/bin/bash

if [[ -z "${CRYPT_PASSPHRASE}" ]]; then
  echo 'Missing CRYPT_PASSPHRASE environment variable.' >&2
  exit 1;
fi

# Encrypt a file specified by the first argument.
encrypt() {
    /usr/bin/nice /usr/bin/gpg -z 0 --batch --yes --output "$1.enc" --passphrase "$CRYPT_PASSPHRASE" --symmetric "$1"
}

# Encrypt the data read from stdin.
encryptin() {
    /usr/bin/nice /usr/bin/gpg -z 0 --batch --yes --passphrase "$CRYPT_PASSPHRASE" --symmetric
}

# Decrypt a file specified by the first argument, whose name must end in .enc.
# The output is written beside it, without the .enc. An existing file is never overwritten.
decrypt() {
    local out=${1%.enc}
    if [[ "$1" != *[!/].enc ]]; then
        echo "Not an .enc file: $1" >&2
        return 1
    fi
    if [[ -e "$out" || -L "$out" ]]; then
        echo "Output file already exists: $out" >&2
        return 1
    fi

    # The subshell keeps the option and traps away from the caller.
    (
        set -o noclobber # fail if the file was created since the check
        : > "$out" || return 1
        trap 'rm -f -- "$out"' EXIT
        trap 'exit 1' HUP TERM # not INT, so that Ctrl-C also stops the calling script
        # --output, because gpg does not notice when the end of its stdout could not be written
        /usr/bin/gpg --batch --yes --output "$out" --passphrase "$CRYPT_PASSPHRASE" --decrypt -- "$1" || return
        trap - EXIT
    )
}
