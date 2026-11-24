#!/bin/sh

set -eu

REPO_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TEST_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/codex-proxy-tests.XXXXXX")

cleanup() {
    if [ -n "${SUPERVISOR_PID:-}" ]; then
        kill -TERM "$SUPERVISOR_PID" 2>/dev/null || true
        wait "$SUPERVISOR_PID" 2>/dev/null || true
    fi
    rm -rf "$TEST_ROOT"
}
trap cleanup EXIT HUP INT TERM

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

assert_file() {
    [ -f "$1" ] || fail "expected file: $1"
}

assert_executable() {
    [ -x "$1" ] || fail "expected executable: $1"
}

assert_contains() {
    grep -F -- "$2" "$1" >/dev/null || fail "$1 does not contain: $2"
}

assert_not_contains() {
    if grep -F -- "$2" "$1" >/dev/null; then
        fail "$1 unexpectedly contains: $2"
    fi
}

echo "1. Shell syntax"
for script in \
    "$REPO_DIR/scripts/codex-proxies" \
    "$REPO_DIR/scripts/install.sh" \
    "$REPO_DIR/scripts/configure-remote.sh" \
    "$REPO_DIR/scripts/ssh-key-setup.sh" \
    "$REPO_DIR/scripts/uninstall.sh" \
    "$REPO_DIR/libexec/codex-proxies/probe-https.sh" \
    "$REPO_DIR/tests/handover.sh" \
    "$REPO_DIR/tests/fixtures/fake-ss" \
    "$REPO_DIR/libexec/codex-proxies/remote-setup.sh" \
    "$REPO_DIR/libexec/codex-proxies/remote-cleanup.sh" \
    "$REPO_DIR/tests/fixtures/fake-ssh" \
    "$REPO_DIR/tests/fixtures/fake-curl" \
    "$REPO_DIR/tests/fixtures/fake-scp" \
    "$REPO_DIR/tests/fixtures/fake-ssh-copy-id" \
    "$REPO_DIR/tests/fixtures/fake-launchctl"
do
    sh -n "$script"
    zsh -n "$script"
done

HOME="$TEST_ROOT/unconfigured-home" \
    "$REPO_DIR/scripts/codex-proxies" --help >/dev/null
HOME="$TEST_ROOT/unconfigured-home" \
    "$REPO_DIR/scripts/configure-remote.sh" --help >/dev/null
HOME="$TEST_ROOT/unconfigured-home" \
    "$REPO_DIR/scripts/ssh-key-setup.sh" --help >/dev/null

PYTHONPYCACHEPREFIX="$TEST_ROOT/pycache" \
    /usr/bin/python3 -m py_compile \
    "$REPO_DIR/libexec/codex-proxies/direct-http-proxy.py"
/usr/bin/python3 "$REPO_DIR/libexec/codex-proxies/direct-http-proxy.py" --self-test

rendered_http=$(ssh -G \
    -F "$REPO_DIR/templates/ssh-config.example" \
    -R '127.0.0.1:17890:[::1]:7890' \
    dev-a 2>/dev/null)
printf '%s\n' "$rendered_http" | \
    grep '^remoteforward ' >/dev/null || fail "OpenSSH did not parse HTTP reverse forwarding"

echo "2. Installer without LaunchAgents"
NO_AGENT_HOME="$TEST_ROOT/no-agent-home"
NO_AGENT_CONFIG="$NO_AGENT_HOME/.config/codex-proxies"
NO_AGENT_LAUNCH_STATE="$TEST_ROOT/no-agent-launchctl"
mkdir -p "$NO_AGENT_HOME"
HOME="$NO_AGENT_HOME" \
CODEX_PROXIES_PREFIX="$NO_AGENT_HOME/.local" \
CODEX_PROXIES_CONFIG_DIR="$NO_AGENT_CONFIG" \
CODEX_PROXIES_LAUNCHCTL_BIN="$REPO_DIR/tests/fixtures/fake-launchctl" \
FAKE_LAUNCHCTL_STATE="$NO_AGENT_LAUNCH_STATE" \
    "$REPO_DIR/scripts/install.sh" >/dev/null
