#!/bin/sh

set -eu
umask 077

SHELL_MODE="${1:-auto}"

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
        echo "remote-cleanup: shell must be auto, bash, or zsh" >&2
        exit 2
        ;;
esac

ENV_FILE="$HOME/.codex/.env"
BEGIN_MARKER="# >>> CODEX_SSH_PROXY >>>"
END_MARKER="# <<< CODEX_SSH_PROXY <<<"

clean_file() {
    file="$1"
    [ -e "$file" ] || return 0

    temp_file=$(mktemp "${TMPDIR:-/tmp}/codex-proxy-clean.XXXXXX")
    if ! awk -v begin="$BEGIN_MARKER" -v end="$END_MARKER" '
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
    ' "$file" > "$temp_file"; then
        rm -f "$temp_file"
        echo "remote-cleanup: malformed managed block in $file" >&2
        exit 1
    fi

    chmod 600 "$temp_file"
    mv "$temp_file" "$file"
}

clean_file "$SHELL_FILE"
clean_file "$ENV_FILE"

echo "removed managed proxy environment"
echo "preserved Codex authentication, custom CA, and backup files"
