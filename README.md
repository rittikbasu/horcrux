# horcrux

small backups for the important parts of a hermes agent machine.

`horcrux` backs up the assistant state i care about: skills, memories, config, cron jobs, scripts, and sqlite state, without pretending the whole laptop needs to be preserved.

it uses restic for encrypted, deduplicated backups and cloudflare R2 as cheap s3-compatible storage.

## what it does

- encrypts locally before anything touches R2
- backs up selected `~/.hermes` state
- stages live sqlite databases with a bounded incremental SQLite backup
- removes rebuildable full-text search indexes from recognised `state.db` schemas
- falls back to the full verified database when hermes changes the FTS schema, so an optimisation mismatch cannot stop the backup
- skips dependency folders, caches, logs, browser profiles, and build output
- excludes hermes credential files by default
- retries transient backup failures automatically
- runs daily through a systemd user timer
- checks backup freshness hourly and sends state-change alerts directly to telegram
- restores and verifies the latest snapshot every week
- keeps a small retention window: 3 daily, 3 weekly, 2 monthly
- includes a restore test because untested backups are mostly theater

## what gets backed up

- `~/.hermes/skills`
- `~/.hermes/memories`
- `~/.hermes/cron`
- `~/.hermes/scripts`
- `~/.hermes/config.yaml`
- selected routing/session/state files
- staged sqlite copies of:
  - `state.db` without rebuildable FTS indexes when the schema is recognised; otherwise the complete database is preserved
  - `kanban.db`
  - `verification_evidence.db`
- machine identity/config files:
  - `.gitconfig`
  - selected systemd user units
  - shell config
- this repo, because the backup system itself is recovery-critical
- a machine manifest with package list, hermes version, service list, and git state

## what it skips

- ssh private keys
- full home directory
- full `/etc`
- `node_modules`, venvs, build outputs, caches, logs
- browser profiles/cookies
- hermes's own `state-snapshots` copies, because horcrux already stages the live sqlite databases safely
- stale `recovery-*` and `quarantine-state-db-*` database copies from repair operations
- hermes `.env`, `auth.json`, env variants, credential-ish top-level files, and editor swap files by default

if you want hermes credential files inside the encrypted backup, set:

```bash
HORCRUX_INCLUDE_SECRETS=1
```

i keep this off by default. it is safer to restore the brain first and re-add credentials manually unless you have a good reason.

## setup

clone the repo and install dependencies:

```bash
git clone <repository-url> horcrux
cd horcrux
sudo apt-get update
sudo apt-get install -y curl python3 restic sqlite3
```

create an R2 bucket and scoped s3 credentials in cloudflare. you need:

- R2 endpoint
- bucket name
- access key id
- secret access key

then run:

```bash
scripts/configure-r2.sh
```

the helper creates:

- `~/.config/horcrux/horcrux.env`
- `~/.config/horcrux/restic-password`

save the printed restic password somewhere outside the machine. if the machine dies and the password only lived on the machine, the backup is useless.

initialize the restic repo:

```bash
set -a
source ~/.config/horcrux/horcrux.env
set +a
restic init
```

run the first backup:

```bash
scripts/backup.sh --check
```

inspect the backup set without opening sqlite, creating a staging directory, or
calling restic:

```bash
scripts/backup.sh --dry-run
```

run a persistent restore test:

```bash
scripts/restore-test.sh
```

enable the daily backup, hourly health check, and weekly restore-test timers:

```bash
make install-systemd-enable
```

## useful commands

```bash
restic snapshots --tag horcrux
restic stats latest --tag horcrux
restic check
systemctl --user status horcrux-backup.timer
systemctl --user status horcrux-health.timer
systemctl --user status horcrux-restore-test.timer
journalctl --user -u horcrux-backup.service --since today --no-pager
```

## failure handling

successful restic uploads atomically update `~/.local/state/horcrux/last-success`. the hourly watchdog trusts this marker, not the timer's active state.

the backup service retries failures twice at 15-minute intervals. `RestartMode=direct` prevents intermediate attempts from invoking `OnFailure`; telegram is alerted after the retry limit is exhausted. the hourly watchdog independently catches missing or stale success markers. backup and restore-test incidents have separate state, so one cannot suppress or clear the other.

telegram alerts use the existing `TELEGRAM_BOT_TOKEN` and `TELEGRAM_HOME_CHANNEL` from `~/.hermes/.env`, but call the telegram bot api directly. alert delivery therefore does not depend on the hermes gateway being healthy.

telegram delivery is at-least-once. the notifier makes one post attempt per watchdog run and records delivery only after telegram confirms it. an ambiguous network failure can therefore produce a duplicate alert on the next hourly run, which is preferable to silently losing the incident.

the live state database is copied in bounded page batches. prolonged lock or
io failures abort the snapshot and remove the partial destination; the helper
also supervises the SQLite worker with a wall-clock timeout. FTS removal
and `VACUUM` happen only after the source connection has closed and only on the
detached copy. an unknown FTS schema is degraded rather than fatal: horcrux
uploads the complete integrity-checked `state.db` and warns on telegram that
storage use may be higher. no unknown schema objects are deleted.

recognised FTS compaction reduces the detached SQLite file when the indexes are
large, but it is not a promise that every source becomes smaller. unknown or
changed schemas intentionally keep the full database. restic's remote byte
delta also depends on deduplication, compression, encryption, repository
history, and the data itself, so horcrux cannot guarantee a fixed R2 size.

the weekly restore timer verifies required files, sqlite integrity, the stable
core schema needed to read sessions and messages, and the recovery-critical
`session_model_usage` and `gateway_routing` tables. a missing restore marker
alerts rather than being treated as healthy. restore recovery requires a newer
successful restore marker; a successful backup cannot clear a restore-test
incident.

## security model

R2 stores encrypted restic objects. cloudflare can see object sizes, counts, timing, and repo layout, but not the backup contents.

this protects against:

- losing the machine
- accidental deletion/corruption
- R2 bucket exposure without the restic password
- needing to rebuild a hermes setup from memory

this does not protect against:

- malware running as your user
- a fully compromised machine
- an attacker who gets both the R2 credentials and the restic password
- malicious deletion if your R2 credentials can delete objects

no backup is literally immune to every failure. immutable storage or a second offline/offsite copy would protect against compromised credentials and malicious deletion. horcrux currently focuses on continuing safely through local schema drift, detecting stale backups, verifying restores, and making silent failure difficult.

monitoring intentionally runs on the backed-up host. a total host power or network outage cannot send telegram until the host returns; this boundary is accepted because hermes is unavailable during the same outage.

## notes

this repo is intentionally opinionated:

- linux only
- hermes state is expected at `~/.hermes`
- cloudflare R2 is the storage target
- systemd user timers are the scheduler

machine-specific excludes are generated at runtime from `$HOME` and the clone path, so the repo should work from any normal location without editing hardcoded paths.

do not add R2 lifecycle expiration rules to the restic prefix. use `restic forget --prune`; deleting “old” objects behind restic can break current snapshots.
