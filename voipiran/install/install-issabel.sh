#!/usr/bin/env bash
# VoIPiran AVA installer for Issabel.
#
# Clones/uses the fork checkout (branch voipiran), applies our overlay/patches,
# runs upstream preflight, sets Issabel-specific .env values and starts the
# Admin UI (upstream `install.sh --ui`).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CUSTOM_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

DEFAULT_REPO="${AVA_REPO_URL:-https://github.com/voipiran/Asterisk-AI-Voice-Agent.git}"
DEFAULT_BRANCH="${AVA_BRANCH:-voipiran}"
DEFAULT_DIR="${AVA_DIR:-/opt/voipiran-ava}"

REPO_URL="$DEFAULT_REPO"
BRANCH="$DEFAULT_BRANCH"
INSTALL_DIR="$DEFAULT_DIR"
SKIP_DOCKER=false
PREPARE_ONLY=false
SKIP_PREFLIGHT=false

log()  { printf '\n[voipiran-install] %s\n' "$*"; }
info() { printf '  - %s\n' "$*"; }
warn() { printf '  ! WARNING: %s\n' "$*" >&2; }
die()  { printf '\n[voipiran-install] ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Usage: install-issabel.sh [OPTIONS]

Install AVA (fork branch voipiran) on an Issabel host.

Options:
  --dir DIR         Install directory (default: /opt/voipiran-ava)
  --repo URL        Git repository to clone (default: fork URL)
  --branch NAME     Branch to clone/checkout (default: voipiran)
  --prepare-only    Clone, apply customizations, preflight and configure .env,
                    but do not build/start Admin UI
  --skip-docker     Do not let preflight install Docker; require Docker already working
  --skip-preflight  Skip upstream preflight.sh --apply-fixes entirely
  -h, --help        Show this help

Environment overrides: AVA_REPO_URL, AVA_BRANCH, AVA_DIR.
Must be run as root (sudo).
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dir) [ "$#" -ge 2 ] || die "--dir requires a path"; INSTALL_DIR="$2"; shift 2 ;;
        --dir=*) INSTALL_DIR="${1#*=}"; shift ;;
        --repo) [ "$#" -ge 2 ] || die "--repo requires a URL"; REPO_URL="$2"; shift 2 ;;
        --repo=*) REPO_URL="${1#*=}"; shift ;;
        --branch) [ "$#" -ge 2 ] || die "--branch requires a name"; BRANCH="$2"; shift 2 ;;
        --branch=*) BRANCH="${1#*=}"; shift ;;
        --prepare-only) PREPARE_ONLY=true; shift ;;
        --skip-docker) SKIP_DOCKER=true; shift ;;
        --skip-preflight) SKIP_PREFLIGHT=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1 (use --help)" ;;
    esac
done

# ---------------------------------------------------------------------------
# 0. Preconditions and host detection
# ---------------------------------------------------------------------------
[ "$(id -u)" -eq 0 ] || die "run as root: sudo bash $0 $*"
[ "$(uname -s)" = "Linux" ] || die "this installer is for Linux (Issabel) hosts only"
[ "$(uname -m)" = "x86_64" ] || warn "architecture $(uname -m) is not upstream-supported (x86_64 expected)"

OS_PRETTY="unknown"
if [ -f /etc/os-release ]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    OS_PRETTY="${PRETTY_NAME:-${ID:-unknown} ${VERSION_ID:-}}"
fi
IS_ISSABEL=false
if [ -d /etc/issabel ] || [ -f /etc/issabel.conf ] || command -v issabel-config >/dev/null 2>&1 \
    || (command -v rpm >/dev/null 2>&1 && rpm -q 'issabel*' >/dev/null 2>&1); then
    IS_ISSABEL=true
fi

log "Host: $OS_PRETTY (Issabel detected: $IS_ISSABEL, arch: $(uname -m))"
if [ "$IS_ISSABEL" = false ]; then
    warn "Issabel markers not found; continuing because this script also works on generic PBX hosts"
fi

pkg_install() {
    if command -v dnf >/dev/null 2>&1; then
        dnf install -y "$@"
    elif command -v yum >/dev/null 2>&1; then
        yum install -y "$@"
    else
        return 1
    fi
}

