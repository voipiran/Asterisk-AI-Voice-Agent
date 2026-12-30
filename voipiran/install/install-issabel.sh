#!/usr/bin/env bash
# VoIPiran AVA installer for Issabel.
#
# Clones/uses the fork checkout (branch voipiran), applies our overlay/patches,
# runs upstream preflight, ensures compatible Docker Compose/Buildx plugins,
# configures Asterisk ARI + .env for Issabel, then runs the upstream installer
# fully non-interactively with cloud defaults and no local/offline AI model
# downloads (Admin UI + AI engine are built and started).
#
# Fully non-interactive: no prompts, sensible defaults, safe to re-run.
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
SKIP_ARI=false
UI_ONLY=false
INSTALL_BOT=false

# Non-interactive installer defaults (override via flags or environment).
export INSTALL_NONINTERACTIVE=1
export AVA_DEFAULT_PIPELINE="${AVA_DEFAULT_PIPELINE:-openai_realtime}"
export AVA_LOCAL_AI_SETUP="${AVA_LOCAL_AI_SETUP:-0}"
export AVA_INSTALL_CLI="${AVA_INSTALL_CLI:-0}"

log()  { printf '\n[voipiran-install] %s\n' "$*"; }
info() { printf '  - %s\n' "$*"; }
warn() { printf '  ! WARNING: %s\n' "$*" >&2; }
die()  { printf '\n[voipiran-install] ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Usage: install-issabel.sh [OPTIONS]

Install AVA (fork branch voipiran) on an Issabel host, non-interactively.

Defaults:
  - Pipeline: openai_realtime (cloud provider; configure keys later in Admin UI)
  - Local/offline AI models: NOT installed, local_ai_server NOT started
  - Optional AVA Bot sidecar: NOT installed (AVA_BOT_ENABLED=false)
  - Agent CLI download: skipped
  - Asterisk ARI user/dialplan: configured via issabel-ari-setup.sh if needed
  - Docker Compose/Buildx: upgraded under /usr/local/lib/docker/cli-plugins if
    the distro versions are too old for upstream preflight/build policy

Options:
  --dir DIR         Install directory (default: /opt/voipiran-ava)
  --repo URL        Git repository to clone (default: fork URL)
  --branch NAME     Branch to clone/checkout (default: voipiran)
  --pipeline NAME   Default pipeline (default: openai_realtime; also deepgram,
                    local_hybrid). local_hybrid needs --local-ai.
  --local-ai        Opt in to local AI server setup + model download (OFF by default)
  --bot             Opt in to optional AVA Bot sidecar (OFF by default)
  --install-cli     Opt in to downloading the agent CLI tool (OFF by default)
  --skip-ari        Do not run issabel-ari-setup.sh (manage ARI yourself)
  --ui-only         Legacy flow: run upstream './install.sh --ui' (Admin UI only)
  --prepare-only    Clone, apply customizations, preflight and configure .env,
                    but do not build/start containers
  --skip-docker     Do not let preflight install Docker; require Docker already working
  --skip-preflight  Skip upstream preflight.sh --apply-fixes entirely
  -h, --help        Show this help

Environment overrides: AVA_REPO_URL, AVA_BRANCH, AVA_DIR, AVA_DEFAULT_PIPELINE,
AVA_LOCAL_AI_SETUP, AVA_LOCAL_AI_LANGUAGE, AVA_INSTALL_CLI, AVA_COMPOSE_VERSION,
AVA_BUILDX_VERSION.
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
        --pipeline) [ "$#" -ge 2 ] || die "--pipeline requires a name"; AVA_DEFAULT_PIPELINE="$2"; shift 2 ;;
        --pipeline=*) AVA_DEFAULT_PIPELINE="${1#*=}"; shift ;;
        --local-ai) AVA_LOCAL_AI_SETUP=1; shift ;;
        --bot) INSTALL_BOT=true; shift ;;
        --install-cli) AVA_INSTALL_CLI=1; shift ;;
        --skip-ari) SKIP_ARI=true; shift ;;
        --ui-only) UI_ONLY=true; shift ;;
        --prepare-only) PREPARE_ONLY=true; shift ;;
        --skip-docker) SKIP_DOCKER=true; shift ;;
        --skip-preflight) SKIP_PREFLIGHT=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1 (use --help)" ;;
    esac
done
export AVA_DEFAULT_PIPELINE AVA_LOCAL_AI_SETUP AVA_INSTALL_CLI

