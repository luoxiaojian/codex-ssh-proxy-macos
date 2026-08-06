#!/bin/sh

set -eu

REPO_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TEST_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/codex-proxy-tests.XXXXXX")

cleanup() {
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

echo "1. Shell syntax"
for script in \
    "$REPO_DIR/scripts/codex-proxies" \
    "$REPO_DIR/scripts/install.sh" \
    "$REPO_DIR/scripts/configure-remote.sh" \
    "$REPO_DIR/scripts/uninstall.sh" \
    "$REPO_DIR/libexec/codex-proxies/remote-setup.sh" \
    "$REPO_DIR/libexec/codex-proxies/remote-cleanup.sh" \
    "$REPO_DIR/tests/fixtures/fake-ssh" \
    "$REPO_DIR/tests/fixtures/fake-curl" \
    "$REPO_DIR/tests/fixtures/fake-scp" \
    "$REPO_DIR/tests/fixtures/fake-launchctl"
do
    sh -n "$script"
    zsh -n "$script"
done

HOME="$TEST_ROOT/unconfigured-home" \
    "$REPO_DIR/scripts/codex-proxies" --help >/dev/null
HOME="$TEST_ROOT/unconfigured-home" \
    "$REPO_DIR/scripts/configure-remote.sh" --help >/dev/null

rendered_ssh=$(ssh -G \
    -F "$REPO_DIR/templates/ssh-config.example" \
    -R '127.0.0.1:17890:[::1]:7890' \
    dev-a 2>/dev/null)
printf '%s\n' "$rendered_ssh" | \
    grep '^remoteforward ' >/dev/null || fail "OpenSSH did not parse the reverse-forward syntax"

echo "2. Isolated installer"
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
export FAKE_LAUNCHCTL_STATE="$TEST_ROOT/fake-launchctl.state"
export PATH="$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

mkdir -p "$HOME"
"$REPO_DIR/scripts/install.sh"

assert_executable "$HOME/.local/bin/codex-proxies"
assert_executable "$HOME/.local/bin/codex-proxy-configure-remote"
assert_executable "$HOME/.local/bin/codex-proxy-uninstall"
assert_file "$HOME/.config/codex-proxies/settings.conf"
assert_file "$HOME/.config/codex-proxies/servers.conf"
assert_file "$HOME/Library/LaunchAgents/io.github.codex-ssh-proxy.plist"
plutil -lint "$HOME/Library/LaunchAgents/io.github.codex-ssh-proxy.plist" >/dev/null

echo "3. Server lifecycle"
codex-proxies add dev-a
assert_contains "$HOME/.config/codex-proxies/servers.conf" "dev-a"
assert_contains "$FAKE_SSH_LOG" "-R 127.0.0.1:17890:[::1]:7890"
codex-proxies status dev-a
codex-proxies test dev-a
codex-proxies doctor dev-a

codex-proxies pause
if codex-proxies status dev-a >/dev/null 2>&1; then
    fail "pause should stop dev-a"
fi

codex-proxies resume
codex-proxies status dev-a
codex-proxies restart dev-a
codex-proxies test dev-a

codex-proxies add dev-b
export FAKE_SSH_TEST_FAIL_ALIAS="dev-a"
if codex-proxies doctor dev-a dev-b >/dev/null 2>&1; then
    fail "a failure on the first server was masked by a later success"
fi
unset FAKE_SSH_TEST_FAIL_ALIAS
codex-proxies remove dev-b

echo "4. Forwarding guard"
export FAKE_SSH_FORWARD_ALIAS="has-forward"
if codex-proxies add has-forward >/dev/null 2>&1; then
    fail "an SSH alias with forwarding should be rejected"
fi
unset FAKE_SSH_FORWARD_ALIAS

echo "5. Remote setup is idempotent"
REMOTE_HOME="$TEST_ROOT/remote-home"
mkdir -p "$REMOTE_HOME/.codex"
printf '%s\n' 'ORIGINAL_LINE=1' > "$REMOTE_HOME/.bashrc"

HOME="$REMOTE_HOME" SHELL=/bin/bash \
    sh "$REPO_DIR/libexec/codex-proxies/remote-setup.sh" 17890 auto >/dev/null
HOME="$REMOTE_HOME" SHELL=/bin/bash \
    sh "$REPO_DIR/libexec/codex-proxies/remote-setup.sh" 17890 auto >/dev/null

assert_contains "$REMOTE_HOME/.bashrc" "ORIGINAL_LINE=1"
assert_contains "$REMOTE_HOME/.bashrc" "HTTP_PROXY=http://127.0.0.1:17890"
assert_contains "$REMOTE_HOME/.codex/.env" "HTTPS_PROXY=http://127.0.0.1:17890"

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

echo "6. Remote wrapper with fake transport"
codex-proxy-configure-remote dev-a
codex-proxy-configure-remote dev-a --remove

echo "7. Removal and uninstall"
codex-proxies remove dev-a
if grep -E '^[[:space:]]*dev-a([[:space:]]|$)' \
    "$HOME/.config/codex-proxies/servers.conf" >/dev/null; then
    fail "dev-a remains in servers.conf"
fi

codex-proxy-uninstall
[ ! -e "$HOME/.local/bin/codex-proxies" ] || fail "uninstall left codex-proxies"
assert_file "$HOME/.config/codex-proxies/settings.conf"
assert_file "$HOME/.config/codex-proxies/servers.conf"

"$REPO_DIR/scripts/uninstall.sh" --purge >/dev/null
[ ! -e "$HOME/.config/codex-proxies/settings.conf" ] || fail "purge left settings.conf"
[ ! -e "$HOME/.config/codex-proxies/servers.conf" ] || fail "purge left servers.conf"

echo "All tests passed."