log "Checking base prerequisites"
missing=()
for bin in git curl openssl tar; do
    command -v "$bin" >/dev/null 2>&1 || missing+=("$bin")
done
command -v python3 >/dev/null 2>&1 || missing+=("python3")
if [ "${#missing[@]}" -gt 0 ]; then
    info "installing missing packages: ${missing[*]}"
    pkg_install ca-certificates "${missing[@]}" \
        || die "could not install packages (${missing[*]}). On EOL CentOS 7 check yum repos, then re-run."
fi
for bin in git curl openssl python3; do
    command -v "$bin" >/dev/null 2>&1 || die "required command not found: $bin"
done
python3 - <<'PY' || die "python3 is too old or missing sqlite3 (need >= 3.6 with sqlite3)"
import sys, sqlite3
sys.exit(0 if sys.version_info >= (3, 6) else 1)
PY
info "git $(git --version | awk '{print $3}'), python3 $(python3 --version 2>&1 | awk '{print $2}')"

if command -v asterisk >/dev/null 2>&1; then
    AST_VER="$(asterisk -V 2>/dev/null || true)"
    info "Asterisk: ${AST_VER:-unknown}"
    case "$AST_VER" in
        *"18."*|*"19."*|*"20."*|*"21."*|*"22."*|*"23."*) ;;
        "") warn "could not determine Asterisk version" ;;
        *) warn "upstream AVA v8 targets Asterisk 18+ (detected: $AST_VER); continue at your own risk" ;;
    esac
fi

# ---------------------------------------------------------------------------
# 1. Get the checkout
# ---------------------------------------------------------------------------
if [ -d "$INSTALL_DIR/.git" ]; then
    log "Using existing checkout: $INSTALL_DIR"
else
    if [ -e "$INSTALL_DIR" ] && [ -n "$(ls -A "$INSTALL_DIR" 2>/dev/null || true)" ]; then
        die "install directory exists and is not empty/non-git: $INSTALL_DIR"
    fi
    log "Cloning $REPO_URL (branch $BRANCH) into $INSTALL_DIR"
    mkdir -p "$(dirname "$INSTALL_DIR")"
    if ! git clone --branch "$BRANCH" "$REPO_URL" "$INSTALL_DIR"; then
        die "git clone failed. Ensure the '$BRANCH' branch is pushed to $REPO_URL (run sync-upstream.sh --push locally)."
    fi
fi

cd "$INSTALL_DIR"
current_branch="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
if [ "$current_branch" != "$BRANCH" ]; then
    warn "checkout is on branch '$current_branch' (expected '$BRANCH'); attempt checkout"
    git checkout "$BRANCH" || die "cannot checkout branch $BRANCH"
fi

[ -f "$INSTALL_DIR/install.sh" ] || die "upstream install.sh not found in $INSTALL_DIR"
[ -f "$CUSTOM_DIR/scripts/apply-custom.sh" ] || die "custom scripts missing at $CUSTOM_DIR/scripts/apply-custom.sh"
git config --local core.fileMode false 2>/dev/null || true

# ---------------------------------------------------------------------------
# 2. Apply our customizations (overlay + patches)
# ---------------------------------------------------------------------------
log "Applying VoIPiran customizations"
bash "$CUSTOM_DIR/scripts/apply-custom.sh" --target "$INSTALL_DIR"

# ---------------------------------------------------------------------------
# 3. Docker + upstream preflight
# ---------------------------------------------------------------------------
if [ "$SKIP_PREFLIGHT" = false ]; then
    if [ "$SKIP_DOCKER" = true ]; then
        command -v docker >/dev/null 2>&1 || die "--skip-docker given but docker is not installed"
        docker info >/dev/null 2>&1 || die "--skip-docker given but docker daemon is not running"
    fi
    log "Running upstream preflight --apply-fixes --force (may install Docker on first run)"
    set +e
    bash ./preflight.sh --apply-fixes --force
    pf_rc=$?
    set -e
    if [ "$pf_rc" -ne 0 ]; then
        warn "preflight exited with code $pf_rc (warnings or unresolved items remain; see output above)"
    fi
fi

if [ "$SKIP_PREFLIGHT" = false ] || [ "$SKIP_DOCKER" = false ]; then
    command -v docker >/dev/null 2>&1 || die "Docker is not installed. Install Docker CE + Compose v2 for this OS and re-run."
    docker info >/dev/null 2>&1 || die "Docker daemon is not running (systemctl start docker) and re-run."
