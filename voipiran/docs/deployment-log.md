# Deployment log

Record every install, update and significant investigation here (newest
entries at the top). Include host, OS, branch/commit, commands, results and
redacted evidence. Never include passwords, API keys or caller data.

## 2026-12-30 - Admin password shared with Connect panel (no one-time password)

- Added patch `0003-admin-ui-bcrypt-shared-admin-password.patch`: `admin_ui`
  `auth.py` now accepts `bcrypt` hashes (verified passlib 1.9.6 + bcrypt 5.1.0
  accepts Laravel `$2y$` hashes) and skips one-time password rotation when the
  admin entry has `password_source: voipiran_panel`.
- Added `voipiran/install/sync-admin-password.sh`: reads `mysqlrootpwd` from
  `/etc/issabel.conf`, copies `voipiran.users.password` for `user_name='admin'`
  into `config/users.json` (mode 600, owner preserved), sets
  `must_change_password: false`, removes `.first-run-password`, and validates
  the hash is 60-char bcrypt. Never prints the hash.
- `install-issabel.sh` runs the sync automatically before building/starting
  services; if the Connect panel DB/hash is missing it warns and falls back to
  AVA's one-time password. Updated upstream install messages to describe the
  shared password.
- Deployed on the test host at `0883c956`: ran the sync helper (hash matches
  `voipiran.users`), rebuilt `admin_ui` (rebuild-ava), no one-time password in
  container logs, `.first-run-password` absent.
- Verified bcrypt login end-to-end on the rebuilt container with a temporary
  synthetic user (correct password -> HTTP 200, token_type bearer,
  `must_change_password: false`; wrong password -> HTTP 401), then restored
  `config/users.json` (admin hash still matches panel DB, mode 600).
- Fixed `update-server.sh` rebuild detection: hashes were absolute paths so
  paths never matched `admin_ui/*`; now relative. Server updated to `ecbe0189`
  via `update-server.sh` with no unnecessary rebuild and health still 200.
- Note: changing the password only in AVA does not update the Connect panel;
  changing the panel admin password requires re-running
  `bash voipiran/install/sync-admin-password.sh` on the host.

## 2026-12-30 - First successful install on Issabel 5 test host

Target: test Issabel host `192.168.2.101` (Rocky Linux 8.10, x86_64, 2 vCPU,
5.7 GiB RAM, Asterisk 18.19.0, host python 3.6.8, SELinux disabled, firewalld
not running). Install path `/opt/voipiran-ava`, branch `voipiran`.

Commits deployed:
- `598449fe` noninteractive upstream install patch (no local/offline models,
  writes `config/ai-agent.local.yaml`, skips prompts/CLI/AVA Bot).
- `fa537d67` Compose/Buildx plugin upgrader for Rock/CentOS 8 + `.env` helper
  fixes + local config ownership.
- `ed588c4b` idempotent `.env` upsert (dedupe), preflight only re-run on failure
  or plugin change.
- `c1ead0ef` `patches/0002-admin-ui-prebuilt-docker-plugins.patch`: use
  prebuilt official buildx v0.39.1 / compose v5.8.1 binaries in the
  `admin_ui` image builder stage.

Findings and fixes during the test:
- Preflight installed Docker CE 26.1.3 (Rocky 8 repo works).
- Rocky 8 rpm Compose 2.27 / Buildx 0.14 fail upstream `compose build --print`
  and `buildx bake --allow/--load` policy checks. `ensure-docker-build-tools.sh`
  installed Compose v5.8.1 and Buildx v0.39.1 under
  `/usr/local/lib/docker/cli-plugins` (takes precedence over rpm path).
- First `admin_ui` build failed in the `docker-plugins` Go stage:
  `proxy.golang.org` redirects to `storage.googleapis.com` which returns 403
  from this network; module downloads also consumed several GB of a small
  root disk. Switched the builder stage to download official prebuilt plugins
  instead (patch `0002`), which completed on the next run.
- Disk is tight on this host (~28G root shared with OpDesk and
  voipiran-voice-ai). Docker builder cache was pruned between attempts. Avoid
  building `local_ai_server`/`ava_bot` here.
- ARI setup created `/etc/asterisk/ari.conf` user `ava`, enabled HTTP/ARI on
  `127.0.0.1:8088`, added `[from-ai-agent]` in `extensions_custom.conf`,
  reloaded Asterisk, and stored backups in `/root/ava-ari-backup-20261230_170141`
  (root-only). `.env` and `.env.bak.*` contain secrets: `.env` is
  `1000:root` mode 640, backups were hardened to 600.

Verification (redacted):
- `docker compose -p asterisk-ai-voice-agent ps`: `admin_ui` and `ai_engine`
  running; no `local_ai_server` or `ava_bot` containers/images built.
- `:3003/health` -> HTTP 200 `{"status":"healthy"}`, `/` -> HTTP 200 (Admin UI).
- `:15000/health` -> HTTP 200, `ari_connected: true`, status `degraded` until a
  provider API key is configured in Admin UI.
- `config/ai-agent.local.yaml`: `default_provider: openai_realtime`,
  `providers.local.enabled: false`, `providers.openai_realtime.enabled: true`
  (owner `1000:asterisk-gid`, mode 640).
- One-time admin password generated in `config/.first-run-password` (mode 600,
  owner spamfilter); password value not recorded here.
- Dialplan context `from-ai-agent` present in Asterisk (`dialplan show from-ai-agent`).
- `:3003` listens on `0.0.0.0`; firewalld is not running on this test host, so
  access must be restricted via firewall/VPN/reverse proxy or SSH tunnel
  (`ssh -L 3003:127.0.0.1:3003 root@192.168.2.101`).
- Runtime files left untracked in the checkout (`.env.bak.*`, `.preflight-ok`,
  `data/asterisk_status.json`, `data/knowledge/`); `update-server.sh` now checks
  only tracked changes so these do not block updates.

Next steps on host: sign in to Admin UI with the one-time password and change
it, add provider API key(s) in Setup Wizard/provider settings, route a test
call to `from-ai-agent`, restrict port 3003.

## 2026-12-30 - Structure created (not deployed yet)

- Created branch `voipiran` on top of upstream `main` (`56dadea0`, AVA v8.0.5
  preparation state) with all customizations confined to `voipiran/`.
- Added Issabel installer, ARI setup helper, overlay/patch apply/revert tooling,
  upstream sync script, server update/rebuild scripts, sanitized config examples.
- No Issabel installation has been performed yet; next step is to run
  `voipiran/install/install-issabel.sh` on the target Issabel host and append
  results here.
