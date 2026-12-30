#!/usr/bin/env bash
# Apply, revert or check VoIPiran customizations (overlay + patches) on a git checkout.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CUSTOM_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DEFAULT_TARGET="$(cd "$CUSTOM_DIR/.." && pwd)"
TARGET="$DEFAULT_TARGET"
ACTION="apply"

log() { printf '[voipiran] %s\n' "$*"; }
die() { printf '[voipiran] ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Usage: apply-custom.sh [OPTIONS]

Apply overlay files (voipiran/overlay/) and patches (voipiran/patches/)
onto a clean AVA git checkout, or revert them.

Options:
  --target DIR   Checkout directory (default: repository containing this script)
  --revert       Restore modified files and delete added files from manifest
  --check        Only verify patches apply and list overlay files
  --status       Show whether customizations are currently applied
  -h, --help     Show this help

State is kept in <target>/.voipiran-state/ (excluded from git locally).
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --target)
            [ "$#" -ge 2 ] || die "--target requires a directory"
            TARGET="$2"
            shift 2
            ;;
        --target=*)
            TARGET="${1#*=}"
            shift
            ;;
        --revert)
            ACTION="revert"
            shift
            ;;
        --check)
            ACTION="check"
            shift
            ;;
        --status)
            ACTION="status"
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die "unknown option: $1 (use --help)"
            ;;
    esac
done

[ -d "$TARGET" ] || die "target directory not found: $TARGET"
TARGET="$(cd "$TARGET" && pwd)"
git -C "$TARGET" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "target is not a git checkout: $TARGET"

STATE_DIR="$TARGET/.voipiran-state"
OVERLAY_DIR="$CUSTOM_DIR/overlay"
PATCH_DIR="$CUSTOM_DIR/patches"
MODIFIED_FILE="$STATE_DIR/modified.txt"
ADDED_FILE="$STATE_DIR/added.txt"

