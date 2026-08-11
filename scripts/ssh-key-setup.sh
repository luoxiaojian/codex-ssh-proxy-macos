#!/bin/sh

set -eu
umask 077

PROGRAM="${0##*/}"

SSH_BIN="${SSH_KEY_SETUP_SSH_BIN:-/usr/bin/ssh}"
SSH_CONFIG_TEST_BIN="${SSH_KEY_SETUP_CONFIG_TEST_BIN:-$SSH_BIN}"
SSH_COPY_ID_BIN="${SSH_KEY_SETUP_COPY_ID_BIN:-/usr/bin/ssh-copy-id}"
SSH_KEYGEN_BIN="${SSH_KEY_SETUP_KEYGEN_BIN:-/usr/bin/ssh-keygen}"
SSH_CONFIG_FILE="${SSH_KEY_SETUP_CONFIG_FILE:-$HOME/.ssh/config}"

REMOTE_PORT="22"
IDENTITY_FILE="${SSH_KEY_SETUP_IDENTITY_FILE:-$HOME/.ssh/id_ed25519}"
PUBLIC_KEY=""
TEMP_PUBLIC_KEY=""
TEMP_STRIPPED=""
TEMP_CONFIG=""

usage() {
    cat <<'EOF'
Usage:
  ssh-key-setup HOSTNAME IP USER [options]

Arguments:
  HOSTNAME                 local SSH Host alias, for example: dev-a
  IP                       server IP address or DNS name
  USER                     remote SSH user

Options:
  --identity PRIVATE_KEY   default: ~/.ssh/id_ed25519
  --port PORT              default: 22
  -h, --help               show this help

The command uses the system ssh-copy-id program, which may prompt for the
server password. The password is handled by OpenSSH and is never read, stored,
or logged by this script. After installing the public key, the command writes
one marked Host block to ~/.ssh/config and verifies passwordless key login.

This tool is independent of Codex and proxy configuration.
EOF
}

warn() {
    echo "$PROGRAM: $*" >&2
}

die() {
    warn "$*"
    exit 1
}

cleanup() {
    [ -z "$TEMP_PUBLIC_KEY" ] || rm -f "$TEMP_PUBLIC_KEY"
    [ -z "$TEMP_STRIPPED" ] || rm -f "$TEMP_STRIPPED"
    [ -z "$TEMP_CONFIG" ] || rm -f "$TEMP_CONFIG"
}

trap cleanup EXIT
trap 'cleanup; exit 130' HUP INT TERM

validate_hostname() {
    value="$1"
    case "$value" in
        ''|-*|*[!A-Za-z0-9._-]*) die "invalid SSH hostname: $value" ;;
    esac
    [ "${#value}" -le 64 ] || die "SSH hostname is too long (maximum 64 characters)"
}

validate_address() {
    value="$1"
    case "$value" in
        ''|-*|*[!A-Za-z0-9._:-]*) die "invalid IP address or DNS name: $value" ;;
    esac
    [ "${#value}" -le 253 ] || die "IP address or DNS name is too long"
}

validate_user() {
    value="$1"
    case "$value" in
        ''|-*|*[!A-Za-z0-9._-]*) die "invalid remote user: $value" ;;
    esac
}

validate_port() {
    value="$1"
    case "$value" in
        ''|*[!0-9]*) die "port must be an integer" ;;
    esac
    if [ "$value" -lt 1 ] || [ "$value" -gt 65535 ]; then
        die "port must be between 1 and 65535"
    fi
}

validate_path() {
    name="$1"
    value="$2"
    case "$value" in
        ''|*[!A-Za-z0-9._/@+,:=-]*) die "$name contains unsupported characters" ;;
    esac
}

alias_declared_in_file() {
    file="$1"
    wanted="$2"
    [ -f "$file" ] || return 1

    awk -v wanted="$wanted" '
        tolower($1) == "host" {
            for (field = 2; field <= NF; field += 1) {
                if (tolower($field) == tolower(wanted)) found = 1
            }
        }
        END { exit(found ? 0 : 1) }
    ' "$file"
}

