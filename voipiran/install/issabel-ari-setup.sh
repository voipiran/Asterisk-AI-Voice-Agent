#!/usr/bin/env bash
# Prepare Asterisk ARI + Stasis dialplan on an Issabel host for AVA.
# Dry-run by default; pass --apply to back up config files and modify them.
set -euo pipefail

ASTERISK_ETC="${ASTERISK_ETC:-/etc/asterisk}"
ARI_USER="ava"
ARI_PASSWORD=""
ARI_PORT="8088"
ARI_BINDADDR="127.0.0.1"
STASIS_APP="asterisk-ai-voice-agent"
DIALPLAN_CONTEXT="from-ai-agent"
APPLY=false
SKIP_DIALPLAN=false
ENV_FILE=""

log()  { printf '[issabel-ari] %s\n' "$*"; }
warn() { printf '[issabel-ari] WARNING: %s\n' "$*" >&2; }
die()  { printf '[issabel-ari] ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Usage: issabel-ari-setup.sh [OPTIONS]

Prepares Asterisk HTTP/ARI and the `from-ai-agent` Stasis context on Issabel.
Dry-run (prints what would change) unless --apply is given.

Options:
  --apply                 Backup and modify /etc/asterisk files, reload Asterisk
  --user NAME             ARI username (default: ava)
  --password PASS         ARI password (default: random, generated)
  --port PORT             ARI HTTP port (default: 8088; existing bindport is kept)
  --bindaddr ADDR         HTTP bindaddr when not already set (default: 127.0.0.1)
  --stasis NAME           Stasis application name (default: asterisk-ai-voice-agent)
  --context NAME          Dialplan context name (default: from-ai-agent)
  --skip-dialplan         Do not add the dialplan context
  --env-file PATH         Also update ASTERISK_ARI_* values in this .env (backup kept)
  -h, --help              Show help

Files touched by --apply: /etc/asterisk/http.conf, ari.conf,
extensions_custom.conf (backups: *.bak.<timestamp>).
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --apply) APPLY=true; shift ;;
        --user) [ "$#" -ge 2 ] || die "--user requires a value"; ARI_USER="$2"; shift 2 ;;
        --password) [ "$#" -ge 2 ] || die "--password requires a value"; ARI_PASSWORD="$2"; shift 2 ;;
        --port) [ "$#" -ge 2 ] || die "--port requires a value"; ARI_PORT="$2"; shift 2 ;;
        --bindaddr) [ "$#" -ge 2 ] || die "--bindaddr requires a value"; ARI_BINDADDR="$2"; shift 2 ;;
        --stasis) [ "$#" -ge 2 ] || die "--stasis requires a value"; STASIS_APP="$2"; shift 2 ;;
        --context) [ "$#" -ge 2 ] || die "--context requires a value"; DIALPLAN_CONTEXT="$2"; shift 2 ;;
        --skip-dialplan) SKIP_DIALPLAN=true; shift ;;
        --env-file) [ "$#" -ge 2 ] || die "--env-file requires a path"; ENV_FILE="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1" ;;
    esac
done

[ "$(id -u)" -eq 0 ] || die "run as root (sudo)"
[ -d "$ASTERISK_ETC" ] || die "Asterisk config dir not found: $ASTERISK_ETC"
command -v python3 >/dev/null 2>&1 || die "python3 is required"
[[ "$ARI_USER" =~ ^[A-Za-z0-9_.-]+$ ]] || die "invalid ARI username: $ARI_USER"

if [ -z "$ARI_PASSWORD" ]; then
    ARI_PASSWORD="$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')"
fi

TS="$(date +%Y%m%d_%H%M%S)"
BACKUP_DIR="${ARI_BACKUP_ROOT:-/root}/ava-ari-backup-$TS"

# Compute planned changes with python, touching nothing on dry-run.
PY_ARGS=(
    "$ASTERISK_ETC/http.conf"
    "$ASTERISK_ETC/ari.conf"
    "$ARI_USER" "$ARI_PASSWORD" "$ARI_PORT" "$ARI_BINDADDR"
    "$APPLY" "$BACKUP_DIR"
)
EFFECTIVE="$(
python3 - "${PY_ARGS[@]}" <<'PY'
import os, re, shutil, sys

http_path, ari_path, user, password, req_port, req_bind, apply_s, backup_dir = sys.argv[1:9]
apply = apply_s == "true"
os.makedirs(backup_dir, exist_ok=True) if apply else None