assert_file "$NO_AGENT_HOME/Library/LaunchAgents/io.github.codex-ssh-proxy.plist"
assert_file "$NO_AGENT_HOME/Library/LaunchAgents/io.github.codex-direct-http-proxy.plist"
assert_file "$NO_AGENT_LAUNCH_STATE/io.github.codex-ssh-proxy"
assert_file "$NO_AGENT_LAUNCH_STATE/io.github.codex-direct-http-proxy"

HOME="$NO_AGENT_HOME" \
CODEX_PROXIES_PREFIX="$NO_AGENT_HOME/.local" \
CODEX_PROXIES_CONFIG_DIR="$NO_AGENT_CONFIG" \
CODEX_PROXIES_LAUNCHCTL_BIN="$REPO_DIR/tests/fixtures/fake-launchctl" \
FAKE_LAUNCHCTL_STATE="$NO_AGENT_LAUNCH_STATE" \
    "$REPO_DIR/scripts/install.sh" --no-launch-agent >/dev/null
[ ! -e "$NO_AGENT_HOME/Library/LaunchAgents/io.github.codex-ssh-proxy.plist" ] || \
    fail "--no-launch-agent installed the tunnel LaunchAgent"
[ ! -e "$NO_AGENT_HOME/Library/LaunchAgents/io.github.codex-direct-http-proxy.plist" ] || \
    fail "--no-launch-agent installed the proxy LaunchAgent"
[ ! -e "$NO_AGENT_LAUNCH_STATE/io.github.codex-ssh-proxy" ] || \
    fail "--no-launch-agent left the tunnel LaunchAgent loaded"
[ ! -e "$NO_AGENT_LAUNCH_STATE/io.github.codex-direct-http-proxy" ] || \
    fail "--no-launch-agent left the proxy LaunchAgent loaded"
HOME="$NO_AGENT_HOME" \
CODEX_PROXIES_CONFIG_DIR="$NO_AGENT_CONFIG" \
CODEX_PROXIES_STATE_DIR="$TEST_ROOT/no-agent-state" \
CODEX_PROXIES_SSH_BIN="$REPO_DIR/tests/fixtures/fake-ssh" \
CODEX_PROXIES_CURL_BIN="$REPO_DIR/tests/fixtures/fake-curl" \
FAKE_SSH_STATE_DIR="$TEST_ROOT/no-agent-fake-ssh" \
FAKE_SSH_LOG="$TEST_ROOT/no-agent-fake-ssh.log" \
    "$NO_AGENT_HOME/.local/bin/codex-proxies" add dev-manual >/dev/null 2>&1

echo "3. Isolated installer"
export HOME="$TEST_ROOT/home"
export CODEX_PROXIES_PREFIX="$HOME/.local"
export CODEX_PROXIES_CONFIG_DIR="$HOME/.config/codex-proxies"
export CODEX_PROXIES_STATE_DIR="$TEST_ROOT/state"
export CODEX_PROXIES_SSH_BIN="$REPO_DIR/tests/fixtures/fake-ssh"
export CODEX_PROXIES_CURL_BIN="$REPO_DIR/tests/fixtures/fake-curl"
export CODEX_PROXIES_SCP_BIN="$REPO_DIR/tests/fixtures/fake-scp"
export CODEX_PROXIES_LAUNCHCTL_BIN="$REPO_DIR/tests/fixtures/fake-launchctl"
export FAKE_SSH_STATE_DIR="$TEST_ROOT/fake-ssh"
export FAKE_SSH_LOG="$TEST_ROOT/fake-ssh.log"
export FAKE_CURL_LOG="$TEST_ROOT/fake-curl.log"
export FAKE_LAUNCHCTL_STATE="$TEST_ROOT/fake-launchctl"
export FAKE_LAUNCHCTL_LOG="$TEST_ROOT/fake-launchctl.log"
export PATH="$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

mkdir -p "$HOME"
mkdir -p "$HOME/.local/bin"
printf '%s\n' 'obsolete' > "$HOME/.local/bin/codex-proxy-onboard"
"$REPO_DIR/scripts/install.sh"

assert_executable "$HOME/.local/bin/codex-proxies"
assert_executable "$HOME/.local/bin/codex-proxy-configure-remote"
assert_executable "$HOME/.local/bin/ssh-key-setup"
[ ! -e "$HOME/.local/bin/codex-proxy-onboard" ] || \
    fail "installer left the obsolete codex-proxy-onboard"
