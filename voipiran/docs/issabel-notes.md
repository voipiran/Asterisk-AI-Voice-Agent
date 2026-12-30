# Issabel notes and verification checklist

Status: not yet verified on an Issabel host (2026-12-30).

## Assumptions to verify on the target host

Run these on the Issabel server before/after install and record the output
(redact secrets) in `deployment-log.md`:

```bash
cat /etc/os-release
cat /etc/issabel.conf 2>/dev/null || ls /etc/issabel 2>/dev/null
asterisk -V
asterisk -rx "module show like res_ari"
asterisk -rx "module show like app_stasis"
asterisk -rx "http show status"
ls -l /etc/asterisk/http.conf /etc/asterisk/ari.conf
id asterisk
python3 --version 2>&1 || echo "no python3"
docker --version 2>&1 || echo "no docker"
docker compose version 2>&1 || echo "no compose v2"
ss -lntp | grep -E ':3003|:8088' || true
```

## Known differences from the upstream FreePBX 17 target

- Issabel 4 is based on CentOS 7 (EOL). Upstream v8 targets maintained hosts
  and Asterisk 18+; it may work on CentOS 7 with Docker CE 26.x but is not
  upstream-certified (see upstream `docs/SUPPORTED_PLATFORMS.md`). If the host
  runs Issabel 5 (newer base), record its actual OS.
- Upstream preflight's `install_docker_rhel` uses the Docker CE CentOS 7 repo
  for CentOS 7 (also `--force` downgrades unsupported-OS errors to warnings).
  EOL CentOS 7 yum repos may need mirrors fixed before packages install.
- Issabel's Asterisk usually has `res_ari` modules available but HTTP/ARI is
  not enabled by default and there is no FreePBX "Asterisk REST Interface
  Users" module. Use `voipiran/install/issabel-ari-setup.sh` (dry-run first,
  then `--apply`), which backs up config files before editing:
  `/etc/asterisk/http.conf`, `/etc/asterisk/ari.conf`,
  `/etc/asterisk/extensions_custom.conf`.
- Routing a call: in Issabel GUI use an Inbound Route / Custom Destination to
  `from-ai-agent,s,1` (or test with `channel originate Local/s@from-ai-agent`).
  Verify the AMI/ARI/Stasis app name matches `ai-agent.yaml` (`stasis_app`).
- Firewall: Admin UI listens on `:3003` and Asterisk HTTP/ARI on `:8088` on
  loopback. Restrict `:3003` to trusted IPs or use SSH tunnel
  (`ssh -L 3003:127.0.0.1:3003 root@host`).
- Host python3 must be >= 3.6 with sqlite3 (upstream UI bootstrap uses it).
  Upstream notes CentOS 7 Python cannot do online SQLite backup, so avoid the
  in-app updater; our `update-server.sh` is the update path.

## Media path

Upstream mounts `./asterisk_media` into containers and links/bind-mounts it to
`/var/lib/asterisk/sounds/ai-generated` for Asterisk playback. Our installer
uses `/opt/voipiran-ava` (traversable by the `asterisk` user), so a symlink is
usually possible; verify with `ls -la /var/lib/asterisk/sounds/ai-generated`.

## Open questions for the first install

- Exact Issabel/Asterisk versions and loaded modules.
- Whether Issabel uses `chan_sip` or `pjsip` for the test extension (upstream
  supports AudioSocket/ExternalMedia; pick transport in the Setup Wizard).
- Whether outbound internet access from the server can pull Docker Hub/apt/
  npm images needed for the Admin UI build; if not, plan an offline image
  transfer (`docker save`/`load`) and prebuilt admin_ui image.