select_public_key() {
    if [ -r "$IDENTITY_FILE.pub" ]; then
        PUBLIC_KEY="$IDENTITY_FILE.pub"
        return 0
    fi

    [ -x "$SSH_KEYGEN_BIN" ] || die "ssh-keygen executable not found: $SSH_KEYGEN_BIN"
    TEMP_PUBLIC_KEY=$(mktemp "${TMPDIR:-/tmp}/ssh-key-setup.XXXXXX.pub") || return 1
    if ! "$SSH_KEYGEN_BIN" -y -f "$IDENTITY_FILE" > "$TEMP_PUBLIC_KEY"; then
        die "could not derive a public key from $IDENTITY_FILE"
    fi
    chmod 600 "$TEMP_PUBLIC_KEY"
    PUBLIC_KEY="$TEMP_PUBLIC_KEY"
}

prepare_ssh_config() {
    ssh_dir=$(dirname -- "$SSH_CONFIG_FILE")
    begin_marker="# >>> ssh-key-setup:$SSH_HOST >>>"
    end_marker="# <<< ssh-key-setup:$SSH_HOST <<<"

    mkdir -p "$ssh_dir"
    chmod 700 "$ssh_dir"

    if [ -L "$SSH_CONFIG_FILE" ]; then
        die "refusing to replace symlinked SSH config: $SSH_CONFIG_FILE"
    fi
    if [ -e "$SSH_CONFIG_FILE" ] && [ ! -f "$SSH_CONFIG_FILE" ]; then
        die "SSH config is not a regular file: $SSH_CONFIG_FILE"
    fi

    TEMP_STRIPPED=$(mktemp "$ssh_dir/config.ssh-key-setup.XXXXXX") || return 1
    if [ -f "$SSH_CONFIG_FILE" ]; then
        if ! awk -v begin="$begin_marker" -v end="$end_marker" '
            $0 == begin {
                if (inside || seen) malformed = 1
                inside = 1
                seen = 1
                next
            }
            $0 == end {
                if (!inside) malformed = 1
                inside = 0
                next
            }
            !inside { print }
            END {
                if (inside || malformed) exit 42
            }
        ' "$SSH_CONFIG_FILE" > "$TEMP_STRIPPED"; then
            die "malformed managed block in $SSH_CONFIG_FILE"
        fi
    else
        : > "$TEMP_STRIPPED"
    fi

    if alias_declared_in_file "$TEMP_STRIPPED" "$SSH_HOST"; then
        die "SSH Host already exists outside a managed block: $SSH_HOST"
    fi

    TEMP_CONFIG=$(mktemp "$ssh_dir/config.ssh-key-setup.XXXXXX") || return 1
    {
        printf '%s\n' "$begin_marker"
        printf 'Host %s\n' "$SSH_HOST"
        printf '    HostName %s\n' "$REMOTE_ADDRESS"
        printf '    User %s\n' "$REMOTE_USER"
        printf '    Port %s\n' "$REMOTE_PORT"
        printf '    IdentityFile "%s"\n' "$IDENTITY_FILE"
        printf '%s\n' '    IdentitiesOnly yes'
        printf '%s\n' '    ServerAliveInterval 50'
        printf '%s\n' '    ServerAliveCountMax 3'
        printf '%s\n' "$end_marker"
        if [ -s "$TEMP_STRIPPED" ]; then
            printf '\n'
            cat "$TEMP_STRIPPED"
        fi
    } > "$TEMP_CONFIG"
    chmod 600 "$TEMP_CONFIG"
}

validate_prepared_config() {
    rendered=$(
        "$SSH_CONFIG_TEST_BIN" -F "$TEMP_CONFIG" -G "$SSH_HOST" 2>/dev/null
    ) || die "OpenSSH could not parse the prepared SSH config"

    rendered_host=$(printf '%s\n' "$rendered" | awk '$1 == "hostname" { print $2; exit }')
    rendered_user=$(printf '%s\n' "$rendered" | awk '$1 == "user" { print $2; exit }')
    rendered_port=$(printf '%s\n' "$rendered" | awk '$1 == "port" { print $2; exit }')
    rendered_identities_only=$(
        printf '%s\n' "$rendered" | awk '$1 == "identitiesonly" { print $2; exit }'
    )

    [ "$rendered_host" = "$REMOTE_ADDRESS" ] || die "rendered HostName does not match"
    [ "$rendered_user" = "$REMOTE_USER" ] || die "rendered User does not match"
    [ "$rendered_port" = "$REMOTE_PORT" ] || die "rendered Port does not match"
    [ "$rendered_identities_only" = "yes" ] || die "rendered IdentitiesOnly does not match"

    if ! printf '%s\n' "$rendered" | awk -v wanted="$IDENTITY_FILE" '
        $1 == "identityfile" && $2 == wanted { found = 1 }
        END { exit(found ? 0 : 1) }
    '; then
        die "rendered IdentityFile does not match"
    fi
}