assert_executable "$HOME/.local/bin/codex-proxy-uninstall"
assert_executable "$HOME/.local/libexec/codex-proxies/direct-http-proxy.py"
assert_file "$HOME/.config/codex-proxies/settings.conf"
assert_file "$HOME/.config/codex-proxies/servers.conf"
assert_contains "$HOME/.config/codex-proxies/settings.conf" "PROXY_MODE=direct-http"
assert_file "$HOME/Library/LaunchAgents/io.github.codex-ssh-proxy.plist"
assert_file "$HOME/Library/LaunchAgents/io.github.codex-direct-http-proxy.plist"
plutil -lint "$HOME/Library/LaunchAgents/io.github.codex-ssh-proxy.plist" >/dev/null
plutil -lint "$HOME/Library/LaunchAgents/io.github.codex-direct-http-proxy.plist" >/dev/null
assert_contains "$HOME/Library/LaunchAgents/io.github.codex-ssh-proxy.plist" \
    "<string>supervise</string>"
assert_contains "$HOME/Library/LaunchAgents/io.github.codex-ssh-proxy.plist" \
    "<key>KeepAlive</key>"
assert_not_contains "$HOME/Library/LaunchAgents/io.github.codex-ssh-proxy.plist" \
    "<key>StartInterval</key>"
assert_contains "$FAKE_LAUNCHCTL_LOG" \
    "kickstart -k gui/$(id -u)/io.github.codex-direct-http-proxy"
assert_contains "$FAKE_LAUNCHCTL_LOG" \
    "kickstart -k gui/$(id -u)/io.github.codex-ssh-proxy"

INVALID_DIRECT_CONFIG="$TEST_ROOT/invalid-direct-config"
mkdir -p "$INVALID_DIRECT_CONFIG"
printf '%s\n' \
    'PROXY_MODE=direct-http' \
    'LOCAL_PROXY_HOST=0.0.0.0' \
    'LOCAL_PROXY_PORT=7890' > "$INVALID_DIRECT_CONFIG/settings.conf"
printf '%s\n' '# empty' > "$INVALID_DIRECT_CONFIG/servers.conf"
if CODEX_PROXIES_CONFIG_DIR="$INVALID_DIRECT_CONFIG" \
    CODEX_PROXIES_STATE_DIR="$TEST_ROOT/invalid-direct-state" \
    codex-proxies status > "$TEST_ROOT/invalid-direct.out" 2>&1; then
    fail "direct-http should reject a non-loopback listener"
fi
assert_contains "$TEST_ROOT/invalid-direct.out" \
    "direct-http requires LOCAL_PROXY_HOST=127.0.0.1 or ::1"

echo "4. Independent SSH key setup"
mkdir -p "$HOME/.ssh"
printf '%s\n' \
    'Host preserved' \
    '    HostName preserved.invalid' > "$HOME/.ssh/config"
chmod 600 "$HOME/.ssh/config"
printf '%s\n' 'fake-private-key' > "$TEST_ROOT/id_setup"
printf '%s\n' 'ssh-ed25519 AAAATEST setup@test' > "$TEST_ROOT/id_setup.pub"
chmod 600 "$TEST_ROOT/id_setup" "$TEST_ROOT/id_setup.pub"
export SSH_KEY_SETUP_SSH_BIN="$REPO_DIR/tests/fixtures/fake-ssh"
export SSH_KEY_SETUP_CONFIG_TEST_BIN=/usr/bin/ssh
export SSH_KEY_SETUP_COPY_ID_BIN="$REPO_DIR/tests/fixtures/fake-ssh-copy-id"
export SSH_KEY_SETUP_CONFIG_FILE="$HOME/.ssh/config"
export FAKE_SSH_COPY_ID_LOG="$TEST_ROOT/fake-ssh-copy-id.log"

ssh-key-setup dev-setup host-setup.invalid developer \
    --identity "$TEST_ROOT/id_setup"
