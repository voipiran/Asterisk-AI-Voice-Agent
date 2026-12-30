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

- `install/install-issabel.sh` - entry point installer for Issabel. Clones the
  `voipiran` branch checkout (default `/opt/voipiran-ava`), applies customizations,
  runs upstream `preflight.sh --apply-fixes --force`, sets Issabel-specific `.env`
  values, then runs upstream `./install.sh --ui`.
- `install/issabel-ari-setup.sh` - optional helper to configure Asterisk ARI
  (http.conf / ari.conf) and dialplan context on Issabel with backups. Dry-run by
  default; `--apply` edits config and reloads Asterisk.
- `overlay/` - complete replacement files copied over the upstream tree at apply
  time. Paths must be relative to the repo root. Forbidden overlay paths:
  `.git/`, `voipiran/`, `data/`, `secrets/`, `models/`, `.env`,
  `config/ai-agent.local.yaml`.
- `patches/` - `*.patch` files (`git diff` format from repo root) applied in
  lexical order with `git apply`. Do not create delete-file patches; prefer
  overlay for replacements and patches only for small edits.
- `scripts/apply-custom.sh` - applies/reverts overlay + patches to a git
  checkout. State is stored in `<target>/.voipiran-state/` (excluded locally via
  `.git/info/exclude`, never committed). `--revert` restores tracked files with
  `git checkout --` and removes overlay-added files. `--check` verifies patches
  and lists overlay files without changing anything.
- `scripts/sync-upstream.sh` - dev-machine upstream sync (see above).
- `scripts/update-server.sh` - server update from `origin/voipiran`: reverts
  customizations, fast-forwards, re-applies, rebuilds/restarts AVA services.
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

## Issabel deployment facts (verify on the actual host)

The target is an Issabel PBX (CentOS/Rocky based; run `cat /etc/os-release`,
`issabel-config`/version files, `asterisk -V` on the host and record results in
`docs/issabel-notes.md`). Upstream v8 requires Docker + Compose v2 and Asterisk
18+ with ARI. Issabel 4 is CentOS 7 (EOL): Docker CE 26.x is the last supported
line and host `python3` must exist (>=3.6 with sqlite3) for upstream install
helpers. If preflight reports missing ARI or old Asterisk, record it and adapt
via `install/issabel-ari-setup.sh`/docs; do not silently patch upstream files.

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

- Structure created (branch `voipiran`): installer, overlay/patch tooling,
  server update/rebuild scripts, docs, sanitized config examples.
- Not yet installed/tested on an Issabel host. Next step: run
  `install-issabel.sh` on the target Issabel, test Admin UI, configure ARI and
  dialplan (see `docs/deployment-log.md`), then make first web customization
  through `overlay/`.
