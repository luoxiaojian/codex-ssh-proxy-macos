#!/bin/sh
# Shared by the Mac diagnostic and the two SSH callers (streamed to sh -s).
set -eu

scope=$1
proxy=$2
set --
case "$scope" in
    local) ;;
    remote)
        if [ -e "$HOME/.codex/mac-ca.pem" ]; then
            set -- --cacert "$HOME/.codex/mac-ca.pem"
        fi
        ;;
    *) exit 2 ;;
esac

# No curlrc, NO_PROXY bypass, credentials or response body. A CONNECT 407 can
# arrive with HTTP=000 and a nonzero curl exit, so keep both status codes.
rc=0
result=$("${CODEX_PROXIES_CURL_BIN:-curl}" -q -s --noproxy '' --proxy "$proxy" \
    --connect-timeout 6 --max-time 15 -o /dev/null \
    -w 'HTTP=%{http_code} CONNECT=%{http_connect} TLS=%{ssl_verify_result}' \
    "$@" https://api.openai.com/v1/models) || rc=$?

case "$rc:$result" in
    '0:HTTP=401 CONNECT='2[0-9][0-9]' TLS=0')
        echo 'CODEX_PROXY_HTTP=401'
        exit 0 ;;
    *'CONNECT=407 '*|*':HTTP=407 '*) reason='proxy authentication required' ;;
    60:*|77:*|35:*) reason='check TLS trust, CA file and certificate chain' ;;
    7:*|28:*) reason='check proxy listener, tunnel and network route' ;;
    127:*) reason='curl is not installed' ;;
    *) reason='expected HTTPS CONNECT and unauthenticated API HTTP 401' ;;
esac
printf '%s probe: %s (curl=%s; %s)\n' "$scope" "$reason" "$rc" "$result" >&2
exit 1