def read(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            return f.read().splitlines()
    except FileNotFoundError:
        return []

def backup(path):
    if apply and os.path.exists(path):
        shutil.copy2(path, os.path.join(backup_dir, os.path.basename(path)))

def find_section(lines, section):
    start = None
    for i, line in enumerate(lines):
        m = re.match(r"^\s*\[([^\]]+)\]\s*$", line)
        if m:
            if start is not None:
                return start, i
            if m.group(1).strip() == section:
                start = i
    if start is not None:
        return start, len(lines)
    return None, None

def get_section_values(lines, section):
    start, end = find_section(lines, section)
    values = {}
    if start is None:
        return values
    for i in range(start + 1, end):
        m = re.match(r"^\s*([A-Za-z0-9_]+)\s*=\s*(.*)$", lines[i])
        if m:
            values[m.group(1).strip().lower()] = m.group(2).strip()
    return values

def set_section_values(lines, section, updates):
    """Set key=value pairs inside [section], preserving other lines/comments."""
    out = lines[:]
    start, end = find_section(out, section)
    if start is None:
        if out and out[-1].strip() != "":
            out.append("")
        out.append(f"[{section}]")
        start = len(out) - 1
        end = len(out)
    index_by_key = {}
    for i in range(start + 1, end):
        m = re.match(r"^\s*([A-Za-z0-9_]+)\s*=\s*(.*)$", out[i])
        if m:
            index_by_key[m.group(1).strip().lower()] = i
    insert_at = end
    for key, val in updates.items():
        lk = key.lower()
        if lk in index_by_key:
            idx = index_by_key[lk]
            m = re.match(r"^\s*[A-Za-z0-9_]+\s*=\s*(.*)$", out[idx])
            cur = m.group(1).strip() if m else ""
            if cur != val:
                out[idx] = f"{key}={val}"
        else:
            out.insert(insert_at, f"{key}={val}")
            insert_at += 1
    return out

# --- http.conf -----------------------------------------------------------
http_lines = read(http_path)
http_existing = get_section_values(http_lines, "general")
eff_port = http_existing.get("bindport") or str(req_port)
eff_bind = http_existing.get("bindaddr") or req_bind
http_updates = {"enabled": "yes"}
if not http_existing.get("bindport"):
    http_updates["bindport"] = eff_port
if not http_existing.get("bindaddr"):
    http_updates["bindaddr"] = eff_bind
http_lines = set_section_values(http_lines, "general", http_updates)
print(f"http.conf: enabled=yes port={eff_port} bindaddr={eff_bind}", file=sys.stderr)
if apply:
    backup(http_path)
    with open(http_path, "w", encoding="utf-8") as f:
        f.write("\n".join(http_lines) + "\n")
    print(eff_port)

# --- ari.conf ------------------------------------------------------------
ari_lines = read(ari_path)
ari_lines = set_section_values(
    ari_lines, "general",
    {"enabled": "yes", "pretty": "yes", "allowed_origins": "*"},
)
ari_lines = set_section_values(
    ari_lines, user,
    {"type": "user", "read_only": "no", "password": password},
)
print(f"ari.conf: user [{user}] configured (password hidden)", file=sys.stderr)
if apply:
    backup(ari_path)
    with open(ari_path, "w", encoding="utf-8") as f:
        f.write("\n".join(ari_lines) + "\n")
PY
)" || die "failed to compute/apply HTTP/ARI config"

if [ -z "$EFFECTIVE" ]; then
    EFFECTIVE="$ARI_PORT"
fi

# --- dialplan ------------------------------------------------------------
DIALPLAN_FILE="$ASTERISK_ETC/extensions_custom.conf"
if [ "$SKIP_DIALPLAN" = false ]; then
    if grep -qE "^[[:space:]]*\[${DIALPLAN_CONTEXT}\][[:space:]]*$" "$DIALPLAN_FILE" 2>/dev/null; then
        log "dialplan context [$DIALPLAN_CONTEXT] already exists in $DIALPLAN_FILE (not modified)"
    else
        log "dialplan: will add context [$DIALPLAN_CONTEXT] to $DIALPLAN_FILE"
        if [ "$APPLY" = true ]; then
            if [ -f "$DIALPLAN_FILE" ]; then
                cp -p "$DIALPLAN_FILE" "$BACKUP_DIR/extensions_custom.conf" 2>/dev/null || true
                printf '\n' >> "$DIALPLAN_FILE"
            else
                mkdir -p "$BACKUP_DIR"
                touch "$DIALPLAN_FILE"
            fi
            cat >> "$DIALPLAN_FILE" <<EOF