assert_contains "$HOME/.ssh/config" "Host preserved"
assert_contains "$HOME/.ssh/config" "# >>> ssh-key-setup:dev-setup >>>"
assert_contains "$HOME/.ssh/config" "Host dev-setup"
assert_contains "$HOME/.ssh/config" "HostName host-setup.invalid"
assert_contains "$HOME/.ssh/config" "User developer"
assert_contains "$HOME/.ssh/config" "IdentityFile \"$TEST_ROOT/id_setup\""
assert_contains "$FAKE_SSH_COPY_ID_LOG" "-i $TEST_ROOT/id_setup.pub"
assert_contains "$FAKE_SSH_COPY_ID_LOG" "developer@host-setup.invalid"
assert_not_contains "$HOME/.config/codex-proxies/servers.conf" "dev-setup"

rendered_setup=$(/usr/bin/ssh -F "$HOME/.ssh/config" -G dev-setup 2>/dev/null)
printf '%s\n' "$rendered_setup" | \
    grep '^hostname host-setup.invalid$' >/dev/null || fail "setup HostName was not rendered"
printf '%s\n' "$rendered_setup" | \
    grep "^identityfile $TEST_ROOT/id_setup$" >/dev/null || fail "setup IdentityFile was not rendered"

ssh-key-setup dev-setup host-setup.invalid developer \
    --port 2222 --identity "$TEST_ROOT/id_setup" >/dev/null
assert_contains "$HOME/.ssh/config" "Port 2222"
assert_file "$HOME/.ssh/config.ssh-key-setup.bak"
marker_count=$(grep -c '^# >>> ssh-key-setup:dev-setup >>>$' "$HOME/.ssh/config")
[ "$marker_count" -eq 1 ] || fail "SSH key setup block is not idempotent"

if ssh-key-setup preserved replacement.invalid developer \
    --identity "$TEST_ROOT/id_setup" \
    > "$TEST_ROOT/ssh-key-setup-collision.out" 2>&1; then
    fail "SSH key setup should reject an existing unmanaged alias"
fi
assert_contains "$TEST_ROOT/ssh-key-setup-collision.out" "SSH Host already exists"

echo "Read-only handover and HTTPS probe"
( . "$REPO_DIR/tests/handover.sh" )

echo "5. Server lifecycle"
codex-proxies add dev-a
assert_contains "$HOME/.config/codex-proxies/servers.conf" "dev-a"
assert_contains "$FAKE_SSH_LOG" "-R 127.0.0.1:17890:[::1]:7890 dev-a"
codex-proxies status dev-a
codex-proxies test dev-a
if FAKE_CURL_RESULT='HTTP=403 CONNECT=200 TLS=0' codex-proxies test dev-a >/dev/null 2>&1; then
    fail "remote test accepted a denied API response"
fi
codex-proxies doctor dev-a
if codex-proxies preflight dev-a > "$TEST_ROOT/active-preflight.out" 2>&1; then
    fail "preflight reported an already managed alias ready to take over"
fi
assert_contains "$TEST_ROOT/active-preflight.out" "already managed by this Mac"
assert_contains "$FAKE_CURL_LOG" "--proxy http://[::1]:7890"

codex-proxies pause
if codex-proxies status dev-a >/dev/null 2>&1; then
    fail "pause should stop dev-a"
fi

codex-proxies resume
codex-proxies status dev-a
codex-proxies restart dev-a
codex-proxies test dev-a

SUPERVISOR_SETTINGS="$TEST_ROOT/supervisor-settings.conf"
cp "$HOME/.config/codex-proxies/settings.conf" "$SUPERVISOR_SETTINGS"
printf '%s\n' 'RECOVERY_INTERVAL=1' >> "$SUPERVISOR_SETTINGS"
: > "$FAKE_SSH_LOG"
CODEX_PROXIES_SETTINGS_FILE="$SUPERVISOR_SETTINGS" \
    codex-proxies supervise > "$TEST_ROOT/supervisor.log" 2>&1 &
SUPERVISOR_PID=$!

attempts=0
while :; do
    check_count=$(awk '/-O check dev-a/ { count++ } END { print count + 0 }' \
        "$FAKE_SSH_LOG")
    [ "$check_count" -ge 2 ] && break
    attempts=$((attempts + 1))
    [ "$attempts" -lt 6 ] || fail "supervisor did not run ensure repeatedly"
    sleep 1
done

codex-proxies status dev-a >/dev/null
kill -TERM "$SUPERVISOR_PID"
wait "$SUPERVISOR_PID"
SUPERVISOR_PID=""
assert_contains "$TEST_ROOT/supervisor.log" \
    "automatic recovery: supervising every 1 seconds"

