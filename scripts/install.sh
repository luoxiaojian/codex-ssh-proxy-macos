#!/bin/sh

set -eu
umask 077

PROGRAM="${0##*/}"
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(dirname -- "$SCRIPT_DIR")

PREFIX="${CODEX_PROXIES_PREFIX:-$HOME/.local}"
CONFIG_DIR="${CODEX_PROXIES_CONFIG_DIR:-$HOME/.config/codex-proxies}"
BIN_DIR="$PREFIX/bin"
LIBEXEC_DIR="$PREFIX/libexec/codex-proxies"
PLIST_PATH="$HOME/Library/LaunchAgents/io.github.codex-ssh-proxy.plist"
LOG_DIR="$HOME/Library/Logs"
LAUNCHCTL_BIN="${CODEX_PROXIES_LAUNCHCTL_BIN:-/bin/launchctl}"
INSTALL_AGENT=1

usage() {
    cat <<'EOF'
Usage: ./scripts/install.sh [--no-launch-agent]

Environment overrides:
  CODEX_PROXIES_PREFIX       default: ~/.local
  CODEX_PROXIES_CONFIG_DIR   default: ~/.config/codex-proxies
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --no-launch-agent) INSTALL_AGENT=0 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "$PROGRAM: unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

if [ "$(uname -s)" != "Darwin" ]; then
    echo "$PROGRAM: this installer supports macOS only" >&2
    exit 1
fi

case "$PREFIX$CONFIG_DIR" in
    *'<'*|*'>'*|*'&'*)
        echo "$PROGRAM: install paths may not contain XML control characters" >&2
        exit 1
        ;;
esac

mkdir -p "$BIN_DIR" "$LIBEXEC_DIR" "$CONFIG_DIR" "$HOME/Library/LaunchAgents" "$LOG_DIR"
chmod 700 "$CONFIG_DIR"

/usr/bin/install -m 0755 "$REPO_DIR/scripts/codex-proxies" "$BIN_DIR/codex-proxies"
/usr/bin/install -m 0755 "$REPO_DIR/scripts/configure-remote.sh" "$BIN_DIR/codex-proxy-configure-remote"
/usr/bin/install -m 0755 "$REPO_DIR/scripts/uninstall.sh" "$BIN_DIR/codex-proxy-uninstall"
/usr/bin/install -m 0755 "$REPO_DIR/libexec/codex-proxies/remote-setup.sh" "$LIBEXEC_DIR/remote-setup.sh"
/usr/bin/install -m 0755 "$REPO_DIR/libexec/codex-proxies/remote-cleanup.sh" "$LIBEXEC_DIR/remote-cleanup.sh"

if [ ! -e "$CONFIG_DIR/settings.conf" ]; then
    /usr/bin/install -m 0600 "$REPO_DIR/config/settings.example.conf" "$CONFIG_DIR/settings.conf"
fi

if [ ! -e "$CONFIG_DIR/servers.conf" ]; then
    /usr/bin/install -m 0600 "$REPO_DIR/config/servers.example.conf" "$CONFIG_DIR/servers.conf"
fi

if [ "$INSTALL_AGENT" -eq 1 ]; then
    cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>io.github.codex-ssh-proxy</string>
    <key>ProgramArguments</key>
    <array>
        <string>$BIN_DIR/codex-proxies</string>
        <string>ensure</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>CODEX_PROXIES_CONFIG_DIR</key>
        <string>$CONFIG_DIR</string>
    </dict>
    <key>RunAtLoad</key>
    <true/>
    <key>StartInterval</key>
    <integer>60</integer>
    <key>ProcessType</key>
    <string>Background</string>
    <key>StandardOutPath</key>
    <string>$LOG_DIR/codex-proxies.log</string>
    <key>StandardErrorPath</key>
    <string>$LOG_DIR/codex-proxies.error.log</string>
</dict>
</plist>
EOF
    chmod 600 "$PLIST_PATH"
    plutil -lint "$PLIST_PATH"

    if "$LAUNCHCTL_BIN" print "gui/$(id -u)/io.github.codex-ssh-proxy" >/dev/null 2>&1; then
        "$LAUNCHCTL_BIN" bootout "gui/$(id -u)" "$PLIST_PATH"
    fi
    "$LAUNCHCTL_BIN" bootstrap "gui/$(id -u)" "$PLIST_PATH"
fi

cat <<EOF
Installed:
  $BIN_DIR/codex-proxies
  $BIN_DIR/codex-proxy-configure-remote

Configuration:
  $CONFIG_DIR/settings.conf
  $CONFIG_DIR/servers.conf

Next steps:
  1. Ensure $BIN_DIR is in PATH.
  2. Start Clash.
  3. Run: codex-proxies add YOUR_SSH_ALIAS
  4. Run: codex-proxy-configure-remote YOUR_SSH_ALIAS
EOF
