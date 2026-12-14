NAME    = uos-test
# Docker needs root unless you are in the docker group: sudo then asks for your password. Only docker
# runs as root; make, mkdir and jq stay yours.
DOCKER  = $(shell docker info > /dev/null 2>&1 && echo docker || echo sudo docker)
COMPOSE = compose -p $(NAME) -f docker-compose.yaml -f docker-compose.test.yaml
VOLUMES = persistent var-log data srv var-lib-unifi var-lib-mongodb etc-rabbitmq-ssl
# The last 5.x release, which make test-migration upgrades from
V5_IMAGE = ghcr.io/mordillosan/unifi-os-server:v5.1.42-8
# Last healthcheck result: a summary line, then the check's own [  OK  ] / [FAILED] line per item, in
# color. Lines end in CR LF: sudo keeps the terminal in raw mode while docker logs runs.
export HEALTH_JQ = .[0].State.Health | [(if .Status == "healthy" then "[  OK  ]" else "[FAILED]" end) + " healthcheck: " + .Status] + (.Log[-1].Output | rtrimstr("\n") | split("\n")) | map(sub("^\\[  OK  \\]"; "[\u001b[32m  OK  \u001b[0m]") | sub("^\\[FAILED\\]"; "[\u001b[31mFAILED\u001b[0m]")) | join("\r\n") + "\r"

.PHONY: help lint test test-migration clean distclean sync-upstream

help: ## List the targets
	@awk -F ':.*## ' '/^[a-z-]+:.*## / {printf "  %-14s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

# uos-entrypoint.sh is upstream's file, kept as they ship it: shellcheck it, but don't reformat it.
lint: ## Lint the scripts and validate the compose config
	shellcheck -S warning uos-entrypoint.sh uos-patch-ui.sh uos-fork-entrypoint.sh uos-healthcheck.sh uos-journal-pump.sh uos-failure-dump.sh uos-collation-refresh.sh
	shfmt -d uos-fork-entrypoint.sh uos-healthcheck.sh uos-journal-pump.sh uos-failure-dump.sh uos-collation-refresh.sh
	python3 -c "compile(open('uos-console-journal.py').read(), 'uos-console-journal.py', 'exec')"
	docker $(COMPOSE) config -q

# Build, boot on ./.test-data (created as your user, so the ownership fix has work to do) and follow
# docker logs until Ctrl+C. The healthcheck result is printed into the stream once it settles.
# The containers keep running afterwards: make clean stops them.
# shortcut: a build longer than sudo's password cache (15 min) makes the watcher and docker logs ask
# for the password at once, run make test again if that happens.
test: ## Build, boot on ./.test-data and follow the logs until Ctrl+C
	mkdir -p $(addprefix .test-data/,$(VOLUMES))
	$(DOCKER) $(COMPOSE) up -d --build
	@echo "--- docker logs, live; healthcheck result follows once it settles (start-period is 5m); Ctrl+C to stop ---"
	@( for i in $$(seq 1 120); do \
		[ "$$($(DOCKER) inspect -f '{{.State.Health.Status}}' $(NAME))" = starting ] || break; \
		sleep 5; \
	done; $(DOCKER) inspect $(NAME) | jq -r "$$HEALTH_JQ" ) & watch=$$!; \
	trap 'kill $$watch 2>/dev/null' EXIT INT TERM; \
	$(DOCKER) logs -f $(NAME)

# The v5 to v6 upgrade: wipe ./.test-data, boot the last 5.x release on it until its boot has finished,
# check that it left Network data in the old place, then make test on that data. The log of the
# second boot must show "UniFi Network data moved!" and "Migrated to Debian 13!" before systemd starts.
test-migration: distclean ## Wipe ./.test-data, boot v5 on it, then make test on that data
	mkdir -p $(addprefix .test-data/,$(VOLUMES))
	$(DOCKER) pull $(V5_IMAGE)
	$(DOCKER) tag $(V5_IMAGE) unifi-os-server:test
	$(DOCKER) $(COMPOSE) up -d --no-build
	@echo "--- waiting for the v5 boot to finish (up to 10 minutes) ---"
	@for i in $$(seq 1 120); do \
		$(DOCKER) exec $(NAME) systemctl is-active --quiet sysready.target 2> /dev/null && break; \
		sleep 5; \
	done; \
	[ -d .test-data/var-lib-unifi/db ] || { echo "v5 left no Network data in .test-data/var-lib-unifi, nothing to migrate" >&2; exit 1; }
	$(DOCKER) $(COMPOSE) down
	$(MAKE) test

# Remove the test container and its network. distclean also wipes ./.test-data, whose files are
# root-owned, so the rm runs in a container.
clean: ## Remove the test container and its network
	$(DOCKER) $(COMPOSE) down

distclean: clean ## clean, then wipe ./.test-data
	$(DOCKER) run --rm -v $(CURDIR)/.test-data:/mnt busybox rm -rf $(addprefix /mnt/,$(VOLUMES))

# Merge lemker/unifi-os-server at REF (a release tag or main) without committing, then drop what this
# fork does not carry: upstream's workflows and Renovate config (this repo has its own CI and
# Dependabot), the Home Assistant app and the Kubernetes manifests. Expect conflicts in the
# Dockerfile FROM line, README.md and docker-compose.yaml: keep this fork's side, take upstream's
# changes that apply. Check with make lint and make test, then commit.
UPSTREAM      = https://github.com/lemker/unifi-os-server
UPSTREAM_DROP = .github/workflows/*.yaml renovate.json repository.yaml ha-app kubernetes

sync-upstream: ## Merge lemker upstream at REF=<tag or branch>, without committing
	$(if $(REF),,$(error usage: make sync-upstream REF=<upstream tag or branch>))
	git fetch $(UPSTREAM) $(REF)
# no-renames: otherwise git pairs upstream's .yaml workflows with this repo's .yml ones and edits them
	-git merge --no-commit --no-ff -X no-renames FETCH_HEAD
	git rm -rqf --ignore-unmatch -- $(UPSTREAM_DROP)
	git status --short