codex-proxies add dev-b
export FAKE_SSH_TEST_FAIL_ALIAS="dev-a"
if codex-proxies doctor dev-a dev-b >/dev/null 2>&1; then
    fail "a failure on the first server was masked by a later success"
fi
unset FAKE_SSH_TEST_FAIL_ALIAS
codex-proxies remove dev-b

echo "6. Forwarding guard"
export FAKE_SSH_FORWARD_ALIAS="has-forward"
if codex-proxies add has-forward >/dev/null 2>&1; then
    fail "an SSH alias with forwarding should be rejected"
fi
unset FAKE_SSH_FORWARD_ALIAS

echo "7. Legacy HTTP forwarding remains compatible"
LEGACY_CONFIG="$TEST_ROOT/legacy-config"
LEGACY_STATE="$TEST_ROOT/legacy-state"
mkdir -p "$LEGACY_CONFIG"
printf '%s\n' \
    'LOCAL_PROXY_HOST=::1' \
    'LOCAL_PROXY_PORT=7890' \
    'REMOTE_PROXY_PORT=17891' \
    'CONNECT_TIMEOUT=10' \
    'SERVER_ALIVE_INTERVAL=50' \
    'SERVER_ALIVE_COUNT_MAX=3' > "$LEGACY_CONFIG/settings.conf"
printf '%s\n' '# legacy config intentionally has no PROXY_MODE' > "$LEGACY_CONFIG/servers.conf"
CODEX_PROXIES_CONFIG_DIR="$LEGACY_CONFIG" \
CODEX_PROXIES_STATE_DIR="$LEGACY_STATE" \
    codex-proxies add dev-http
assert_contains "$FAKE_SSH_LOG" "-R 127.0.0.1:17891:[::1]:7890 dev-http"
CODEX_PROXIES_SETTINGS_FILE="$LEGACY_CONFIG/settings.conf" \
    codex-proxy-configure-remote dev-http
assert_contains "$FAKE_SSH_LOG" "sh -s -- 17891 auto"
/usr/bin/python3 "$HOME/.local/libexec/codex-proxies/direct-http-proxy.py" \
    --settings "$LEGACY_CONFIG/settings.conf"
CODEX_PROXIES_CONFIG_DIR="$LEGACY_CONFIG" \
CODEX_PROXIES_STATE_DIR="$LEGACY_STATE" \
    codex-proxies stop dev-http

INVALID_CONFIG="$TEST_ROOT/invalid-config"
mkdir -p "$INVALID_CONFIG"
printf '%s\n' 'PROXY_MODE=invalid' > "$INVALID_CONFIG/settings.conf"
printf '%s\n' '# empty' > "$INVALID_CONFIG/servers.conf"
if CODEX_PROXIES_CONFIG_DIR="$INVALID_CONFIG" \
    CODEX_PROXIES_STATE_DIR="$TEST_ROOT/invalid-state" \
    codex-proxies status > "$TEST_ROOT/invalid-mode.out" 2>&1; then
    fail "invalid proxy mode should be rejected"
fi
assert_contains "$TEST_ROOT/invalid-mode.out" "PROXY_MODE must be direct-http or http-forward"

echo "8. Remote setup is idempotent"
REMOTE_HOME="$TEST_ROOT/remote-home"
mkdir -p "$REMOTE_HOME/.codex"
printf '%s\n' 'ORIGINAL_LINE=1' > "$REMOTE_HOME/.bashrc"

HOME="$REMOTE_HOME" SHELL=/bin/bash \
    sh "$REPO_DIR/libexec/codex-proxies/remote-setup.sh" 17890 auto >/dev/null
HOME="$REMOTE_HOME" SHELL=/bin/bash \
    sh "$REPO_DIR/libexec/codex-proxies/remote-setup.sh" 17890 auto >/dev/null

assert_contains "$REMOTE_HOME/.bashrc" "ORIGINAL_LINE=1"
assert_contains "$REMOTE_HOME/.bashrc" "HTTP_PROXY=http://127.0.0.1:17890"
assert_contains "$REMOTE_HOME/.bashrc" "unset ALL_PROXY all_proxy"
assert_contains "$REMOTE_HOME/.codex/.env" "HTTPS_PROXY=http://127.0.0.1:17890"
assert_contains "$REMOTE_HOME/.codex/.env" "NODE_USE_ENV_PROXY=1"
assert_not_contains "$REMOTE_HOME/.codex/.env" "ALL_PROXY="

