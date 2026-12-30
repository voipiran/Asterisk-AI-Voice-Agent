#!/usr/bin/env bash
# Rebuild and recreate AVA services in the current checkout (run as root on the server).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

usage() {
    cat <<'EOF'
Usage: rebuild-ava.sh [SERVICES...] [OPTIONS]

SERVICES (default: admin_ui):
  admin_ui       Build admin_ui image and recreate the container
  ai_engine      Build ai_engine image and recreate the container
  local_ai_server  Build local_ai_server image and recreate the container (optional)
  all            All of the above (local_ai_server only if it was already created)

Options:
  --no-build     Skip docker build; only recreate containers
  --skip-stop-check  (not implemented) placeholder
  -h, --help     Show help

Requires root (or working docker access) and a configured .env in this checkout.
EOF
}

SERVICES=()
NO_BUILD=false
while [ "$#" -gt 0 ]; do
    case "$1" in
        admin_ui|ai_engine|local_ai_server) SERVICES+=("$1"); shift ;;
        all) SERVICES+=(admin_ui ai_engine local_ai_server); shift ;;
        --no-build) NO_BUILD=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "ERROR: unknown argument: $1" >&2; exit 2 ;;
    esac
done
if [ "${#SERVICES[@]}" -eq 0 ]; then
    SERVICES=(admin_ui)
fi

log() { printf '[rebuild-ava] %s\n' "$*"; }
die() { printf '[rebuild-ava] ERROR: %s\n' "$*" >&2; exit 1; }

[ -f "$ROOT/.env" ] || die ".env not found in $ROOT; run the installer/preflight first"
command -v docker >/dev/null 2>&1 || die "docker not found"
docker info >/dev/null 2>&1 || die "docker daemon not reachable (run as root?)"

PROJECT_NAME="$(grep -E '^[[:space:]]*COMPOSE_PROJECT_NAME=' "$ROOT/.env" 2>/dev/null | tail -n1 | cut -d= -f2- | tr -d '"\r' || true)"
PROJECT_NAME="${PROJECT_NAME:-asterisk-ai-voice-agent}"

if docker compose version >/dev/null 2>&1; then
    COMPOSE_BIN=""
    COMPOSE=(docker compose)
elif command -v docker-compose >/dev/null 2>&1; then
    COMPOSE_BIN="docker-compose"
    COMPOSE=(docker-compose)
else
    die "neither 'docker compose' nor 'docker-compose' is available"
fi

RECREATE=()
for svc in "${SERVICES[@]}"; do
    if [ "$svc" = "local_ai_server" ]; then
        if ! docker ps -a --format '{{.Names}}' | grep -qx 'local_ai_server'; then
            log "skipping local_ai_server (container does not exist yet)"
            continue
        fi
    fi
    RECREATE+=("$svc")
    if [ "$NO_BUILD" = false ]; then
        log "building $svc"
        AAVA_COMPOSE_BIN="$COMPOSE_BIN" COMPOSE_PROJECT_NAME="$PROJECT_NAME" \
            bash "$ROOT/scripts/compose-build.sh" "$svc"
    fi
done

if [ "${#RECREATE[@]}" -eq 0 ]; then
    log "nothing to recreate"
    exit 0
fi

log "recreating: ${RECREATE[*]}"
"${COMPOSE[@]}" -p "$PROJECT_NAME" up -d --no-build --pull never --force-recreate "${RECREATE[@]}"
log "done"
