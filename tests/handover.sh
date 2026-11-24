# Sourced inside an isolated subshell by test.sh after installation.
export CODEX_PROXIES_STATE_DIR="$TEST_ROOT/preflight-state"
export CODEX_PROXIES_SETTINGS_FILE="$TEST_ROOT/preflight-settings.conf"
export FAKE_LAUNCHCTL_LOG="$TEST_ROOT/preflight-launch.log"
export FAKE_SSH_LOG="$TEST_ROOT/preflight-ssh.log"
export FAKE_CURL_LOG="$TEST_ROOT/preflight-curl.log"
export FAKE_SS_PORT=17903
export NO_PROXY='*' no_proxy='*'
mkdir -p "$TEST_ROOT/preflight-bin"
/usr/bin/install -m 0755 "$REPO_DIR/tests/fixtures/fake-ss" "$TEST_ROOT/preflight-bin/ss"
export PATH="$TEST_ROOT/preflight-bin:$PATH"
printf 'PROXY_MODE=http-forward\nREMOTE_PROXY_PORT=%s\n' "$FAKE_SS_PORT" > "$CODEX_PROXIES_SETTINGS_FILE"
cp "$CODEX_PROXIES_CONFIG_DIR/servers.conf" "$TEST_ROOT/preflight-servers.before"

out="$TEST_ROOT/preflight.out"
codex-proxies preflight dev-new > "$out"
assert_contains "$out" "remote TCP port $FAKE_SS_PORT is free"
assert_contains "$FAKE_SSH_LOG" "StrictHostKeyChecking=yes"
assert_contains "$FAKE_SSH_LOG" "ControlPath=none"
assert_contains "$FAKE_SSH_LOG" "ClearAllForwardings=yes"
assert_contains "$FAKE_CURL_LOG" "-q -s --noproxy  --proxy http://[::1]:7890"

expect_failure() {
    expected=$1
    shift
    if "$@" > "$out" 2>&1; then fail "unexpected success: $*"; fi
    assert_contains "$out" "$expected"
}
expect_failure "occupied" env FAKE_SS_STATE=busy codex-proxies preflight dev-new
expect_failure "cannot verify" env FAKE_SS_STATE=error codex-proxies preflight dev-new
expect_failure "cannot verify" env FAKE_SSH_SILENT=1 codex-proxies preflight dev-new
expect_failure "fresh SSH connection failed" env FAKE_SSH_TEST_FAIL_ALIAS=dev-new codex-proxies preflight dev-new
expect_failure "already contains forwarding" env FAKE_SSH_FORWARD_ALIAS=dev-new codex-proxies preflight dev-new
expect_failure "invalid SSH alias" codex-proxies preflight '-bad'
expect_failure "HTTP=403" env FAKE_CURL_RESULT='HTTP=403 CONNECT=200 TLS=0' codex-proxies preflight dev-new

cmp "$CODEX_PROXIES_CONFIG_DIR/servers.conf" "$TEST_ROOT/preflight-servers.before" || fail "changed server list"
[ ! -e "$CODEX_PROXIES_STATE_DIR" ] || fail "preflight wrote to manager state"
[ ! -e "$FAKE_LAUNCHCTL_LOG" ] || fail "preflight called launchctl"
assert_not_contains "$FAKE_SSH_LOG" "-R "
assert_not_contains "$FAKE_SSH_LOG" "-O exit"

probe="$HOME/.local/libexec/codex-proxies/probe-https.sh"
proxy_url="http://127.0.0.1:$FAKE_SS_PORT"
expect_failure "CONNECT=000" env FAKE_CURL_RESULT='HTTP=401 CONNECT=000 TLS=0' sh "$probe" remote "$proxy_url"
expect_failure "TLS=20" env FAKE_CURL_RESULT='HTTP=401 CONNECT=200 TLS=20' sh "$probe" remote "$proxy_url"
expect_failure "proxy authentication required" env FAKE_CURL_RESULT='HTTP=000 CONNECT=407 TLS=0' FAKE_CURL_EXIT=56 sh "$probe" remote "$proxy_url"
expect_failure "check TLS trust" env FAKE_CURL_EXIT=60 sh "$probe" remote "$proxy_url"
expect_failure "curl=28" env FAKE_CURL_EXIT=28 sh "$probe" remote "$proxy_url"
mkdir -p "$HOME/.codex"
touch "$HOME/.codex/mac-ca.pem"
sh "$probe" remote "$proxy_url" > "$out"
assert_contains "$out" 'CODEX_PROXY_HTTP=401'
assert_contains "$FAKE_CURL_LOG" "--cacert $HOME/.codex/mac-ca.pem"

# An accidental key / extra PEM block must never leave this machine.
pem="$TEST_ROOT/ca-upload.pem"
printf '%s\n' '-----BEGIN CERTIFICATE-----' 'QQ==' '-----END CERTIFICATE-----' > "$pem"
# This synthetic envelope is for the stub transport only, not a real CA.
codex-proxy-configure-remote dev-new --ca "$pem" > "$out"
cp "$FAKE_SSH_LOG" "$TEST_ROOT/before-invalid-ca.log"
printf '%s\n' '-----BEGIN PRIVATE KEY-----' '-----END PRIVATE KEY-----' >> "$pem"
expect_failure "certificate-only PEM" codex-proxy-configure-remote dev-new --ca "$pem"
cmp "$FAKE_SSH_LOG" "$TEST_ROOT/before-invalid-ca.log" || fail "invalid CA reached SSH setup"
