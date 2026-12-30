# Issabel notes and verification checklist

Status: verified on Issabel 5 test host (Rocky Linux 8.10) on 2026-12-30; see
`deployment-log.md` for commands and redacted results.

## Verified host facts (test host)

- OS: Rocky Linux 8.10 (x86_64), 2 vCPU, 5.7 GiB RAM; SELinux disabled;
  firewalld not running.
- Asterisk 18.19.0 with ARI/Stasis available; HTTP/ARI was not enabled by
  default, `issabel-ari-setup.sh --apply` enabled it on `127.0.0.1:8088` and
  added the `[from-ai-agent]` context.
- Host python 3.6.8.
- Docker CE 26.1.3 installed by upstream preflight from the Rocky 8 repo.
- Distro Docker Compose 2.27 / Buildx 0.14 are too old for upstream build
  policy (`compose build --print`, `buildx bake --allow/--load`). Our
  `ensure-docker-build-tools.sh` installs official Compose v5.8.1 and Buildx
  v0.39.1 into `/usr/local/lib/docker/cli-plugins` (no rpm changes; override
  with `AVA_COMPOSE_VERSION`/`AVA_BUILDX_VERSION`).
- `admin_ui` image build originally compiled Docker plugins from Go; from Iran
  `proxy.golang.org` redirects to `storage.googleapis.com` (403) and module
  downloads are large. Patch `0002` uses prebuilt official plugin binaries in
  the `admin_ui` Dockerfile builder stage.
- Disk space is tight on the test host (~28G root shared with other services).
  Prune Docker build cache after builds if needed and do not install local AI
  models/`local_ai_server` there unless planned.

## Verification commands

```bash
cat /etc/os-release
cat /etc/issabel.conf 2>/dev/null || ls /etc/issabel 2>/dev/null
asterisk -V
asterisk -rx "module show like res_ari"
asterisk -rx "module show like app_stasis"
asterisk -rx "http show status"
asterisk -rx "dialplan show from-ai-agent"
ls -l /etc/asterisk/http.conf /etc/asterisk/ari.conf
id asterisk
python3 --version 2>&1 || echo "no python3"
docker --version
docker compose version
docker buildx version
ss -lntp | grep -E ':3003|:15000|:8088'
docker compose -p asterisk-ai-voice-agent ps
curl -sS http://127.0.0.1:3003/health
curl -sS http://127.0.0.1:15000/health
```

## Known differences from the upstream FreePBX 17 target

- Issabel 5 runs on Rocky Linux 8; Issabel 4 is CentOS 7 (EOL). Upstream v8
  targets maintained hosts and Asterisk 18+.
- Issabel's Asterisk has ARI modules but HTTP/ARI is not enabled by default and
  there is no FreePBX "Asterisk REST Interface Users" module. Use
  `voipiran/install/issabel-ari-setup.sh` (dry-run first, then `--apply`),
  which backs up config files before editing: `/etc/asterisk/http.conf`,
  `/etc/asterisk/ari.conf`, `/etc/asterisk/extensions_custom.conf`
  (backups under `/root/ava-ari-backup-<timestamp>` root-only).
- Routing a call: in Issabel GUI use an Inbound Route / Custom Destination to
  `from-ai-agent,s,1` (or test with `channel originate Local/s@from-ai-agent`).
  Verify the AMI/ARI/Stasis app name matches `ai-agent.yaml` (`stasis_app`).
- Admin UI listens on `:3003` (all interfaces by default) and `:15000` (AI
  engine). Restrict `:3003` via firewall/VPN/reverse proxy or SSH tunnel
  (`ssh -L 3003:127.0.0.1:3003 root@host`). On the test host firewalld was not
  running.
- Admin password: `sync-admin-password.sh` copies the Laravel bcrypt hash of
  the Connect panel `admin` user (`voipiran.users`, DB root password read from
  `mysqlrootpwd=` in `/etc/issabel.conf`) into `config/users.json` with
  `password_source: voipiran_panel`, `must_change_password: false`. Patch
  `0003` lets AVA verify bcrypt hashes. No `.first-run-password` is created;
  after changing the panel admin password, re-run the helper.
- Secrets: `config/users.json` and any fallback `.first-run-password` are mode
  600 owned by UID 1000; `.env` is `1000:root` 640; `.env.bak.*` backups should
  be mode 600.
- Runtime files left untracked by install/preflight (`.env.bak.*`,
  `.preflight-ok`, `data/asterisk_status.json`, `data/knowledge/`) are expected
  and ignored by `update-server.sh`; do not commit them.

## Media path

Upstream mounts `./asterisk_media` into containers and links/bind-mounts it to
`/var/lib/asterisk/sounds/ai-generated` for Asterisk playback. Our installer
uses `/opt/voipiran-ava` (traversable by the `asterisk` user), so a symlink is
usually possible; verify with `ls -la /var/lib/asterisk/sounds/ai-generated`.

## Open questions for the next test call

- Whether Issabel uses `chan_sip` or `pjsip` for the test extension (upstream
  supports AudioSocket/ExternalMedia; pick transport in the Setup Wizard).
- Whether the test host can reach the chosen cloud provider (e.g. OpenAI) or
  needs a proxy; `ai_engine` reports `degraded` until a provider key is set.
- Confirm `asterisk_media` mount/playback on a real call.
