#!/usr/bin/env bash
# Server update: pull origin/voipiran, re-apply customizations, rebuild/recreate.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
# preflight may chown the checkout to container UID 1000; keep root git usable.
git config --global --add safe.directory "$ROOT" 2>/dev/null || true

BRANCH="voipiran"
REMOTE="origin"
YES=false
NO_RESTART=false

usage() {
    cat <<'EOF'
Usage: update-server.sh [OPTIONS]

Run as root on the deployed checkout (branch 'voipiran'):
  1. revert applied overlay/patches
  2. git fetch and fast-forward from origin/voipiran
  3. re-apply overlay/patches
  4. build/recreate affected AVA services

Options:
  --yes         Do not ask for confirmation before recreating containers
  --no-restart  Stop after re-applying customizations (no docker build/restart)
  --remote NAME Remote name to pull from (default: origin)
  -h, --help    Show help

Do not use the in-app Updates page on this deployment; it does not know about
the overlay/patches. This script is the supported update path.
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --yes) YES=true; shift ;;
        --no-restart) NO_RESTART=true; shift ;;
        --remote) [ "$#" -ge 2 ] || { echo "ERROR: --remote requires a name" >&2; exit 2; }; REMOTE="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "ERROR: unknown option: $1" >&2; exit 2 ;;
    esac
done

log() { printf '[update-server] %s\n' "$*"; }
die() { printf '[update-server] ERROR: %s\n' "$*" >&2; exit 1; }

branch="$(git rev-parse --abbrev-ref HEAD)"
[ "$branch" = "$BRANCH" ] || die "expected branch '$BRANCH' (current: $branch)"

state_hashes_before="$(mktemp)"
tmp_paths="$(mktemp)"
trap 'rm -f "$state_hashes_before" "$tmp_paths"' EXIT
hash_applied_state() {
    [ -f "$ROOT/.voipiran-state/modified.txt" ] || return 0
    while IFS= read -r f; do
        [ -n "$f" ] && [ -f "$ROOT/$f" ] && (cd "$ROOT" && sha256sum "$f")
    done < "$ROOT/.voipiran-state/modified.txt"
    if [ -f "$ROOT/.voipiran-state/added.txt" ]; then
        while IFS= read -r f; do
            [ -n "$f" ] && [ -f "$ROOT/$f" ] && (cd "$ROOT" && sha256sum "$f")
        done < "$ROOT/.voipiran-state/added.txt"
    fi
}
if [ -d "$ROOT/.voipiran-state" ]; then
    log "reverting applied customizations"
    hash_applied_state > "$state_hashes_before"
    bash "$ROOT/voipiran/scripts/apply-custom.sh" --target "$ROOT" --revert
fi

# Ignore untracked runtime artifacts (.env.bak.*, .preflight-ok,
# data/asterisk_status.json, data/knowledge/) created by the installer.
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
    die "working tree is not clean; commit/stash changes first"
fi

old_head="$(git rev-parse HEAD)"
log "fetching $REMOTE"
git fetch "$REMOTE" --tags --prune

if git rev-parse --verify --quiet "refs/remotes/$REMOTE/$BRANCH" >/dev/null; then
    target_ref="$REMOTE/$BRANCH"
else
    die "remote branch $REMOTE/$BRANCH not found"
fi

log "fast-forwarding to $target_ref"
git merge --ff-only "$target_ref"

if [ "$old_head" = "$(git rev-parse HEAD)" ]; then
    log "code is already up to date"
else
    log "updated $(git rev-parse --short "$old_head") -> $(git rev-parse --short HEAD)"
fi

log "applying customizations"
bash "$ROOT/voipiran/scripts/apply-custom.sh" --target "$ROOT"

# Collect changed paths from the source update and from applied customizations
# whose content actually changed (avoids rebuilding on every update just
# because a patch is applied).
state_hashes_after="$(mktemp)"
hash_applied_state > "$state_hashes_after"
{
    git diff --name-only "$old_head" HEAD
    diff "$state_hashes_before" "$state_hashes_after" 2>/dev/null | awk '/^[<>] / {print $3}' || true
} | LC_ALL=C sort -u > "$tmp_paths"
rm -f "$state_hashes_after"

needs_build_ui=false
needs_build_engine=false
needs_ui_or_engine=false
while IFS= read -r path; do
    [ -n "$path" ] || continue
    case "$path" in
        admin_ui/*|docker-compose*.yml|scripts/compose-build.sh|cli/internal/buildpolicy/compose-build.sh)
            needs_build_ui=true
            needs_ui_or_engine=true
            ;;
        Dockerfile|requirements.txt|main.py|src/*)
            needs_build_engine=true
            needs_ui_or_engine=true
            ;;
        *)
            ;;
    esac
done < "$tmp_paths"

if [ "$NO_RESTART" = true ]; then
    log "skipping build/restart (--no-restart)"
    exit 0
fi

if [ "$needs_ui_or_engine" = false ]; then
    log "no service-affecting changes detected; nothing to rebuild"
    exit 0
fi

if [ "$YES" = false ] && [ -t 0 ]; then
    printf 'Build/recreate affected services now? [y/N] '
    read -r answer
    case "$answer" in
        y|Y|yes|YES) ;;
        *) log "skipped; run voipiran/scripts/rebuild-ava.sh manually when ready"; exit 0 ;;
    esac
fi

if [ "$needs_build_ui" = false ] && [ "$needs_build_engine" = false ]; then
    log "only runtime files changed; recreating containers"
    bash "$ROOT/voipiran/scripts/rebuild-ava.sh" --no-build admin_ui ai_engine
    exit 0
fi

services=()
[ "$needs_build_ui" = true ] && services+=(admin_ui)
[ "$needs_build_engine" = true ] && services+=(ai_engine)
log "rebuilding: ${services[*]}"
bash "$ROOT/voipiran/scripts/rebuild-ava.sh" "${services[@]}"

# Runtime-mounted source/config changes still need container recreation.
if [ "$needs_build_ui" = false ] && [ "$needs_build_engine" = false ]; then
    bash "$ROOT/voipiran/scripts/rebuild-ava.sh" --no-build admin_ui ai_engine
elif [ "$needs_build_ui" = false ]; then
    bash "$ROOT/voipiran/scripts/rebuild-ava.sh" --no-build admin_ui
elif [ "$needs_build_engine" = false ]; then
    bash "$ROOT/voipiran/scripts/rebuild-ava.sh" --no-build ai_engine
fi
log "update complete"
