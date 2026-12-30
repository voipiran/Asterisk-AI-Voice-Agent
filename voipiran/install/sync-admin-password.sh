#!/usr/bin/env bash
# Sync AVA Admin UI admin password with the VoIPiran Connect panel admin.
#
# The Connect panel (Laravel, database `voipiran`, table `users`) stores the
# admin password as a Laravel-compatible bcrypt hash ($2y$...). AVA's Admin UI
# accepts bcrypt hashes (patch 0003) and reads the recovery admin from
# config/users.json. This script copies the bcrypt hash into config/users.json
# so the same admin password works in both applications and no one-time
# password is generated.
#
# Safe to re-run (idempotent). The hash is never printed.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
INSTALL_DIR="${AVA_DIR:-$DEFAULT_DIR}"
PANEL_DB="${PANEL_DB:-voipiran}"
ISSABEL_CONF="${ISSABEL_CONF:-/etc/issabel.conf}"
QUIET=false

log()  { [ "$QUIET" = true ] || printf '[sync-admin] %s\n' "$*"; }
warn() { printf '[sync-admin] WARNING: %s\n' "$*" >&2; }
die()  { printf '[sync-admin] ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Usage: sync-admin-password.sh [OPTIONS]

Copy the Connect panel admin bcrypt hash (voipiran.users) into AVA's
config/users.json and remove any pending one-time password file.

Options:
  --dir DIR          AVA checkout directory (default: repo root of this script)
  --database NAME    Connect panel database name (default: voipiran)
  --issabel-conf P   Issabel config file with mysqlrootpwd (default: /etc/issabel.conf)
  --quiet            Only print errors/warnings
  -h, --help         Show help

Must be run as root (reads /etc/issabel.conf and the Connect panel database).
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dir) [ "$#" -ge 2 ] || die "--dir requires a path"; INSTALL_DIR="$2"; shift 2 ;;
        --dir=*) INSTALL_DIR="${1#*=}"; shift ;;
        --database) [ "$#" -ge 2 ] || die "--database requires a name"; PANEL_DB="$2"; shift 2 ;;
        --database=*) PANEL_DB="${1#*=}"; shift ;;
        --issabel-conf) [ "$#" -ge 2 ] || die "--issabel-conf requires a path"; ISSABEL_CONF="$2"; shift 2 ;;
        --issabel-conf=*) ISSABEL_CONF="${1#*=}"; shift ;;
        --quiet) QUIET=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1 (use --help)" ;;
    esac
done

[ "$(id -u)" -eq 0 ] || die "run as root: sudo bash $0 $*"
[ -d "$INSTALL_DIR" ] || die "install directory not found: $INSTALL_DIR"
[ -f "$ISSABEL_CONF" ] || die "Issabel config not found: $ISSABEL_CONF"
command -v mysql >/dev/null 2>&1 || die "mysql client not found"
command -v python3 >/dev/null 2>&1 || die "python3 not found"

config_dir="$INSTALL_DIR/config"
users_file="$config_dir/users.json"
first_run_file="$config_dir/.first-run-password"
mkdir -p "$config_dir"

root_pw="$(sed -n 's/^[[:space:]]*mysqlrootpwd[[:space:]]*=[[:space:]]*//p' "$ISSABEL_CONF" | head -n1 | tr -d '\r')"
[ -n "$root_pw" ] || die "mysqlrootpwd not found in $ISSABEL_CONF"

if ! [[ "$PANEL_DB" =~ ^[A-Za-z0-9_]+$ ]]; then
    die "invalid database name: $PANEL_DB"
fi

admin_hash="$(MYSQL_PWD="$root_pw" mysql -u root -NBe \
    "SELECT password FROM \`$PANEL_DB\`.users WHERE user_name='admin' LIMIT 1;" 2>/dev/null || true)"
if [ -z "$admin_hash" ]; then
    die "no admin user found in $PANEL_DB.users (is the Connect panel database available?)"
fi
if ! [[ "$admin_hash" =~ ^\$2[aby]\$[0-9]{2}\$[./A-Za-z0-9]{53}$ ]]; then
    die "panel admin password in $PANEL_DB.users is not a Laravel-compatible bcrypt hash"
fi

SYNC_USERS_FILE="$users_file" \
SYNC_CONFIG_DIR="$config_dir" \
SYNC_FIRST_RUN_FILE="$first_run_file" \
SYNC_ADMIN_HASH="$admin_hash" \
python3 - <<'PY'
import json
import os
import tempfile

users_file = os.environ["SYNC_USERS_FILE"]
config_dir = os.environ["SYNC_CONFIG_DIR"]
first_run_file = os.environ["SYNC_FIRST_RUN_FILE"]
admin_hash = os.environ["SYNC_ADMIN_HASH"].strip()

users = {}
if os.path.exists(users_file):
    with open(users_file, "r", encoding="utf-8") as handle:
        loaded = json.load(handle)
    if isinstance(loaded, dict):
        users = loaded

entry = users.get("admin")
if not isinstance(entry, dict):
    entry = {}
entry.update({
    "username": "admin",
    "hashed_password": admin_hash,
    "disabled": False,
    "must_change_password": False,
    "password_source": "voipiran_panel",
})
users["admin"] = entry

uid = gid = 1000
for candidate in (users_file, first_run_file):
    try:
        status = os.stat(candidate)
        uid, gid = status.st_uid, status.st_gid
        break
    except OSError:
        continue

fd, tmp_path = tempfile.mkstemp(prefix=".users.json.", dir=config_dir)
try:
    os.fchmod(fd, 0o600)
    try:
        os.fchown(fd, uid, gid)
    except PermissionError:
        pass
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        json.dump(users, handle, indent=2)
        handle.write("\n")
        handle.flush()
        os.fsync(handle.fileno())
    os.replace(tmp_path, users_file)
except Exception:
    try:
        os.unlink(tmp_path)
    except OSError:
        pass
    raise
os.chmod(users_file, 0o600)

try:
    os.unlink(first_run_file)
except FileNotFoundError:
    pass
PY

log "Admin UI admin password synchronized from $PANEL_DB.users (bcrypt hash copied)"
