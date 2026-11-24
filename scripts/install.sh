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
LOCAL_PROXY_PLIST_PATH="$HOME/Library/LaunchAgents/io.github.codex-direct-http-proxy.plist"
LOG_DIR="$HOME/Library/Logs"
LAUNCHCTL_BIN="${CODEX_PROXIES_LAUNCHCTL_BIN:-/bin/launchctl}"
PYTHON_BIN="${CODEX_PROXIES_PYTHON_BIN:-/usr/bin/python3}"
INSTALL_AGENT=1

agent_loaded() {
    agent_label="$1"
    "$LAUNCHCTL_BIN" print \
        "gui/$(id -u)/$agent_label" >/dev/null 2>&1
}

bootout_agent() {
    agent_label="$1"
    agent_plist="$2"

    if ! agent_loaded "$agent_label"; then
        return 0
    fi

    if [ -e "$agent_plist" ]; then
        "$LAUNCHCTL_BIN" bootout "gui/$(id -u)" "$agent_plist"
    else
        "$LAUNCHCTL_BIN" bootout "gui/$(id -u)/$agent_label"
    fi
}

usage() {
    cat <<'EOF'
Usage: ./scripts/install.sh [--no-launch-agent]

Environment overrides:
  CODEX_PROXIES_PREFIX       default: ~/.local
  CODEX_PROXIES_CONFIG_DIR   default: ~/.config/codex-proxies
  CODEX_PROXIES_PYTHON_BIN   default: /usr/bin/python3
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

case "$HOME$PREFIX$CONFIG_DIR$PYTHON_BIN" in
    *'<'*|*'>'*|*'&'*)
        echo "$PROGRAM: install paths may not contain XML control characters" >&2
        exit 1
        ;;
esac

mkdir -p "$BIN_DIR" "$LIBEXEC_DIR" "$CONFIG_DIR" "$HOME/Library/LaunchAgents" "$LOG_DIR"
chmod 700 "$CONFIG_DIR"

/usr/bin/install -m 0755 "$REPO_DIR/scripts/codex-proxies" "$BIN_DIR/codex-proxies"
/usr/bin/install -m 0755 "$REPO_DIR/scripts/configure-remote.sh" "$BIN_DIR/codex-proxy-configure-remote"
/usr/bin/install -m 0755 "$REPO_DIR/scripts/ssh-key-setup.sh" "$BIN_DIR/ssh-key-setup"
/usr/bin/install -m 0755 "$REPO_DIR/scripts/uninstall.sh" "$BIN_DIR/codex-proxy-uninstall"
/usr/bin/install -m 0755 "$REPO_DIR/libexec/codex-proxies/remote-setup.sh" "$LIBEXEC_DIR/remote-setup.sh"
/usr/bin/install -m 0755 "$REPO_DIR/libexec/codex-proxies/remote-cleanup.sh" "$LIBEXEC_DIR/remote-cleanup.sh"
/usr/bin/install -m 0644 "$REPO_DIR/libexec/codex-proxies/probe-https.sh" "$LIBEXEC_DIR/probe-https.sh"
/usr/bin/install -m 0755 "$REPO_DIR/libexec/codex-proxies/direct-http-proxy.py" "$LIBEXEC_DIR/direct-http-proxy.py"

# Remove the short-lived, proxy-coupled onboarding command from earlier builds.
rm -f "$BIN_DIR/codex-proxy-onboard"

if [ ! -e "$CONFIG_DIR/settings.conf" ]; then
    /usr/bin/install -m 0600 "$REPO_DIR/config/settings.example.conf" "$CONFIG_DIR/settings.conf"
fi

if [ ! -e "$CONFIG_DIR/servers.conf" ]; then
    /usr/bin/install -m 0600 "$REPO_DIR/config/servers.example.conf" "$CONFIG_DIR/servers.conf"
fi

installed_mode=$(awk -F= '
    $1 == "PROXY_MODE" {
        gsub(/^[ \t]+|[ \t]+$/, "", $2)
        print $2
    }
' "$CONFIG_DIR/settings.conf" | tail -n 1)
if [ -z "$installed_mode" ]; then
    installed_mode="http-forward"
fi

case "$installed_mode" in
    direct-http|http-forward) ;;
    *)
        echo "$PROGRAM: PROXY_MODE must be direct-http or http-forward" >&2
        exit 1
        ;;
esac