fi

# ---------------------------------------------------------------------------
# 4. Issabel-specific .env values
# ---------------------------------------------------------------------------
upsert_env() {
    local file="$1" key="$2" value="$3"
    touch "$file"
    if grep -qE "^[#[:space:]]*${key}=" "$file"; then
        sed -i "s|^[#[:space:]]*${key}=.*|${key}=${value}|" "$file"
    else
        printf '%s=%s\n' "$key" "$value" >> "$file"
    fi
}

if [ ! -f "$INSTALL_DIR/.env" ] && [ -f "$INSTALL_DIR/.env.example" ]; then
    cp "$INSTALL_DIR/.env.example" "$INSTALL_DIR/.env"
    chmod 600 "$INSTALL_DIR/.env"
    info "created .env from .env.example (preflight skipped or did not create it)"
fi

if [ -f "$INSTALL_DIR/.env" ]; then
    log "Updating Issabel-specific values in .env"
    upsert_env "$INSTALL_DIR/.env" HOST_PROJECT_ROOT "$INSTALL_DIR"
    if id asterisk >/dev/null 2>&1; then
        upsert_env "$INSTALL_DIR/.env" ASTERISK_UID "$(id -u asterisk)"
        upsert_env "$INSTALL_DIR/.env" ASTERISK_GID "$(id -g asterisk)"
        info "ASTERISK_UID=$(id -u asterisk) ASTERISK_GID=$(id -g asterisk)"
    else
        warn "user 'asterisk' not found; ASTERISK_UID/GID left unchanged"
    fi
    if command -v stat >/dev/null 2>&1 && [ -S /var/run/docker.sock ]; then
        docker_gid="$(stat -c '%g' /var/run/docker.sock 2>/dev/null || true)"
        [ -n "$docker_gid" ] && upsert_env "$INSTALL_DIR/.env" DOCKER_GID "$docker_gid"
    fi
else
    warn ".env is missing and .env.example not found; upstream install will create defaults."
fi

if [ "$PREPARE_ONLY" = true ]; then
    log "Prepare-only complete: $INSTALL_DIR"
    echo "Next: cd $INSTALL_DIR && ./install.sh --ui"
    exit 0
fi

# ---------------------------------------------------------------------------
# 5. Build and start Admin UI (upstream bootstrap; Setup Wizard completes config)
# ---------------------------------------------------------------------------
log "Starting Admin UI via upstream install.sh --ui (builds Docker image; can take several minutes)"
bash ./install.sh --ui

# ---------------------------------------------------------------------------
# 6. Summary
# ---------------------------------------------------------------------------
SERVER_IP="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
LOGIN_PASSWORD_CMD="cd $INSTALL_DIR && docker logs admin_ui 2>&1 | grep -i password"
log "Issabel installation bootstrap finished"
echo "  Install directory : $INSTALL_DIR"
echo "  Branch / revision : $BRANCH @ $(git rev-parse --short HEAD)"
if [ -n "$SERVER_IP" ]; then
    echo "  Admin UI          : http://${SERVER_IP}:3003  (or SSH tunnel: ssh -L 3003:127.0.0.1:3003 root@${SERVER_IP})"
else
    echo "  Admin UI          : http://<server-ip>:3003"
fi
echo "  One-time password : $LOGIN_PASSWORD_CMD"
echo "                      (also in $INSTALL_DIR/config/.first-run-password)"
echo ""
echo "Next steps:"
echo "  1. Open Admin UI, sign in as 'admin' with the one-time password, change it."
echo "  2. Complete the Setup Wizard (provider/API key, ARI, transport)."
echo "  3. If ARI is not configured on Issabel yet:"
echo "       sudo bash $INSTALL_DIR/voipiran/install/issabel-ari-setup.sh          # dry-run preview"
echo "       sudo bash $INSTALL_DIR/voipiran/install/issabel-ari-setup.sh --apply  # apply + reload"
echo "  4. Restrict port 3003 to trusted admin access (firewall/VPN/reverse proxy)."
echo "  5. Record the result in $INSTALL_DIR/voipiran/docs/deployment-log.md"
