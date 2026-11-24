#!/bin/sh

set -u

PREFIX="${CODEX_PROXIES_PREFIX:-$HOME/.local}"
CONFIG_DIR="${CODEX_PROXIES_CONFIG_DIR:-$HOME/.config/codex-proxies}"
BIN_DIR="$PREFIX/bin"
LIBEXEC_DIR="$PREFIX/libexec/codex-proxies"
PLIST_PATH="$HOME/Library/LaunchAgents/io.github.codex-ssh-proxy.plist"
LOCAL_PROXY_PLIST_PATH="$HOME/Library/LaunchAgents/io.github.codex-direct-http-proxy.plist"
LOG_DIR="$HOME/Library/Logs"
STATE_DIR="${CODEX_PROXIES_STATE_DIR:-/tmp/codex-proxies-$(id -u)}"
LAUNCHCTL_BIN="${CODEX_PROXIES_LAUNCHCTL_BIN:-/bin/launchctl}"
PURGE=0

usage() {
    cat <<'EOF'
Usage: codex-proxy-uninstall [--purge]

Default: remove installed commands and LaunchAgents, but preserve configuration.
--purge: also remove settings, server list, and logs.
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --purge) PURGE=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "uninstall: unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

if [ -e "$PLIST_PATH" ]; then
    "$LAUNCHCTL_BIN" bootout "gui/$(id -u)" "$PLIST_PATH" >/dev/null 2>&1 || true
fi

if [ -e "$LOCAL_PROXY_PLIST_PATH" ]; then
    "$LAUNCHCTL_BIN" bootout \
        "gui/$(id -u)" "$LOCAL_PROXY_PLIST_PATH" >/dev/null 2>&1 || true
fi

if [ -x "$BIN_DIR/codex-proxies" ]; then
    if ! CODEX_PROXIES_CONFIG_DIR="$CONFIG_DIR" \
        "$BIN_DIR/codex-proxies" stop >/dev/null 2>&1; then
        echo "uninstall: could not stop every managed tunnel; no files were removed" >&2
        exit 1
    fi
fi

rm -f \
    "$BIN_DIR/codex-proxies" \
    "$BIN_DIR/codex-proxy-configure-remote" \
    "$BIN_DIR/ssh-key-setup" \
    "$BIN_DIR/codex-proxy-onboard" \
    "$BIN_DIR/codex-proxy-uninstall" \
    "$LIBEXEC_DIR/remote-setup.sh" \
    "$LIBEXEC_DIR/remote-cleanup.sh" \
    "$LIBEXEC_DIR/probe-https.sh" \
    "$LIBEXEC_DIR/direct-http-proxy.py" \
    "$PLIST_PATH" \
    "$LOCAL_PROXY_PLIST_PATH"

rmdir "$LIBEXEC_DIR" >/dev/null 2>&1 || true

if [ -d "$STATE_DIR" ]; then
    rm -f "$STATE_DIR"/*.sock "$STATE_DIR"/*.out
    rm -f "$STATE_DIR/operation.lock/pid"
    rmdir "$STATE_DIR/operation.lock" >/dev/null 2>&1 || true
    rmdir "$STATE_DIR" >/dev/null 2>&1 || true
fi

if [ "$PURGE" -eq 1 ]; then
    rm -f "$CONFIG_DIR/settings.conf" "$CONFIG_DIR/servers.conf"
    rmdir "$CONFIG_DIR" >/dev/null 2>&1 || true
    rm -f \
        "$LOG_DIR/codex-proxies.log" \
        "$LOG_DIR/codex-proxies.error.log" \
        "$LOG_DIR/codex-direct-http-proxy.log" \
        "$LOG_DIR/codex-direct-http-proxy.error.log"
    echo "Removed commands, LaunchAgents, configuration, and logs."
else
    echo "Removed commands and LaunchAgents. Configuration was preserved at:"
    echo "  $CONFIG_DIR"
fi