install_prepared_config() {
    if [ -f "$SSH_CONFIG_FILE" ]; then
        cp -p "$SSH_CONFIG_FILE" "$SSH_CONFIG_FILE.ssh-key-setup.bak"
        chmod 600 "$SSH_CONFIG_FILE.ssh-key-setup.bak"
    fi
    mv "$TEMP_CONFIG" "$SSH_CONFIG_FILE"
    TEMP_CONFIG=""
    chmod 600 "$SSH_CONFIG_FILE"
}

case "${1:-}" in
    -h|--help)
        usage
        exit 0
        ;;
esac

if [ "$#" -lt 3 ]; then
    usage >&2
    exit 2
fi

SSH_HOST="$1"
REMOTE_ADDRESS="$2"
REMOTE_USER="$3"
shift 3

while [ "$#" -gt 0 ]; do
    case "$1" in
        --identity)
            [ "$#" -ge 2 ] || die "--identity requires a file"
            IDENTITY_FILE="$2"
            shift 2
            ;;
        --port)
            [ "$#" -ge 2 ] || die "--port requires a value"
            REMOTE_PORT="$2"
            shift 2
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

case "$IDENTITY_FILE" in
    '~') IDENTITY_FILE="$HOME" ;;
    '~/'*) IDENTITY_FILE="$HOME/${IDENTITY_FILE#\~/}" ;;
    /*) ;;
    *) IDENTITY_FILE="$(pwd)/$IDENTITY_FILE" ;;
esac

validate_hostname "$SSH_HOST"
validate_address "$REMOTE_ADDRESS"
validate_user "$REMOTE_USER"
validate_port "$REMOTE_PORT"
validate_path "identity path" "$IDENTITY_FILE"
validate_path "SSH config path" "$SSH_CONFIG_FILE"

[ -f "$IDENTITY_FILE" ] || die "private key not found: $IDENTITY_FILE"
[ -r "$IDENTITY_FILE" ] || die "private key is not readable: $IDENTITY_FILE"
[ -x "$SSH_BIN" ] || die "ssh executable not found: $SSH_BIN"
[ -x "$SSH_CONFIG_TEST_BIN" ] || die "SSH config checker not found: $SSH_CONFIG_TEST_BIN"
[ -x "$SSH_COPY_ID_BIN" ] || die "ssh-copy-id executable not found: $SSH_COPY_ID_BIN"

select_public_key
prepare_ssh_config
validate_prepared_config

echo "$SSH_HOST: installing $PUBLIC_KEY on $REMOTE_USER@$REMOTE_ADDRESS"
echo "$SSH_HOST: enter the server password if ssh-copy-id prompts for it"
"$SSH_COPY_ID_BIN" \
    -F /dev/null \
    -i "$PUBLIC_KEY" \
    -p "$REMOTE_PORT" \
    -o StrictHostKeyChecking=accept-new \
    "$REMOTE_USER@$REMOTE_ADDRESS"

echo "$SSH_HOST: verifying direct key login"
if ! "$SSH_BIN" \
    -F /dev/null \
    -o BatchMode=yes \
    -o PasswordAuthentication=no \
    -o KbdInteractiveAuthentication=no \
    -o IdentitiesOnly=yes \
    -o StrictHostKeyChecking=accept-new \
    -o ConnectTimeout=10 \
    -l "$REMOTE_USER" \
    -p "$REMOTE_PORT" \
    -i "$IDENTITY_FILE" \
    "$REMOTE_ADDRESS" true; then
    die "public key was copied, but direct key login failed"
fi

install_prepared_config

if ! "$SSH_BIN" \
    -F "$SSH_CONFIG_FILE" \
    -o BatchMode=yes \
    -o PasswordAuthentication=no \
    -o KbdInteractiveAuthentication=no \
    -o ClearAllForwardings=yes \
    -o ConnectTimeout=10 \
    "$SSH_HOST" true; then
    die "SSH config was written, but key login through $SSH_HOST failed"
fi

echo "$SSH_HOST: SSH key login is ready"
echo "$SSH_HOST: config: $SSH_CONFIG_FILE"
echo "$SSH_HOST: connect with: ssh $SSH_HOST"
