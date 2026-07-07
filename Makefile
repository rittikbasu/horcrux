.PHONY: test dry-run install-systemd install-systemd-enable deps

test:
	bash -n scripts/*.sh
	@if command -v shellcheck >/dev/null 2>&1; then shellcheck scripts/*.sh; else echo "shellcheck not installed; skipped"; fi
	@tmp="$$(mktemp -d)"; \
	  cleanup() { rm -rf "$$tmp"; }; trap cleanup EXIT; \
	  cp -a . "$$tmp/horcrux clone & percent%"; \
	  cd "$$tmp/horcrux clone & percent%"; \
	  HORCRUX_SYSTEMD_DIR="$$tmp/systemd-user" scripts/install-systemd-user.sh >/dev/null; \
	  systemd-analyze --user verify "$$tmp/systemd-user/horcrux-backup.service" "$$tmp/systemd-user/horcrux-backup.timer" >/dev/null

dry-run:
	scripts/backup.sh --dry-run

install-systemd:
	scripts/install-systemd-user.sh

install-systemd-enable:
	scripts/install-systemd-user.sh --enable

deps:
	sudo apt-get update
	sudo apt-get install -y restic sqlite3
