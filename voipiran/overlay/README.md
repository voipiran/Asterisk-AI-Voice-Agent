# overlay/

Files in this directory replace/add files in the upstream checkout, keeping
their relative path from the repository root.

Example:
```
overlay/
└── admin_ui/
    └── frontend/
        └── src/
            └── components/
                └── layout/
                    └── AppShell.tsx
```
applies to `admin_ui/frontend/src/components/layout/AppShell.tsx` in the
deployment checkout when `scripts/apply-custom.sh` runs.

Rules:
- Do not put secrets, `.env`, `config/ai-agent.local.yaml`, `data/`, `secrets/`,
  `models/`, or `voipiran/` here (the apply script rejects these paths).
- `README.md` and `.gitkeep` are ignored when copying.
- Keep changes merge-friendly: the smaller the replaced file set, the safer
  upstream updates are. For tiny edits prefer `patches/`.
- Revert/remove an overlay file by deleting it from this directory and
  reverting the deployed checkout (`apply-custom.sh --revert` on server, then
  re-apply; or `update-server.sh` / `rebuild-ava.sh`).
- Web changes under `admin_ui/` require rebuilding the `admin_ui` image
  (`scripts/rebuild-ava.sh admin_ui`).
