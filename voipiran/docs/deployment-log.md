# Deployment log

Record every install, update and significant investigation here (newest
entries at the top). Include host, OS, branch/commit, commands, results and
redacted evidence. Never include passwords, API keys or caller data.

## 2026-12-30 - Structure created (not deployed yet)

- Created branch `voipiran` on top of upstream `main` (`56dadea0`, AVA v8.0.5
  preparation state) with all customizations confined to `voipiran/`.
- Added Issabel installer, ARI setup helper, overlay/patch apply/revert tooling,
  upstream sync script, server update/rebuild scripts, sanitized config examples.
- No Issabel installation has been performed yet; next step is to run
  `voipiran/install/install-issabel.sh` on the target Issabel host and append
  results here.
