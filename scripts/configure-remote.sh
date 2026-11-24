#!/bin/sh

set -eu

PROGRAM="${0##*/}"
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PREFIX_DIR=$(dirname -- "$SCRIPT_DIR")
REMOTE_SETUP="$PREFIX_DIR/libexec/codex-proxies/remote-setup.sh"
REMOTE_CLEANUP="$PREFIX_DIR/libexec/codex-proxies/remote-cleanup.sh"
HTTPS_PROBE="$PREFIX_DIR/libexec/codex-proxies/probe-https.sh"

CONFIG_DIR="${CODEX_PROXIES_CONFIG_DIR:-$HOME/.config/codex-proxies}"
SETTINGS_FILE="${CODEX_PROXIES_SETTINGS_FILE:-$CONFIG_DIR/settings.conf}"
SSH_BIN="${CODEX_PROXIES_SSH_BIN:-/usr/bin/ssh}"
SCP_BIN="${CODEX_PROXIES_SCP_BIN:-/usr/bin/scp}"

REMOTE_PROXY_PORT="17890"
CA_FILE=""
SHELL_MODE="auto"
REMOVE_MODE=0

usage() {
    cat <<'EOF'
Usage:
  codex-proxy-configure-remote SSH_ALIAS [--ca PEM_FILE]
      [--port REMOTE_PORT] [--shell auto|bash|zsh]
  codex-proxy-configure-remote SSH_ALIAS --remove [--shell auto|bash|zsh]

Run codex-proxies add SSH_ALIAS first so the reverse tunnel is available.
EOF
}

die() {
    echo "$PROGRAM: $*" >&2
    exit 1
}

case "${1:-}" in
    -h|--help)
        usage
        exit 0
        ;;
esac

if [ "$#" -lt 1 ]; then
    usage >&2
    exit 2
fi

SERVER="$1"
shift

case "$SERVER" in
    ''|-*|*[!A-Za-z0-9._-]*) die "invalid SSH alias: $SERVER" ;;
esac
if [ "${#SERVER}" -gt 48 ]; then
    die "SSH alias is too long (maximum 48 characters): $SERVER"
fi

if [ -f "$SETTINGS_FILE" ]; then
    configured_port=$(awk -F= '
        $1 == "REMOTE_PROXY_PORT" {
            gsub(/^[ \t]+|[ \t]+$/, "", $2)
            print $2
        }
    ' "$SETTINGS_FILE" | tail -n 1)
    if [ -n "$configured_port" ]; then
        REMOTE_PROXY_PORT="$configured_port"
    fi
fi

while [ "$#" -gt 0 ]; do
    case "$1" in
        --ca)
            [ "$#" -ge 2 ] || die "--ca requires a file"
            CA_FILE="$2"
            shift 2
            ;;
        --port)
            [ "$#" -ge 2 ] || die "--port requires a value"
            REMOTE_PROXY_PORT="$2"
            shift 2
            ;;
        --shell)
            [ "$#" -ge 2 ] || die "--shell requires auto, bash, or zsh"
            SHELL_MODE="$2"
            shift 2
            ;;
        --remove)
            REMOVE_MODE=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die "unknown option: $1"
            ;;
    esac
done

case "$REMOTE_PROXY_PORT" in
    ''|*[!0-9]*) die "remote port must be an integer" ;;
esac
if [ "$REMOTE_PROXY_PORT" -lt 1 ] || [ "$REMOTE_PROXY_PORT" -gt 65535 ]; then
    die "remote port must be between 1 and 65535"
fi

case "$SHELL_MODE" in
    auto|bash|zsh) ;;
    *) die "shell must be auto, bash, or zsh" ;;
esac

if [ -n "$CA_FILE" ]; then
    [ -f "$CA_FILE" ] && [ -r "$CA_FILE" ] || die "CA file is not a readable file"
    # Reject keys and unrelated material *before* any SSH or upload. This
    # checks the PEM envelope, not the issuer, CA role or trusted fingerprint.
    LC_ALL=C awk '
        { sub(/\r$/, "") }
        !inside && /^-----BEGIN CERTIFICATE-----$/ { inside=1; data=0; next }
        inside && data && /^-----END CERTIFICATE-----$/ { inside=0; certs++; next }
        inside && /^[A-Za-z0-9+\/=]+$/ { data=1; next }
        !inside && /^[[:space:]]*$/ { next }
        { bad=1; exit }
        END { exit (bad || inside || !certs) }
    ' "$CA_FILE" || die "--ca requires certificate-only PEM; check for private keys or other content"
fi

if [ "$REMOVE_MODE" -eq 1 ]; then
    [ -z "$CA_FILE" ] || die "--ca cannot be combined with --remove"
    [ -r "$REMOTE_CLEANUP" ] || die "remote cleanup payload not found: $REMOTE_CLEANUP"
    echo "Removing the managed proxy environment from $SERVER..."
    "$SSH_BIN" \
        -o BatchMode=yes \
        -o ClearAllForwardings=yes \
        -o ConnectTimeout=10 \
        "$SERVER" "sh -s -- $SHELL_MODE" < "$REMOTE_CLEANUP"
    exit 0
fi

[ -r "$REMOTE_SETUP" ] || die "remote setup payload not found: $REMOTE_SETUP"
[ -r "$HTTPS_PROBE" ] || die "remote HTTPS probe not found: $HTTPS_PROBE"

echo "Checking key login to $SERVER..."
"$SSH_BIN" \
    -o BatchMode=yes \
    -o ClearAllForwardings=yes \
    -o ConnectTimeout=10 \
    "$SERVER" 'umask 077; mkdir -p "$HOME/.codex"'

if [ -n "$CA_FILE" ]; then
    echo "Uploading custom CA..."
    "$SCP_BIN" \
        -o BatchMode=yes \
        -o ClearAllForwardings=yes \
        -o ConnectTimeout=10 \
        "$CA_FILE" \
        "$SERVER:.codex/mac-ca.pem"
    "$SSH_BIN" \
        -o BatchMode=yes \
        -o ClearAllForwardings=yes \
        -o ConnectTimeout=10 \
        "$SERVER" 'chmod 600 "$HOME/.codex/mac-ca.pem"'
fi

echo "Installing managed proxy environment..."
"$SSH_BIN" \
    -o BatchMode=yes \
    -o ClearAllForwardings=yes \
    -o ConnectTimeout=10 \
    "$SERVER" "sh -s -- $REMOTE_PROXY_PORT $SHELL_MODE" < "$REMOTE_SETUP"

echo "Testing the remote proxy..."
if output=$("$SSH_BIN" -T \
    -o BatchMode=yes \
    -o ClearAllForwardings=yes \
    -o ConnectTimeout=10 \
    "$SERVER" "sh -s -- remote http://127.0.0.1:$REMOTE_PROXY_PORT" < "$HTTPS_PROBE") &&
    printf '%s\n' "$output" | grep -Fxq 'CODEX_PROXY_HTTP=401'; then
    echo "$SERVER: proxy OK (HTTP 401)"
else
    die "remote proxy test failed; run codex-proxies doctor $SERVER"
fi

echo "Reconnect SSH and VS Code Remote so new processes inherit the environment."