if [ "$installed_mode" = "direct-http" ]; then
    if [ ! -x "$PYTHON_BIN" ]; then
        echo "$PROGRAM: Python 3 is required for PROXY_MODE=direct-http: $PYTHON_BIN" >&2
        exit 1
    fi
    "$PYTHON_BIN" "$LIBEXEC_DIR/direct-http-proxy.py" --self-test
    "$PYTHON_BIN" "$LIBEXEC_DIR/direct-http-proxy.py" \
        --settings "$CONFIG_DIR/settings.conf" --check
fi

if [ "$INSTALL_AGENT" -eq 1 ]; then
    cat > "$LOCAL_PROXY_PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>io.github.codex-direct-http-proxy</string>
    <key>ProgramArguments</key>
    <array>
        <string>$PYTHON_BIN</string>
        <string>$LIBEXEC_DIR/direct-http-proxy.py</string>
        <string>--settings</string>
        <string>$CONFIG_DIR/settings.conf</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>5</integer>
    <key>ProcessType</key>
    <string>Background</string>
    <key>StandardOutPath</key>
    <string>$LOG_DIR/codex-direct-http-proxy.log</string>
    <key>StandardErrorPath</key>
    <string>$LOG_DIR/codex-direct-http-proxy.error.log</string>
</dict>
</plist>
EOF
    chmod 600 "$LOCAL_PROXY_PLIST_PATH"
    plutil -lint "$LOCAL_PROXY_PLIST_PATH"

    bootout_agent io.github.codex-direct-http-proxy "$LOCAL_PROXY_PLIST_PATH"
    if [ "$installed_mode" = "direct-http" ]; then
        "$LAUNCHCTL_BIN" bootstrap "gui/$(id -u)" "$LOCAL_PROXY_PLIST_PATH"
        "$LAUNCHCTL_BIN" kickstart -k \
            "gui/$(id -u)/io.github.codex-direct-http-proxy"
    fi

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
        <string>supervise</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>CODEX_PROXIES_CONFIG_DIR</key>
        <string>$CONFIG_DIR</string>
    </dict>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>5</integer>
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

    bootout_agent io.github.codex-ssh-proxy "$PLIST_PATH"
    "$LAUNCHCTL_BIN" bootstrap "gui/$(id -u)" "$PLIST_PATH"
    "$LAUNCHCTL_BIN" kickstart -k "gui/$(id -u)/io.github.codex-ssh-proxy"
else
    bootout_agent io.github.codex-ssh-proxy "$PLIST_PATH"
    bootout_agent io.github.codex-direct-http-proxy "$LOCAL_PROXY_PLIST_PATH"
    rm -f "$PLIST_PATH" "$LOCAL_PROXY_PLIST_PATH"
fi

cat <<EOF
Installed:
  $BIN_DIR/codex-proxies
  $BIN_DIR/codex-proxy-configure-remote
  $BIN_DIR/ssh-key-setup
  $LIBEXEC_DIR/direct-http-proxy.py

Configuration:
  $CONFIG_DIR/settings.conf
  $CONFIG_DIR/servers.conf
EOF

if [ "$installed_mode" = "direct-http" ] && [ "$INSTALL_AGENT" -eq 1 ]; then
    cat <<EOF
Next steps:
  1. Ensure $BIN_DIR is in PATH.
  2. If needed, prepare SSH key login: ssh-key-setup HOSTNAME IP USER
  3. Add the SSH alias: codex-proxies add YOUR_SSH_ALIAS
  4. Configure the remote environment: codex-proxy-configure-remote YOUR_SSH_ALIAS
  5. Verify the proxy: codex-proxies doctor YOUR_SSH_ALIAS
EOF
elif [ "$installed_mode" = "direct-http" ]; then
    cat <<EOF
Next steps:
  1. Start the local proxy manually when needed:
     $PYTHON_BIN $LIBEXEC_DIR/direct-http-proxy.py --settings $CONFIG_DIR/settings.conf
  2. In another terminal, run: $BIN_DIR/codex-proxies add YOUR_SSH_ALIAS
  3. Run: $BIN_DIR/codex-proxy-configure-remote YOUR_SSH_ALIAS
  4. Run: $BIN_DIR/codex-proxies doctor YOUR_SSH_ALIAS

The --no-launch-agent option disables both automatic proxy startup and tunnel recovery.
EOF
else
    cat <<EOF
Next steps:
  1. Ensure $BIN_DIR is in PATH.
  2. Start the local HTTP proxy configured in settings.conf.
  3. Run: codex-proxies add YOUR_SSH_ALIAS
  4. Run: codex-proxy-configure-remote YOUR_SSH_ALIAS

This existing settings.conf has no PROXY_MODE or selects http-forward.
Add PROXY_MODE=direct-http and rerun this installer to use the managed proxy.
EOF
fi
