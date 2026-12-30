# AGENTS.md - VoIPiran AVA customization layer

Read this file before changing anything in `voipiran/`. It explains how our
customizations stay separate from upstream and how to update safely.

## Goal and constraints

- We run a fork of
  `https://github.com/hkjarral/AVA-AI-Voice-Agent-for-Asterisk` on **Issabel**.
- We must always be able to pull upstream updates **without losing our changes**.
- Upstream files are never edited permanently on the custom branch. All custom
  work lives in the `voipiran/` directory or is applied from it at deploy time.
- Secrets and site configuration (`.env`, API keys, `config/ai-agent.local.yaml`,
  `data/`, `secrets/`) are **never** committed. They live only on the server.

## Branches and remotes

| Branch | Meaning | Rules |
|---|---|---|
| `main` | Exact mirror of `upstream/main` | Fast-forward only. Never commit custom work here. |
| `voipiran` | Our working/deploy branch | Always based on `main` plus commits touching only `voipiran/**`. |

Remotes:
- `origin` = `https://github.com/voipiran/Asterisk-AI-Voice-Agent.git` (fork)
- `upstream` = `https://github.com/hkjarral/AVA-AI-Voice-Agent-for-Asterisk.git`

Development happens on `voipiran`. Upstream sync: `voipiran/scripts/sync-upstream.sh`
(fetch upstream, merge `upstream/main` into `voipiran`, update local `main` ref;
`--push` pushes `voipiran` and `main` to origin). The server runs a checkout of
`voipiran` and updates with `voipiran/scripts/update-server.sh`.

If a merge with upstream ever conflicts, it can only be caused by an applied
overlay against a file upstream changed; revert customizations first
(`apply-custom.sh --revert`), resolve, then verify `apply-custom.sh --check`.

## Directory map (all inside `voipiran/`)

- `install/install-issabel.sh` - non-interactive entry point installer for
  Issabel. Clones/uses the `voipiran` checkout (default `/opt/voipiran-ava`),
  applies customizations, runs upstream `preflight.sh --apply-fixes --force`,
  ensures compatible Docker Compose/Buildx plugins, configures ARI if needed,
  sets Issabel-specific `.env` values, writes `config/ai-agent.local.yaml`, then
  runs upstream `./install.sh` non-interactively and prints a verification
  summary. Defaults: pipeline `openai_realtime`, local/offline AI off
  (`AVA_LOCAL_AI_SETUP=0`), agent CLI skipped (`AVA_INSTALL_CLI=0`), AVA Bot
  disabled (`AVA_BOT_ENABLED=false`). Opt in with `--local-ai`, `--bot`,
  `--install-cli`, or `--pipeline`. Other flags: `--prepare-only`, `--ui-only`,
  `--skip-ari`, `--skip-preflight`, `--skip-docker`; env overrides include
  `AVA_DEFAULT_PIPELINE`, `AVA_LOCAL_AI_SETUP`, `AVA_INSTALL_CLI`,
  `AVA_COMPOSE_VERSION`, `AVA_BUILDX_VERSION`.
- `install/ensure-docker-build-tools.sh` - checks whether `docker compose build
  --print` and `docker buildx bake --allow/--load` are supported; if not, installs
  official Compose (default `v5.8.1`) and Buildx (default `v0.39.1`) binaries
  into `/usr/local/lib/docker/cli-plugins` (higher precedence than distro rpm
  plugins, no package changes). Needed on Rock/CentOS 8 (Issabel 5).
- `install/issabel-ari-setup.sh` - helper to configure Asterisk ARI
  (http.conf / ari.conf) and dialplan context on Issabel with backups. Dry-run by
  default; `--apply` edits config, reloads Asterisk and optionally updates
  `--env-file` (keeps a mode-600 backup). Installer runs it automatically if ARI
  user is not configured.
