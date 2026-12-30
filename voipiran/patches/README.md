# patches/

Small text patches against upstream files, created from a clean checkout with:

```bash
# 1. edit the upstream file locally (temporary, do not commit)
# 2. export diff relative to repo root
git diff -- path/to/upstream/file > voipiran/patches/0001-short-description.patch
# 3. restore the working tree
git checkout -- path/to/upstream/file
```

Rules:
- Files are applied in lexical order with `git apply` (LF line endings).
- Keep each patch focused; do not create file-deletion patches (use overlay for
  full-file replacement).
- Test with `bash voipiran/scripts/apply-custom.sh --check`, then apply/revert.
- A patch that touches a file also replaced by an overlay is applied first and
  then overwritten by the overlay; avoid overlapping both.
- After upstream updates, re-run `--check`; if a patch fails, rebase the patch
  against the new upstream file.
