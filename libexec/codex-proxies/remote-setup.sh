#!/bin/sh

set -eu
umask 077

REMOTE_PROXY_PORT="${1:-17890}"
SHELL_MODE="${2:-auto}"

case "$REMOTE_PROXY_PORT" in
    ''|*[!0-9]*)
        echo "remote-setup: port must be an integer" >&2
        exit 2
        ;;
esac

if [ "$REMOTE_PROXY_PORT" -lt 1 ] || [ "$REMOTE_PROXY_PORT" -gt 65535 ]; then
    echo "remote-setup: port must be between 1 and 65535" >&2
    exit 2
fi

case "$SHELL_MODE" in
    auto)
        case "${SHELL##*/}" in
            zsh) SHELL_FILE="$HOME/.zshenv" ;;
            *) SHELL_FILE="$HOME/.bashrc" ;;
        esac
        ;;
    bash) SHELL_FILE="$HOME/.bashrc" ;;
    zsh) SHELL_FILE="$HOME/.zshenv" ;;
    *)
        echo "remote-setup: shell must be auto, bash, or zsh" >&2
        exit 2
        ;;
esac

CODEX_DIR="$HOME/.codex"
ENV_FILE="$CODEX_DIR/.env"
CA_FILE="$CODEX_DIR/mac-ca.pem"
BEGIN_MARKER="# >>> CODEX_SSH_PROXY >>>"
END_MARKER="# <<< CODEX_SSH_PROXY <<<"

mkdir -p "$CODEX_DIR"
chmod 700 "$CODEX_DIR"

backup_once() {
    file="$1"
    if [ -s "$file" ] && [ ! -e "$file.codex-proxy.bak" ]; then
        cp "$file" "$file.codex-proxy.bak"
        chmod 600 "$file.codex-proxy.bak"
    fi
}

strip_managed_block() {
    file="$1"
    awk -v begin="$BEGIN_MARKER" -v end="$END_MARKER" '
        $0 == begin {
            if (inside) exit 3
            inside = 1
            next
        }
        $0 == end {
            if (!inside) exit 3
            inside = 0
            next
        }
        !inside { print }
        END { if (inside) exit 3 }
    ' "$file"
}

write_shell_proxy_vars() {
    printf '%s\n' 'unset ALL_PROXY all_proxy'
    printf '%s\n' "export HTTP_PROXY=http://127.0.0.1:$REMOTE_PROXY_PORT"
    printf '%s\n' "export HTTPS_PROXY=http://127.0.0.1:$REMOTE_PROXY_PORT"
    printf '%s\n' "export http_proxy=http://127.0.0.1:$REMOTE_PROXY_PORT"
    printf '%s\n' "export https_proxy=http://127.0.0.1:$REMOTE_PROXY_PORT"
    printf '%s\n' 'export NODE_USE_ENV_PROXY=1'
    printf '%s\n' 'export NO_PROXY=127.0.0.1,localhost,::1'
    printf '%s\n' 'export no_proxy=127.0.0.1,localhost,::1'
}

write_env_proxy_vars() {
    printf '%s\n' "HTTP_PROXY=http://127.0.0.1:$REMOTE_PROXY_PORT"
    printf '%s\n' "HTTPS_PROXY=http://127.0.0.1:$REMOTE_PROXY_PORT"
    printf '%s\n' "http_proxy=http://127.0.0.1:$REMOTE_PROXY_PORT"
    printf '%s\n' "https_proxy=http://127.0.0.1:$REMOTE_PROXY_PORT"
    printf '%s\n' 'NODE_USE_ENV_PROXY=1'
    printf '%s\n' 'NO_PROXY=127.0.0.1,localhost,::1'
    printf '%s\n' 'no_proxy=127.0.0.1,localhost,::1'
}

write_shell_file() {
    file="$1"
    [ -e "$file" ] || : > "$file"
    backup_once "$file"
    temp_file=$(mktemp "${TMPDIR:-/tmp}/codex-proxy-shell.XXXXXX")

    if ! {
        printf '%s\n' "$BEGIN_MARKER"
        write_shell_proxy_vars
        printf '%s\n' 'if [ -r "$HOME/.codex/mac-ca.pem" ]; then'
        printf '%s\n' '    export NODE_EXTRA_CA_CERTS="$HOME/.codex/mac-ca.pem"'
        printf '%s\n' '    export CODEX_CA_CERTIFICATE="$HOME/.codex/mac-ca.pem"'
        printf '%s\n' '    export SSL_CERT_FILE="$HOME/.codex/mac-ca.pem"'
        printf '%s\n' 'fi'
        printf '%s\n' "$END_MARKER"
        strip_managed_block "$file"
    } > "$temp_file"; then
        rm -f "$temp_file"
        echo "remote-setup: malformed managed block in $file" >&2
        exit 1
    fi

    chmod 600 "$temp_file"
    mv "$temp_file" "$file"
}

write_env_file() {
    file="$1"
    [ -e "$file" ] || : > "$file"
    backup_once "$file"
    temp_file=$(mktemp "${TMPDIR:-/tmp}/codex-proxy-env.XXXXXX")

    if ! {
        printf '%s\n' "$BEGIN_MARKER"
        write_env_proxy_vars
        if [ -r "$CA_FILE" ]; then
            printf '%s\n' "SSL_CERT_FILE=$CA_FILE"
            printf '%s\n' "CODEX_CA_CERTIFICATE=$CA_FILE"
        fi
        printf '%s\n' "$END_MARKER"
        strip_managed_block "$file"
    } > "$temp_file"; then
        rm -f "$temp_file"
        echo "remote-setup: malformed managed block in $file" >&2
        exit 1
    fi

    chmod 600 "$temp_file"
    mv "$temp_file" "$file"
}

write_shell_file "$SHELL_FILE"
write_env_file "$ENV_FILE"

echo "remote environment configured"
echo "shell file: $SHELL_FILE"
echo "Codex env: $ENV_FILE"
if [ -r "$CA_FILE" ]; then
    echo "custom CA: $CA_FILE"
else
    echo "custom CA: not configured (optional)"
fi