case "$AVA_DEFAULT_PIPELINE" in
    local_hybrid|local|3)
        if [ "$AVA_LOCAL_AI_SETUP" != "1" ]; then
            warn "pipeline '$AVA_DEFAULT_PIPELINE' requires local AI server; add --local-ai (offline models will be downloaded)"
        fi
        ;;
esac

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
python3 - <<'PY' || die "python3 is too old or missing sqlite3 (need >=3.6 with sqlite3)"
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
# preflight chowns the checkout to container UID 1000; root must still be able
# to run git safely here (and in update-server.sh) after that.
git config --global --add safe.directory "$INSTALL_DIR" 2>/dev/null || true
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
# 3. Docker + upstream preflight + build tool compatibility
# ---------------------------------------------------------------------------
if [ "$SKIP_PREFLIGHT" = false ]; then
    if [ "$SKIP_DOCKER" = true ]; then
        command -v docker >/dev/null 2>&1 || die "--skip-docker given but docker is not installed"
        docker info >/dev/null 2>&1 || die "--skip-docker given but docker daemon is not running"
    fi
    log "Running upstream preflight --apply-fixes --force (may install Docker on first run)"
    # stdin from /dev/null so preflight never waits on its interactive fallback.
    set +e
    bash ./preflight.sh --apply-fixes --force </dev/null
    pf_rc=$?
    set -e
    if [ "$pf_rc" -ne 0 ]; then
        warn "preflight exited with code $pf_rc (will resolve Docker build tools and re-check)"
    fi
fi

if [ "$SKIP_PREFLIGHT" = false ] || [ "$SKIP_DOCKER" = false ]; then
    command -v docker >/dev/null 2>&1 || die "Docker is not installed. Install Docker CE + Compose v2 for this OS and re-run."
    docker info >/dev/null 2>&1 || die "Docker daemon is not running (systemctl start docker) and re-run."
fi

log "Checking Docker Compose/Buildx compatibility for AVA builds"
tools_before="$(docker compose version 2>/dev/null || true; docker buildx version 2>/dev/null || true)"
if ! bash "$CUSTOM_DIR/install/ensure-docker-build-tools.sh"; then
    die "Docker Compose/Buildx upgrade failed; install compatible plugins and re-run"
fi
tools_after="$(docker compose version 2>/dev/null || true; docker buildx version 2>/dev/null || true)"
tools_changed=false
if [ "$tools_before" != "$tools_after" ]; then
    tools_changed=true
fi

if [ "$SKIP_PREFLIGHT" = false ] && { [ "${pf_rc:-0}" -eq 2 ] || [ "$tools_changed" = true ]; }; then
    log "Re-running upstream preflight after Docker build tooling check"
    set +e
    bash ./preflight.sh --apply-fixes --force </dev/null
    pf_rc=$?
    set -e
    if [ "$pf_rc" -ne 0 ]; then
        warn "preflight exited with code $pf_rc (warnings or unresolved items remain; see output above)"
    fi
fi

# ---------------------------------------------------------------------------
# 4. Issabel-specific .env values (non-interactive, idempotent)
# ---------------------------------------------------------------------------
get_env() {
    local file="$1" key="$2"
    [ -f "$file" ] || { printf ''; return 0; }
    grep -E "^[[:space:]]*${key}=" "$file" 2>/dev/null | tail -n1 | cut -d= -f2- | tr -d '\r' || true
}

upsert_env() {
    local file="$1" key="$2" value="$3" tmp
    touch "$file"
    tmp="$(mktemp "${file}.XXXXXX")"
    if grep -qE "^${key}=" "$file"; then
        # Replace the first active line and drop duplicate active entries.
        awk -v k="$key" -v v="$value" '
            $0 ~ "^" k "=" { if (!done) print k "=" v; done = 1; next }
            { print }
        ' "$file" > "$tmp"
    elif grep -qE "^[[:space:]]*#[[:space:]]*${key}=" "$file"; then
        awk -v k="$key" -v v="$value" '
            !done && $0 ~ "^[[:space:]]*#[[:space:]]*" k "=" { print k "=" v; done = 1; next }
            { print }
        ' "$file" > "$tmp"
    else
        cp "$file" "$tmp"
        printf '%s=%s\n' "$key" "$value" >> "$tmp"
    fi
    # Write in place so existing .env ownership/permissions are preserved.
    cat "$tmp" > "$file"
    rm -f "$tmp"
}