- `install/sync-admin-password.sh` - copies the Connect panel admin bcrypt hash
  (`voipiran.users.password` where `user_name='admin'`) into AVA's
  `config/users.json` (with `password_source: voipiran_panel` and
  `must_change_password: false`) and deletes any pending `.first-run-password`.
  Root password for MariaDB is read from `mysqlrootpwd=` in
  `/etc/issabel.conf`. Installer runs it automatically (and warns/falls back to
  AVA's one-time password if the Connect panel database is unavailable).
- `overlay/` - complete replacement files copied over the upstream tree at apply
  time. Paths must be relative to the repo root. Forbidden overlay paths:
  `.git/`, `voipiran/`, `data/`, `secrets/`, `models/`, `.env`,
  `config/ai-agent.local.yaml`.
- `patches/` - `*.patch` files (`git diff` format from repo root) applied in
  lexical order with `git apply`. Do not create delete-file patches; prefer
  overlay for replacements and patches only for small edits. Current patches:
  - `0001-noninteractive-install-defaults-and-no-local-models.patch`: makes
    upstream `install.sh` non-interactive, writes defaults to
    `config/ai-agent.local.yaml`, skips API-key prompts, CLI/model downloads,
    `local_ai_server`, and AVA Bot, and guards `yq`/fstab/login edits.
  - `0002-admin-ui-prebuilt-docker-plugins.patch`: replaces the Go-compiled
    Docker CLI plugins stage in `admin_ui/Dockerfile` with official prebuilt
    Buildx/Compose binaries (avoids blocked Go proxy from Iran and large build
    cache/disk use; versions match upstream pins).
  - `0003-admin-ui-bcrypt-shared-admin-password.patch`: adds `bcrypt` to the
    passlib schemes in `admin_ui/backend/auth.py` (so Laravel `$2y$` hashes
    verify) and makes `ensure_default_user()` skip rotation when the admin
    entry has `password_source: voipiran_panel`. Changing this file requires
    rebuilding the `admin_ui` image.
- `scripts/apply-custom.sh` - applies/reverts overlay + patches to a git
  checkout. State is stored in `<target>/.voipiran-state/` (excluded locally via
  `.git/info/exclude`, never committed). `--revert` restores tracked files with
  `git checkout --` and removes overlay-added files. `--check` verifies patches
  and lists overlay files without changing anything.
- `scripts/sync-upstream.sh` - dev-machine upstream sync (see above).
- `scripts/update-server.sh` - server update from `origin/voipiran`: reverts
  customizations, fast-forwards, re-applies, rebuilds/restarts AVA services.
  Its clean-tree check ignores untracked runtime files (`.env.bak.*`,
  `.preflight-ok`, `data/asterisk_status.json`, `data/knowledge/`).
- `scripts/rebuild-ava.sh` - manual `admin_ui`/`ai_engine` build + recreate.
- `config/` - sanitized examples only (`env.issabel.example`,
  `ai-agent.local.yaml.example`). Never real secrets.
- `docs/` - `issabel-notes.md` (host facts, Issabel specifics, verification
  commands) and `deployment-log.md` (chronological record of installs/changes).
  Update both with evidence after any deployment or investigation.

## How to make a customization

1. Prefer **runtime/config mechanisms** when possible: `.env`,
   `config/ai-agent.local.yaml` (deep-merged over `config/ai-agent.yaml`,
   git-ignored), Admin UI Agents/tools. No code change needed.
2. **Web UI / full-file changes** (branding, Persian/RTL, new components):
   copy the final file to `overlay/<same relative path>`.
   Example: `overlay/admin_ui/frontend/src/components/layout/AppShell.tsx`.
   Frontend changes require rebuilding `admin_ui` (`scripts/rebuild-ava.sh admin_ui`).
   The admin UI is React 19 + Vite + Tailwind v3 (in `admin_ui/frontend`, Node
   22 required to build; the Docker build does this automatically).
3. **Small edits to upstream files**: create a patch in `patches/`:
   - apply overlay-style local edit in a clean checkout, run
     `git diff -- <path> > voipiran/patches/0001-short-name.patch`,
     then `git checkout -- <path>` to restore the working tree.
   - verify with `bash voipiran/scripts/apply-custom.sh --check`.
4. Test apply + revert locally: `apply-custom.sh --target <checkout>`, inspect,
   then `--revert`; commit only the `voipiran/` changes on branch `voipiran`.
5. After changes affecting the server: update `docs/deployment-log.md`.

Never run `apply-custom.sh` and leave the dev working tree modified when
committing; the branch must contain only `voipiran/` additions, with applied
overlays being transient (state dir is ignored). `sync-upstream.sh` auto-reverts
before merging.

## Upstream updater warning

Upstream Admin UI "Updates" / `agent update` checks out upstream tags and can
drop applied overlay/patches or refuse due to local modifications. On our
Issabel deployment, update with `voipiran/scripts/update-server.sh` instead.
Do not bypass upstream update guards or call the in-app updater while
customizations are applied.

## Issabel deployment facts

Verified on the Issabel 5 test host (2026-12-30): Rocky Linux 8.10, Asterisk
18.19.0, host python 3.6.8, SELinux disabled, firewalld not running, Docker CE
26.1.3 installed by preflight. Distro Compose/Buildx were too old, so the
installer upgraded them under `/usr/local/lib/docker/cli-plugins` (Compose
v5.8.1, Buildx v0.39.1). See `docs/issabel-notes.md` for host facts and
verification commands, and `docs/deployment-log.md` for install evidence.

Upstream v8 requires Docker + Compose v2 and Asterisk 18+ with ARI. Issabel 4 is
CentOS 7 (EOL): Docker CE 26.x is the last supported line and host `python3`
must exist (>=3.6 with sqlite3) for upstream install helpers. If preflight
reports missing ARI or old Asterisk, record it and adapt via
`install/issabel-ari-setup.sh`/docs; do not silently patch upstream files.

On the server:
- Admin UI: `http://<host>:3003`; password is the same as the Connect panel
  `admin` user (bcrypt hash copied from `voipiran.users` into
  `config/users.json`; no `.first-run-password`). If the Connect panel is not
  found, AVA falls back to its one-time password in `docker logs admin_ui`.
  Restrict port 3003 via firewall/VPN/reverse proxy or use an SSH tunnel.
- If the Connect panel admin password is changed later, re-run
  `sudo bash voipiran/install/sync-admin-password.sh` to copy the new hash.
- Site config lives in `config/ai-agent.local.yaml` (written by patched
  `install.sh`, deep-merged over `config/ai-agent.yaml`). `.env` is
  `1000:root` mode 640 and contains secrets; `.env.bak.*` must stay mode 600.
- Only `admin_ui` and `ai_engine` run by default; local AI (`local_ai_server`)
  and AVA Bot are not installed unless explicitly opted in.

Useful host checks:
```bash
cat /etc/os-release
asterisk -V
asterisk -rx "module show like res_ari"
asterisk -rx "module show like app_stasis"
asterisk -rx "http show status"
cat /etc/asterisk/http.conf /etc/asterisk/ari.conf
id asterisk
```

## Current status

- Installed successfully and verified on the Issabel 5 test host
  (`192.168.2.101`) on 2026-12-30: `admin_ui` (:3003) and `ai_engine` (:15000)
  healthy, ARI connected, `from-ai-agent` dialplan added, no local AI/Bot
  containers. Admin UI login uses the Connect panel admin password (bcrypt hash
  synced from `voipiran.users`, no one-time password; patch `0003`). See
  `docs/deployment-log.md`.
- Remaining on-host setup: Admin UI first login/provider API key, routing a test
  call to `from-ai-agent`, and restricting port 3003 (firewalld was off).
- Next development step: first web customization via `overlay/` (e.g. Persian
  UI/RTL), then rebuild `admin_ui` with `scripts/rebuild-ava.sh admin_ui`.
