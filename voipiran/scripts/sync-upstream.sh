#!/usr/bin/env bash
# Developer workflow: merge upstream/main into the custom branch (voipiran).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

UPSTREAM_URL="https://github.com/hkjarral/AVA-AI-Voice-Agent-for-Asterisk.git"
PUSH=false

usage() {
    cat <<'EOF'
Usage: sync-upstream.sh [--push]

Run on the development checkout, on branch 'voipiran':
  - reverts applied overlay/patches if any
  - fetches upstream/main and tags
  - merges upstream/main into the current branch
  - moves local 'main' to upstream/main
  - optionally pushes voipiran and main to origin

Options:
  --push   Push updated branch and main to origin (fork) after merge
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --push) PUSH=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "ERROR: unknown option: $1" >&2; exit 2 ;;
    esac
done

log() { printf '[sync-upstream] %s\n' "$*"; }
die() { printf '[sync-upstream] ERROR: %s\n' "$*" >&2; exit 1; }

branch="$(git rev-parse --abbrev-ref HEAD)"
[ "$branch" = "voipiran" ] || die "must run on branch 'voipiran' (current: $branch)"

if [ -d "$ROOT/.voipiran-state" ]; then
    log "reverting applied customizations before update"
    bash "$ROOT/voipiran/scripts/apply-custom.sh" --target "$ROOT" --revert
fi

if [ -n "$(git status --porcelain)" ]; then
    die "working tree is not clean; commit or stash changes first"
fi

if ! git remote get-url upstream >/dev/null 2>&1; then
    log "adding upstream remote"
    git remote add upstream "$UPSTREAM_URL"
fi

log "fetching upstream"
git fetch upstream --tags --prune

old_head="$(git rev-parse HEAD)"
log "merging upstream/main into voipiran"
git merge --no-edit upstream/main

git branch -f main upstream/main 2>/dev/null || log "note: could not update local main ref (checked out elsewhere?)"

if [ "$old_head" = "$(git rev-parse HEAD)" ]; then
    log "already up to date with upstream/main"
else
    log "new HEAD: $(git log -1 --oneline)"
    log "upstream commits merged: $(git rev-list --count "$old_head"..HEAD)"
fi

if [ "$PUSH" = true ]; then
    log "pushing voipiran and main to origin"
    git push origin voipiran
    git push origin main
    log "pushed"
fi

if [ -n "$(git status --porcelain)" ]; then
    log "WARNING: working tree has changes after merge"
fi
