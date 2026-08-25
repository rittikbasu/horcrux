.PHONY: test dry-run install-systemd install-systemd-enable deps

test:
	bash -n scripts/*.sh tests/*.sh
	python3 -m py_compile scripts/backup-sqlite.py scripts/fts-schema-fingerprints.py
	rm -rf scripts/__pycache__
	bash tests/test-prepare-state-db.sh
	bash tests/test-prepare-state-db-current-fts.sh
	bash tests/test-backup-sqlite.sh
	bash tests/test-dry-run.sh
	bash tests/test-backup-state-db.sh
	bash tests/test-backup-excludes.sh
	bash tests/test-backup-schema-drift.sh
	bash tests/test-backup-failure.sh
	bash tests/test-notify-telegram.sh
	bash tests/test-health-check.sh
	bash tests/test-health-check-service-isolation.sh
	bash tests/test-health-check-missing-restore.sh
	bash tests/test-systemd-units.sh
	bash tests/test-systemd-retry-alert.sh
	bash tests/test-restore-ephemeral.sh
	bash tests/test-restore-env-permissions.sh
	bash tests/test-restore-requires-state-db.sh
	@if command -v shellcheck >/dev/null 2>&1; then shellcheck scripts/*.sh tests/*.sh; else echo "shellcheck not installed; skipped"; fi
	@set -e; tmp="$$(mktemp -d)"; \
	  cleanup() { rm -rf "$$tmp"; }; trap cleanup EXIT; \
	  cp -a . "$$tmp/horcrux clone & percent%"; \
	  cd "$$tmp/horcrux clone & percent%"; \
	  mkdir -p "$$tmp/home/.hermes" "$$tmp/bin"; \
	  printf '#!/usr/bin/env bash\nexit 0\n' > "$$tmp/bin/systemctl"; chmod 0755 "$$tmp/bin/systemctl"; \
	  sqlite3 "$$tmp/home/.hermes/state.db" "CREATE TABLE sessions(id TEXT PRIMARY KEY); CREATE TABLE messages(id INTEGER PRIMARY KEY, content TEXT);"; \
	  HOME="$$tmp/home" HORCRUX_CACHE_DIR="$$tmp/horcrux-state" scripts/backup.sh --dry-run >/dev/null; \
	  grep -Fx "$$tmp/home/.hermes/state-snapshots" "$$tmp/horcrux-state/runtime-excludes.txt" >/dev/null; \
	  PATH="$$tmp/bin:$$PATH" HORCRUX_SYSTEMD_DIR="$$tmp/systemd-user" scripts/install-systemd-user.sh >/dev/null; \
	  systemd-analyze verify "$$tmp/systemd-user/horcrux-backup.service" "$$tmp/systemd-user/horcrux-backup.timer" >/dev/null

dry-run:
	scripts/backup.sh --dry-run

install-systemd:
	scripts/install-systemd-user.sh

install-systemd-enable:
	scripts/install-systemd-user.sh --enable

deps:
	sudo apt-get update
	sudo apt-get install -y curl python3 restic sqlite3