; VoIPiran AVA integration (added by voipiran/install/issabel-ari-setup.sh)
[${DIALPLAN_CONTEXT}]
exten => s,1,NoOp(AVA AI Voice Agent)
 same => n,Answer()
 same => n,Stasis(${STASIS_APP})
 same => n,Hangup()
EOF
        fi
    fi
fi

if [ "$APPLY" = false ]; then
    echo ""
    log "DRY RUN only; nothing changed. Re-run with --apply to modify:"
    if [ "$SKIP_DIALPLAN" = false ]; then
        echo "  http.conf, ari.conf, extensions_custom.conf"
    else
        echo "  http.conf, ari.conf"
    fi
    echo "  ARI URL : http://${ARI_BINDADDR}:${EFFECTIVE}"
    echo "  ARI user: $ARI_USER"
    echo "  Password: (generated only when --password is given or --apply is used with this run)"
    exit 0
fi

# ---- apply mode ---------------------------------------------------------
log "Backups stored in $BACKUP_DIR"

if [ "$ENV_FILE" != "" ] && [ ! -f "$ENV_FILE" ]; then
    warn "env file not found, skipping env update: $ENV_FILE"
elif [ "$ENV_FILE" != "" ] && [ -f "$ENV_FILE" ]; then
    cp -p "$ENV_FILE" "$ENV_FILE.bak.$TS"
    chmod 600 "$ENV_FILE.bak.$TS" 2>/dev/null || true
    upsert() {
        local key="$1" value="$2"
        if grep -qE "^[#[:space:]]*${key}=" "$ENV_FILE"; then
            sed -i "s|^[#[:space:]]*${key}=.*|${key}=${value}|" "$ENV_FILE"
        else
            printf '%s=%s\n' "$key" "$value" >> "$ENV_FILE"
        fi
    }
    upsert ASTERISK_ARI_USERNAME "$ARI_USER"
    upsert ASTERISK_ARI_PASSWORD "$ARI_PASSWORD"
    upsert ASTERISK_ARI_PORT "$EFFECTIVE"
    upsert ASTERISK_ARI_SCHEME "http"
    log "updated $ENV_FILE (backup: $ENV_FILE.bak.$TS)"
fi

if ! command -v asterisk >/dev/null 2>&1; then
    warn "asterisk CLI not found; restart Asterisk manually to load ARI/dialplan"
else
    log "reloading Asterisk HTTP/ARI and dialplan"
    asterisk -rx "module reload res_http_websocket.so" >/dev/null 2>&1 || true
    asterisk -rx "module reload res_ari.so" >/dev/null 2>&1 || true
    asterisk -rx "dialplan reload" >/dev/null 2>&1 || true
    echo ""
    asterisk -rx "http show status" 2>/dev/null || true
    echo ""
    HOST="$ARI_BINDADDR"
    [ "$HOST" = "0.0.0.0" ] && HOST="127.0.0.1"
    code="$(curl -sS -o /dev/null -w '%{http_code}' -u "${ARI_USER}:${ARI_PASSWORD}" "http://${HOST}:${EFFECTIVE}/ari/asterisk/info" 2>/dev/null || true)"
    echo "ARI test  : HTTP ${code:-?}  (expected 200; 401 means credentials mismatch, 000 means HTTP/ARI not listening)"
    if [ "$code" != "200" ]; then
        echo "If ARI is not listening, restart Asterisk (e.g. 'asterisk -rx \"core restart now\"' during a maintenance window) and check 'asterisk -rx \"module show like res_ari\"'."
    fi
fi

echo ""
echo "ARI URL     : http://${ARI_BINDADDR}:${EFFECTIVE}"
echo "ARI username: ${ARI_USER}"
echo "ARI password: ${ARI_PASSWORD}"
echo "Stasis app  : ${STASIS_APP}"
echo "Dialplan    : ${DIALPLAN_CONTEXT},s,1  (route a Custom Destination here)"
if [ "$ENV_FILE" = "" ]; then
    echo "Set these in .env: ASTERISK_ARI_USERNAME=$ARI_USER ASTERISK_ARI_PASSWORD=... ASTERISK_ARI_PORT=$EFFECTIVE"
fi