default_env() {
    local file="$1" key="$2" value="$3" current
    current="$(get_env "$file" "$key")"
    if [ -z "$current" ]; then
        upsert_env "$file" "$key" "$value"
    fi
}

if [ ! -f "$INSTALL_DIR/.env" ] && [ -f "$INSTALL_DIR/.env.example" ]; then
    cp "$INSTALL_DIR/.env.example" "$INSTALL_DIR/.env"
    chmod 640 "$INSTALL_DIR/.env"
    info "created .env from .env.example (preflight skipped or did not create it)"
fi

if [ -f "$INSTALL_DIR/.env" ]; then
    log "Updating Issabel-specific values in .env"
    default_env "$INSTALL_DIR/.env" COMPOSE_PROJECT_NAME "asterisk-ai-voice-agent"
    upsert_env "$INSTALL_DIR/.env" HOST_PROJECT_ROOT "$INSTALL_DIR"
    default_env "$INSTALL_DIR/.env" ASTERISK_HOST "127.0.0.1"
    default_env "$INSTALL_DIR/.env" ASTERISK_ARI_PORT "8088"
    default_env "$INSTALL_DIR/.env" ASTERISK_ARI_SCHEME "http"
    default_env "$INSTALL_DIR/.env" ASTERISK_ARI_SSL_VERIFY "true"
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
    # Optional bot is OFF by default for Issabel installs (saves disk/build time).
    if [ "$INSTALL_BOT" = true ]; then
        upsert_env "$INSTALL_DIR/.env" AVA_BOT_ENABLED "true"
    else
        default_env "$INSTALL_DIR/.env" AVA_BOT_ENABLED "false"
    fi
    # Ensure Admin UI JWT secret exists even when preflight is skipped.
    jwt_current="$(get_env "$INSTALL_DIR/.env" JWT_SECRET)"
    if [ -z "$jwt_current" ] || [ "$jwt_current" = "change-me-please" ] || [ "$jwt_current" = "changeme" ]; then
        jwt_secret="$(openssl rand -hex 32 2>/dev/null || python3 -c 'import secrets; print(secrets.token_hex(32))')"
        upsert_env "$INSTALL_DIR/.env" JWT_SECRET "$jwt_secret"
        info "generated JWT_SECRET"
    fi
else
    warn ".env is missing and .env.example not found; upstream install will create defaults."
fi

# ---------------------------------------------------------------------------
# 5. Asterisk ARI user + dialplan (idempotent, backed up by helper)
# ---------------------------------------------------------------------------
if [ "$SKIP_ARI" = false ]; then
    ari_user="$(get_env "$INSTALL_DIR/.env" ASTERISK_ARI_USERNAME)"
    ari_pass="$(get_env "$INSTALL_DIR/.env" ASTERISK_ARI_PASSWORD)"
    if [ -n "$ari_user" ] && [ -n "$ari_pass" ] && [ "$ari_pass" != "asterisk" ] \
        && [ -f /etc/asterisk/ari.conf ] && grep -qE "^[[:space:]]*\[${ari_user}\][[:space:]]*$" /etc/asterisk/ari.conf; then
        log "Asterisk ARI already configured for user '$ari_user' (leaving credentials unchanged)"
    else
        log "Configuring Asterisk ARI user + dialplan (issabel-ari-setup.sh --apply)"
        if bash "$CUSTOM_DIR/install/issabel-ari-setup.sh" --apply --user ava --env-file "$INSTALL_DIR/.env"; then
            info "ARI configured and Asterisk reloaded"
        else
            warn "ARI setup failed; configure ARI manually (see voipiran/install/issabel-ari-setup.sh)"
        fi
    fi
fi

# Align .env ownership for the Admin UI container (runs as UID 1000).
if [ -f "$INSTALL_DIR/.env" ]; then
    chown "1000:$(id -g)" "$INSTALL_DIR/.env" 2>/dev/null || true
    chmod 640 "$INSTALL_DIR/.env" 2>/dev/null || true
fi

# ---------------------------------------------------------------------------
# 5b. Admin UI password shared with the Connect panel (no one-time password)
# ---------------------------------------------------------------------------
log "Synchronizing Admin UI admin password with Connect panel"
if bash "$CUSTOM_DIR/install/sync-admin-password.sh" --dir "$INSTALL_DIR"; then
    info "Admin UI login uses the Connect panel admin password"
else
    warn "could not sync admin password from Connect panel; AVA will generate a one-time password"