marker_count=$(grep -c '^# >>> CODEX_SSH_PROXY >>>$' "$REMOTE_HOME/.bashrc")
[ "$marker_count" -eq 1 ] || fail "remote shell block is not idempotent"

: > "$REMOTE_HOME/.codex/mac-ca.pem"
HOME="$REMOTE_HOME" SHELL=/bin/bash \
    sh "$REPO_DIR/libexec/codex-proxies/remote-setup.sh" 17890 auto >/dev/null
assert_contains "$REMOTE_HOME/.codex/.env" "CODEX_CA_CERTIFICATE=$REMOTE_HOME/.codex/mac-ca.pem"

HOME="$REMOTE_HOME" SHELL=/bin/bash \
    sh "$REPO_DIR/libexec/codex-proxies/remote-cleanup.sh" auto >/dev/null
if grep -F "CODEX_SSH_PROXY" "$REMOTE_HOME/.bashrc" >/dev/null; then
    fail "remote cleanup left the managed shell block"
fi
assert_contains "$REMOTE_HOME/.bashrc" "ORIGINAL_LINE=1"
assert_file "$REMOTE_HOME/.codex/mac-ca.pem"

ZSH_HOME="$TEST_ROOT/remote-zsh-home"
mkdir -p "$ZSH_HOME"
printf '%s\n' 'ORIGINAL_ZSH_LINE=1' > "$ZSH_HOME/.zshenv"
HOME="$ZSH_HOME" SHELL=/bin/zsh \
    sh "$REPO_DIR/libexec/codex-proxies/remote-setup.sh" 17890 auto >/dev/null
assert_contains "$ZSH_HOME/.zshenv" "ORIGINAL_ZSH_LINE=1"
assert_contains "$ZSH_HOME/.zshenv" "HTTP_PROXY=http://127.0.0.1:17890"
HOME="$ZSH_HOME" SHELL=/bin/zsh \
    sh "$REPO_DIR/libexec/codex-proxies/remote-cleanup.sh" auto >/dev/null

echo "9. Remote wrapper with fake transport"
codex-proxy-configure-remote dev-a
if FAKE_CURL_RESULT='HTTP=401 CONNECT=000 TLS=0' codex-proxy-configure-remote dev-a >/dev/null 2>&1; then
    fail "remote setup accepted a response that bypassed the proxy"
fi
assert_contains "$FAKE_SSH_LOG" "sh -s -- 17890 auto"
codex-proxy-configure-remote dev-a --remove

echo "10. Removal and uninstall"
codex-proxies remove dev-a
if grep -E '^[[:space:]]*dev-a([[:space:]]|$)' \
    "$HOME/.config/codex-proxies/servers.conf" >/dev/null; then
    fail "dev-a remains in servers.conf"
fi

codex-proxy-uninstall
[ ! -e "$HOME/.local/bin/codex-proxies" ] || fail "uninstall left codex-proxies"
[ ! -e "$HOME/.local/bin/ssh-key-setup" ] || fail "uninstall left ssh-key-setup"
[ ! -e "$HOME/.local/libexec/codex-proxies/direct-http-proxy.py" ] || \
    fail "uninstall left direct-http-proxy.py"
[ ! -e "$HOME/.local/libexec/codex-proxies/probe-https.sh" ] || fail "uninstall left probe"
[ ! -e "$HOME/Library/LaunchAgents/io.github.codex-direct-http-proxy.plist" ] || \
    fail "uninstall left the local proxy LaunchAgent"
assert_file "$HOME/.config/codex-proxies/settings.conf"
assert_file "$HOME/.config/codex-proxies/servers.conf"
assert_contains "$HOME/.ssh/config" "# >>> ssh-key-setup:dev-setup >>>"

"$REPO_DIR/scripts/uninstall.sh" --purge >/dev/null
[ ! -e "$HOME/.config/codex-proxies/settings.conf" ] || fail "purge left settings.conf"
[ ! -e "$HOME/.config/codex-proxies/servers.conf" ] || fail "purge left servers.conf"

echo "All tests passed."