is_inside_target() {
    case "$1" in
        /*|*..*|"") return 1 ;;
        .git|.git/*|voipiran|voipiran/*) return 1 ;;
        .env|config/ai-agent.local.yaml) return 1 ;;
        data/*|secrets/*|models/*) return 1 ;;
        *) return 0 ;;
    esac
}

list_overlay_files() {
    [ -d "$OVERLAY_DIR" ] || return 0
    (cd "$OVERLAY_DIR" && find . -type f \
        ! -path './README.md' \
        ! -name '.gitkeep' \
        ! -name '.gitattributes' \
        -print | sed 's|^\./||' | LC_ALL=C sort)
}

list_patches() {
    [ -d "$PATCH_DIR" ] || return 0
    (cd "$PATCH_DIR" && find . -maxdepth 1 -type f -name '*.patch' -print \
        | sed 's|^\./||' | LC_ALL=C sort)
}

exclude_state_from_git() {
    local git_dir exclude
    git_dir="$(git -C "$TARGET" rev-parse --absolute-git-dir 2>/dev/null)" || return 0
    exclude="$git_dir/info/exclude"
    mkdir -p "$(dirname "$exclude")"
    grep -qxF '.voipiran-state/' "$exclude" 2>/dev/null || printf '\n.voipiran-state/\n' >> "$exclude"
}

ensure_clean_for_apply() {
    if ! git -C "$TARGET" diff --quiet || ! git -C "$TARGET" diff --cached --quiet; then
        die "target checkout has uncommitted changes; commit/stash them or revert customizations first"
    fi
}

do_revert() {
    if [ ! -d "$STATE_DIR" ]; then
        log "nothing to revert (no .voipiran-state)"
        return 0
    fi

    if [ -f "$ADDED_FILE" ]; then
        while IFS= read -r path; do
            [ -n "$path" ] || continue
            is_inside_target "$path" || die "unsafe path in state: $path"
            rm -f "$TARGET/$path"
        done < "$ADDED_FILE"
    fi

    if [ -f "$MODIFIED_FILE" ]; then
        while IFS= read -r path; do
            [ -n "$path" ] || continue
            is_inside_target "$path" || die "unsafe path in state: $path"
            if git -C "$TARGET" ls-files --error-unmatch -- "$path" >/dev/null 2>&1; then
                git -C "$TARGET" checkout -- "$path"
            else
                rm -f "$TARGET/$path"
            fi
        done < "$MODIFIED_FILE"
    fi

    rm -rf "$STATE_DIR"
    log "reverted customizations"
}

do_apply() {
    if [ -d "$STATE_DIR" ]; then
        log "customizations already applied; reverting first"
        do_revert
    fi
    ensure_clean_for_apply

    local modified_list added_list tmpdir
    tmpdir="$(mktemp -d)"
    # shellcheck disable=SC2064
    trap "rm -rf '$tmpdir'" EXIT
    modified_list="$tmpdir/modified"
    added_list="$tmpdir/added"
    : > "$modified_list"
    : > "$added_list"

    local patch
    while IFS= read -r patch; do
        [ -n "$patch" ] || continue
        local patch_path="$PATCH_DIR/$patch"
        log "applying patch: $patch"
        git -C "$TARGET" apply --check "$patch_path" \
            || die "patch does not apply cleanly: $patch (is the checkout clean and based on expected upstream?)"
        local added deleted path
        while IFS=$'\t' read -r added deleted path; do
            [ -n "$path" ] || continue
            path="${path#./}"
            is_inside_target "$path" || die "unsafe path in patch $patch: $path"
            if git -C "$TARGET" ls-files --error-unmatch -- "$path" >/dev/null 2>&1; then
                printf '%s\n' "$path" >> "$modified_list"
            else
                printf '%s\n' "$path" >> "$added_list"
            fi
        done < <(git -C "$TARGET" apply --numstat "$patch_path")
        git -C "$TARGET" apply "$patch_path" || die "failed to apply patch: $patch"
    done < <(list_patches)

    local rel src dst
    while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        is_inside_target "$rel" || die "unsafe overlay path: $rel"
        src="$OVERLAY_DIR/$rel"
        dst="$TARGET/$rel"
        log "overlay: $rel"
        if git -C "$TARGET" ls-files --error-unmatch -- "$rel" >/dev/null 2>&1; then
            printf '%s\n' "$rel" >> "$modified_list"
        else
            printf '%s\n' "$rel" >> "$added_list"
        fi
        mkdir -p "$(dirname "$dst")"
        cp -p "$src" "$dst"
    done < <(list_overlay_files)

    mkdir -p "$STATE_DIR"
    LC_ALL=C sort -u "$modified_list" > "$MODIFIED_FILE"
    LC_ALL=C sort -u "$added_list" > "$ADDED_FILE"
    exclude_state_from_git
    log "applied: $(wc -l < "$MODIFIED_FILE" | tr -d ' ') modified, $(wc -l < "$ADDED_FILE" | tr -d ' ') added"
}

do_check() {
    local failed=0 patch patch_path
    while IFS= read -r patch; do
        [ -n "$patch" ] || continue
        patch_path="$PATCH_DIR/$patch"
        if [ -d "$STATE_DIR" ]; then
            if git -C "$TARGET" apply --check --reverse "$patch_path" >/dev/null 2>&1; then
                log "patch OK (currently applied): $patch"
            else
                log "patch cannot be verified while other customizations are applied: $patch"
                failed=1
            fi
        elif git -C "$TARGET" apply --check "$patch_path" >/dev/null 2>&1; then
            log "patch OK: $patch"
        else
            log "patch FAILED check: $patch"
            failed=1
        fi
    done < <(list_patches)

    local rel count=0
    while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        is_inside_target "$rel" || { log "unsafe overlay path: $rel"; failed=1; continue; }
        log "overlay: $rel"
        count=$((count + 1))
    done < <(list_overlay_files)
    log "overlay files: $count"
    return "$failed"
}

do_status() {
    if [ -d "$STATE_DIR" ]; then
        log "customizations applied: $(LC_ALL=C sort -u "$MODIFIED_FILE" 2>/dev/null | wc -l | tr -d ' ') modified, $(LC_ALL=C sort -u "$ADDED_FILE" 2>/dev/null | wc -l | tr -d ' ') added"
        return 0
    fi
    log "customizations not applied"
}

case "$ACTION" in
    apply) do_apply ;;
    revert) do_revert ;;
    check) do_check ;;
    status) do_status ;;
esac
