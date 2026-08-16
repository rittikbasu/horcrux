# recovery

this file is the short version. keep raw secrets out of it.

## requirements

- restic installed
- sqlite3 installed for integrity checks
- Cloudflare R2 S3 credentials for the horcrux bucket
- restic repository password from your password manager/offline recovery place

## restore everything into a safe directory

```bash
export AWS_ACCESS_KEY_ID=...
export AWS_SECRET_ACCESS_KEY=...
export AWS_DEFAULT_REGION=auto
export RESTIC_REPOSITORY=s3:https://<account_id>.r2.cloudflarestorage.com/<bucket>/restic
export RESTIC_PASSWORD=...

mkdir -p ~/restore/horcrux
restic snapshots --tag horcrux
restic restore latest --tag horcrux --target ~/restore/horcrux
```

restored files keep their original absolute path underneath the restore target. for example, files from your home directory appear under:

```text
~/restore/horcrux/<your-home-path>/...
```

## critical restore paths

- `<home>/.hermes/skills`
- `<home>/.hermes/memories`
- `<home>/.hermes/config.yaml`
- `<home>/.hermes/cron`
- `<home>/.hermes/scripts`
- staged sqlite DBs under `<home>/.local/state/horcrux/stage/.../hermes-sqlite/`
- the cloned `horcrux` repo path

## sqlite integrity check

```bash
find ~/restore/horcrux -path '*/hermes-sqlite/*.db' -type f -print0 \
  | while IFS= read -r -d '' db; do
      echo "$db"
      sqlite3 "$db" 'PRAGMA integrity_check;'
    done
```

## notes

- live `~/.hermes/*.db` files are intentionally excluded from direct backup.
- use the staged sqlite copies for recovery.
- staged `state.db` may be compact with no FTS objects or a complete full-fallback database. both are valid; `PRAGMA integrity_check` must pass.
- ssh private keys are intentionally not backed up.
- `~/.hermes/.env`, `auth.json`, env variants, credential-ish top-level files, and editor swap files are excluded unless `HORCRUX_INCLUDE_SECRETS=1` was set before backup. swap files stay excluded either way.
