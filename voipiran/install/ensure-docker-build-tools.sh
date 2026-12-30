#!/usr/bin/env bash
# Ensure Docker Compose + Buildx CLI plugins satisfy AVA's build policy:
#   - docker compose build --print
#   - docker buildx bake --allow / --load
# Rocky/CentOS 8 ships older plugins in /usr/libexec/docker/cli-plugins that
# fail upstream preflight. Install newer official binaries into
# /usr/local/lib/docker/cli-plugins (higher precedence, no rpm conflicts).
set -euo pipefail

COMPOSE_VERSION="${AVA_COMPOSE_VERSION:-v5.8.1}"
BUILDX_VERSION="${AVA_BUILDX_VERSION:-v0.39.1}"
PLUGIN_DIR="${AVA_DOCKER_CLI_PLUGIN_DIR:-/usr/local/lib/docker/cli-plugins}"

log()  { printf '[docker-build-tools] %s\n' "$*"; }
warn() { printf '[docker-build-tools] WARNING: %s\n' "$*" >&2; }
die()  { printf '[docker-build-tools] ERROR: %s\n' "$*" >&2; exit 1; }

command -v docker >/dev/null 2>&1 || die "docker is not installed"

compose_ok() {
    docker compose build --help 2>/dev/null | grep -Fq -- '--print'
}
buildx_ok() {
    docker buildx bake --help 2>/dev/null | grep -Fq -- '--allow' \
        && docker buildx bake --help 2>/dev/null | grep -Fq -- '--load'
}

if compose_ok && buildx_ok; then
    log "Docker Compose and Buildx already satisfy AVA build requirements"
    exit 0
fi

arch="$(uname -m)"
case "$arch" in
    x86_64|amd64)
        COMPOSE_ASSET="docker-compose-linux-x86_64"
        BUILDX_ASSET="buildx-${BUILDX_VERSION}.linux-amd64"
        ;;
    aarch64|arm64)
        COMPOSE_ASSET="docker-compose-linux-aarch64"
        BUILDX_ASSET="buildx-${BUILDX_VERSION}.linux-arm64"
        ;;
    *)
        die "unsupported architecture: $arch (install compatible Compose/Buildx plugins manually)"
        ;;
esac

if [ "$(id -u)" -ne 0 ]; then
    die "run as root to install plugins into $PLUGIN_DIR"
fi
command -v curl >/dev/null 2>&1 || die "curl is required"
mkdir -p "$PLUGIN_DIR"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/ava-docker-tools.XXXXXXXX")"
trap 'rm -rf -- "$tmp_dir"' EXIT

install_plugin() {
    local name="$1" url="$2" check_cmd="$3"
    local tmp="$tmp_dir/$name"
    log "Downloading compatible $name from $url"
    if ! curl -fsSL --retry 3 --retry-delay 2 -o "$tmp" "$url"; then
        die "failed to download $url (server needs GitHub access or preinstall newer Compose/Buildx)"
    fi
    chmod 0755 "$tmp"
    if ! "$tmp" version >/dev/null 2>&1; then
        die "downloaded $name binary failed to execute on this host"
    fi
    install -m 0755 "$tmp" "$PLUGIN_DIR/$name"
    log "Installed $PLUGIN_DIR/$name"
    [ -z "$check_cmd" ] || true
}

if ! compose_ok; then
    install_plugin docker-compose \
        "https://github.com/docker/compose/releases/download/${COMPOSE_VERSION}/${COMPOSE_ASSET}" "compose"
fi
if ! buildx_ok; then
    install_plugin docker-buildx \
        "https://github.com/docker/buildx/releases/download/${BUILDX_VERSION}/${BUILDX_ASSET}" "buildx"
fi

compose_ok || die "docker compose build --print is still unavailable after upgrade"
buildx_ok || die "docker buildx bake --allow/--load is still unavailable after upgrade"
log "Docker Compose/Buildx ready: $(docker compose version 2>/dev/null); $(docker buildx version 2>/dev/null)"
