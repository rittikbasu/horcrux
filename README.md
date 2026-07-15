# horcrux

small backups for the important parts of a hermes agent machine.

`horcrux` backs up the assistant state i care about: skills, memories, config, cron jobs, scripts, and sqlite state, without pretending the whole laptop needs to be preserved.

it uses restic for encrypted, deduplicated backups and cloudflare R2 as cheap s3-compatible storage.

## what it does

- encrypts locally before anything touches R2
- backs up selected `~/.hermes` state
- stages live sqlite databases safely with `.backup`
- removes rebuildable full-text search indexes from the staged `state.db`
- skips dependency folders, caches, logs, browser profiles, and build output
- excludes hermes credential files by default
- runs daily through a systemd user timer
- keeps a small retention window: 7 daily, 4 weekly, 3 monthly
- includes a restore test because untested backups are mostly theater

## what gets backed up

- `~/.hermes/skills`
- `~/.hermes/memories`
- `~/.hermes/cron`
- `~/.hermes/scripts`
- `~/.hermes/config.yaml`
- selected routing/session/state files
- staged sqlite copies of:
  - `state.db` without rebuildable FTS indexes; hermes recreates them on first open after restore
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
sudo apt-get install -y restic sqlite3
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

run a restore test:

```bash
scripts/restore-test.sh
```

enable the daily timer:

```bash
make install-systemd-enable
```

## useful commands

```bash
restic snapshots --tag horcrux
restic stats latest --tag horcrux
restic check
systemctl --user status horcrux-backup.timer
journalctl --user -u horcrux-backup.service --since today --no-pager
```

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

for a stronger setup, add immutable storage or a second offline/offsite backup. for v0, i mostly wanted the boring thing that runs every day.

## notes

this repo is intentionally opinionated:

- linux only
- hermes state is expected at `~/.hermes`
- cloudflare R2 is the storage target
- systemd user timers are the scheduler

machine-specific excludes are generated at runtime from `$HOME` and the clone path, so the repo should work from any normal location without editing hardcoded paths.

do not add R2 lifecycle expiration rules to the restic prefix. use `restic forget --prune`; deleting “old” objects behind restic can break current snapshots.