fi

if [ "$PREPARE_ONLY" = true ]; then
    log "Prepare-only complete: $INSTALL_DIR"
    echo "Next (non-interactive full install): bash $INSTALL_DIR/voipiran/install/install-issabel.sh"
    exit 0
fi

# ---------------------------------------------------------------------------
# 6. Build and start services (non-interactive; no prompts, no local models)
# ---------------------------------------------------------------------------
if [ "$UI_ONLY" = true ]; then
    log "Starting Admin UI only via upstream install.sh --ui"
    set +e
    bash ./install.sh --ui </dev/null
    rc=$?
    set -e
else
    log "Running upstream install.sh non-interactively (pipeline: $AVA_DEFAULT_PIPELINE, local AI: $AVA_LOCAL_AI_SETUP)"
    info "First build can take 10-20 minutes; no prompts will be asked."
    set +e
    INSTALL_NONINTERACTIVE=1 AVA_DEFAULT_PIPELINE="$AVA_DEFAULT_PIPELINE" \
        AVA_LOCAL_AI_SETUP="$AVA_LOCAL_AI_SETUP" AVA_INSTALL_CLI="$AVA_INSTALL_CLI" \
        bash ./install.sh </dev/null
    rc=$?
    set -e
fi
if [ "$rc" -ne 0 ]; then
    warn "upstream install.sh exited with code $rc"
fi

# Re-align .env ownership in case install.sh rewrote it as root.
if [ -f "$INSTALL_DIR/.env" ]; then
    chown "1000:$(id -g)" "$INSTALL_DIR/.env" 2>/dev/null || true
    chmod 640 "$INSTALL_DIR/.env" 2>/dev/null || true
fi

# ---------------------------------------------------------------------------
# 7. Verification summary
# ---------------------------------------------------------------------------
log "Verification"
docker compose -p "${COMPOSE_PROJECT_NAME:-asterisk-ai-voice-agent}" ps 2>/dev/null || docker ps --format 'table {{.Names}}\t{{.Status}}' || true
for port in 3003 15000; do
    code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 "http://127.0.0.1:${port}/health" 2>/dev/null || true)"
    echo "  Health :${port} -> HTTP ${code:-000}"
done
if [ -f "$INSTALL_DIR/config/ai-agent.local.yaml" ]; then
    echo "  Site config: $INSTALL_DIR/config/ai-agent.local.yaml"
fi
if [ -f "$INSTALL_DIR/config/.first-run-password" ]; then
    echo "  One-time password file: $INSTALL_DIR/config/.first-run-password"
elif grep -q '"password_source": "voipiran_panel"' "$INSTALL_DIR/config/users.json" 2>/dev/null; then
    echo "  Admin UI password: same as Connect panel 'admin' user"
else
    echo "  One-time password: cd $INSTALL_DIR && docker logs admin_ui 2>&1 | grep -i password"
fi

SERVER_IP="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
log "Issabel installation finished (exit code $rc)"
echo "  Install directory : $INSTALL_DIR"
echo "  Branch / revision : $BRANCH @ $(git rev-parse --short HEAD)"
if [ -n "$SERVER_IP" ]; then
    echo "  Admin UI          : http://${SERVER_IP}:3003  (or SSH tunnel: ssh -L 3003:127.0.0.1:3003 root@${SERVER_IP})"
else
    echo "  Admin UI          : http://<server-ip>:3003"
fi
echo "  Default pipeline  : ${AVA_DEFAULT_PIPELINE} (local AI: ${AVA_LOCAL_AI_SETUP}, no offline models downloaded)"
echo ""
echo "Next steps:"
echo "  1. Open Admin UI, sign in as 'admin' (same password as the Connect panel admin)."
echo "  2. In the Admin UI configure provider API keys and Settings (Asterisk ARI already"
echo "     configured on Issabel when ARI user was created; verify ARI credentials/transport)."
echo "  3. Route calls to the 'from-ai-agent' dialplan context (or create a Custom Destination)."
echo "  4. Restrict port 3003 to trusted admin access (firewall/VPN/reverse proxy)."
echo "  5. Later updates: bash $INSTALL_DIR/voipiran/scripts/update-server.sh --yes"
echo "  6. Do NOT use the Admin UI Updates page (it drops overlay/patches)."
echo "  7. Record the result in $INSTALL_DIR/voipiran/docs/deployment-log.md"
exit "$rc"
