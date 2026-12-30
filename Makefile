################################################################################
# Enhanced Log Collector - Makefile
#
# Two-repository workflow:
#   dev     (private)  every branch and tag; day-to-day work
#   public  (open)     ONLY main and v* release tags
#
# Quick start:   make help
################################################################################

SHELL := /bin/bash

.PHONY: help install uninstall upgrade \
        test test-basic test-rotation test-compression test-formats test-security test-concurrency test-cli \
        lint secrets-check validate dev-setup clean package \
        health-check analyze-logs cleanup-logs migrate show-config show-version check-deps \
        status setup-remotes install-hooks dev-backup feature push-feature squash bump \
        release-check release verify-public delete-public-branch

# Variables
VERSION      := $(shell cat VERSION 2>/dev/null)
SCRIPT       := bin/logCollector-V4.sh
PREFIX       := /opt/scripts
CONFIG_DIR   := /etc
LOG_DIR      := /var/log
INSTALL_USER := root
INSTALL_GROUP := root

# Git workflow
PUBLIC_REMOTE ?= public
DEV_REMOTE    ?= dev
MAIN_BRANCH   ?= main
DEV_URL       ?=
YES           ?= 0
# Extra text that must never reach the public repo (regex), e.g. EXTRA='acme\.com|10\.20\.'
EXTRA         ?=

# Colors
GREEN  := \033[0;32m
YELLOW := \033[0;33m
RED    := \033[0;31m
NC     := \033[0m

# $(call confirm,question)  - asks y/N unless YES=1
define confirm
	@if [ "$(YES)" != "1" ]; then \
		read -r -p "$(1) [y/N] " ans; \
		[ "$$ans" = "y" ] || { echo "Aborted."; exit 1; }; \
	fi
endef

.DEFAULT_GOAL := help

##@ General

help: ## Show this help message
	@printf "$(GREEN)Enhanced Log Collector v$(VERSION)$(NC)\n"
	@awk 'BEGIN {FS = ":.*## "} \
		/^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) } \
		/^[a-zA-Z0-9_-]+:.*## / { printf "  \033[0;32m%-20s\033[0m %s\n", $$1, $$2 }' $(MAKEFILE_LIST)
	@echo ""

show-version: ## Display version information
	@echo "Enhanced Log Collector v$(VERSION)"

check-deps: ## Check for required dependencies
	@echo -e "$(GREEN)Checking dependencies...$(NC)"
	@command -v bash >/dev/null 2>&1 || echo -e "$(RED)✗ bash not found$(NC)"
	@command -v gzip >/dev/null 2>&1 || echo -e "$(RED)✗ gzip not found$(NC)"
	@command -v flock >/dev/null 2>&1 || echo -e "$(YELLOW)⚠ flock not found (concurrent writers will not be serialised)$(NC)"
	@command -v logger >/dev/null 2>&1 || echo -e "$(YELLOW)⚠ logger not found (syslog will be disabled)$(NC)"
	@command -v sendmail >/dev/null 2>&1 || command -v mail >/dev/null 2>&1 || echo -e "$(YELLOW)⚠ sendmail/mail not found (email alerts will be disabled)$(NC)"
	@command -v shellcheck >/dev/null 2>&1 || echo -e "$(YELLOW)⚠ shellcheck not found (make lint will skip it)$(NC)"
	@bash -c '(( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 2) ))' \
		|| echo -e "$(RED)✗ Bash 4.2+ required (found $$BASH_VERSION)$(NC)"
	@echo -e "$(GREEN)✓ Dependency check complete$(NC)"

##@ Install and operate

install: validate ## Install the log collector system
	@echo -e "$(GREEN)Installing Enhanced Log Collector v$(VERSION)...$(NC)"
	@chmod +x scripts/install.sh
	@sudo scripts/install.sh
	@echo -e "$(GREEN)✓ Installation complete$(NC)"

uninstall: ## Uninstall the log collector system
	@echo -e "$(YELLOW)Uninstalling Enhanced Log Collector...$(NC)"
	@chmod +x scripts/uninstall.sh
	@sudo scripts/uninstall.sh
	@echo -e "$(GREEN)✓ Uninstall complete$(NC)"

upgrade: ## Upgrade from previous version
	@echo -e "$(GREEN)Upgrading Enhanced Log Collector to v$(VERSION)...$(NC)"
	@chmod +x scripts/upgrade.sh
	@sudo scripts/upgrade.sh
	@echo -e "$(GREEN)✓ Upgrade complete$(NC)"

health-check: ## Run system health check
	@echo -e "$(GREEN)Running health check...$(NC)"
	@chmod +x tools/health_check.sh
	@sudo tools/health_check.sh

analyze-logs: ## Analyze logs with built-in analyzer
	@echo -e "$(GREEN)Analyzing logs...$(NC)"
	@chmod +x tools/log_analyzer.sh
	@./tools/log_analyzer.sh

cleanup-logs: ## Clean old logs according to retention policy
	@echo -e "$(YELLOW)Cleaning old logs...$(NC)"
	@chmod +x tools/cleanup.sh
	@sudo tools/cleanup.sh
	@echo -e "$(GREEN)✓ Log cleanup complete$(NC)"

migrate: ## Migrate from v1.0 to v2.0
	@echo -e "$(GREEN)Migrating from v1.0 to v2.0...$(NC)"
	@chmod +x tools/migrate_v1_to_v2.sh
	@sudo tools/migrate_v1_to_v2.sh
	@echo -e "$(GREEN)✓ Migration complete$(NC)"

show-config: ## Display installed configuration
	@echo -e "$(GREEN)Current Configuration:$(NC)"
	@if [ -f $(CONFIG_DIR)/logCollector.conf ]; then \
		cat $(CONFIG_DIR)/logCollector.conf; \
	else \
		echo -e "$(RED)No configuration file found at $(CONFIG_DIR)/logCollector.conf$(NC)"; \
	fi

##@ Quality

test: ## Run all tests
	@echo -e "$(GREEN)Running test suite...$(NC)"
	@chmod +x tests/*.sh
	@./tests/run_all_tests.sh
	@echo -e "$(GREEN)✓ All tests passed$(NC)"

test-basic: ## Run basic functionality tests
	@chmod +x tests/test_basic.sh && ./tests/test_basic.sh

test-rotation: ## Run rotation tests
	@chmod +x tests/test_rotation.sh && ./tests/test_rotation.sh

test-compression: ## Run compression tests
	@chmod +x tests/test_compression.sh && ./tests/test_compression.sh

test-formats: ## Run output-format tests
	@chmod +x tests/test_formats.sh && ./tests/test_formats.sh

test-security: ## Run security regression tests
	@chmod +x tests/test_security.sh && ./tests/test_security.sh

test-concurrency: ## Run concurrency, rotation-under-load and rate-limit tests
	@chmod +x tests/test_concurrency.sh && ./tests/test_concurrency.sh

test-cli: ## Run command-line interface tests
	@chmod +x tests/test_cli.sh && ./tests/test_cli.sh

lint: ## Syntax-check every script and run shellcheck if available
	@echo -e "$(GREEN)Linting shell scripts...$(NC)"
	@fail=0; \
	for f in $$(git ls-files '*.sh' 'scripts/*' 'bin/*' 2>/dev/null | grep -v '^toBeDeleted/' | sort -u); do \
		[ -f "$$f" ] || continue; \
		head -1 "$$f" | grep -q 'bash\|sh' || continue; \
		bash -n "$$f" 2>/dev/null || { echo -e "$(RED)✗ syntax: $$f$(NC)"; fail=1; }; \
	done; \
	if [ $$fail -ne 0 ]; then exit 1; fi
	@if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck -S warning $(SCRIPT) && echo -e "$(GREEN)✓ shellcheck clean: $(SCRIPT)$(NC)"; \
	else \
		echo -e "$(YELLOW)⚠ shellcheck not installed; skipped (pip install shellcheck-py)$(NC)"; \
	fi
	@echo -e "$(GREEN)✓ Lint complete$(NC)"

secrets-check: ## Scan tracked files for keys, tokens, passwords (EXTRA='regex' adds your own patterns)
	@echo -e "$(GREEN)Scanning for secrets and private details...$(NC)"
	@pattern='-----BEGIN [A-Z ]*PRIVATE KEY-----|AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{30,}|(password|passwd|secret|api[_-]?key|token)[[:space:]]*[=:][[:space:]]*["'"'"'][^"'"'"'$$ ]{6,}["'"'"']'; \
	[ -n "$(EXTRA)" ] && pattern="$$pattern|$(EXTRA)"; \
	hits=$$(git ls-files | grep -vE '^(Makefile|toBeDeleted/)' | xargs grep -InEi -e "$$pattern" 2>/dev/null || true); \
	if [ -n "$$hits" ]; then \
		echo -e "$(RED)✗ Possible secrets found:$(NC)"; echo "$$hits"; exit 1; \
	fi
	@echo -e "$(GREEN)✓ No secrets found$(NC)"

validate: ## Validate repository layout, scripts and dependencies
	@echo -e "$(GREEN)Validating installation...$(NC)"
	@chmod +x scripts/validate.sh
	@./scripts/validate.sh
	@echo -e "$(GREEN)✓ Validation complete$(NC)"

dev-setup: ## Setup development environment
	@echo -e "$(GREEN)Setting up development environment...$(NC)"
	@chmod +x scripts/setup-env
	@./scripts/setup-env
	@echo -e "$(GREEN)✓ Development environment ready$(NC)"

clean: ## Clean temporary and generated files
	@echo -e "$(YELLOW)Cleaning temporary files...$(NC)"
	@rm -rf tests/output/ dist/
	@find . -path ./.git -prune -o \( -name "*.log" -o -name "*.log.gz" -o -name "*.tmp" -o -name "*~" \) -type f -print -delete >/dev/null
	@echo -e "$(GREEN)✓ Cleanup complete$(NC)"

package: clean ## Create distribution package (dist/*.tar.gz)
	@echo -e "$(GREEN)Creating distribution package...$(NC)"
	@mkdir -p dist
	@tar -czf dist/enhanced-log-collector-$(VERSION).tar.gz \
		--exclude='.git' --exclude='dist' --exclude='toBeDeleted' \
		--exclude='*.log*' --exclude='tests/output' .
	@echo -e "$(GREEN)✓ Package created: dist/enhanced-log-collector-$(VERSION).tar.gz$(NC)"

##@ Git workflow (private dev + public main-only)

status: ## Show remotes, branches and what is public
	@echo -e "$(GREEN)Remotes:$(NC)"; git remote -v
	@echo -e "\n$(GREEN)Current branch:$(NC) $$(git rev-parse --abbrev-ref HEAD)"
	@echo -e "$(GREEN)Local branches:$(NC)"; git branch --format='  %(refname:short)'
	@if git remote get-url $(PUBLIC_REMOTE) >/dev/null 2>&1; then \
		echo -e "\n$(GREEN)Public heads ($(PUBLIC_REMOTE)):$(NC)"; \
		git ls-remote --heads $(PUBLIC_REMOTE) 2>/dev/null | sed 's/^/  /' || true; \
	fi

setup-remotes: ## One-time: origin→public, add dev remote (DEV_URL=git@github.com:you/repo-dev.git)
	@git remote get-url $(PUBLIC_REMOTE) >/dev/null 2>&1 || { \
		git remote get-url origin >/dev/null 2>&1 \
			&& git remote rename origin $(PUBLIC_REMOTE) \
			|| { echo -e "$(RED)No 'origin' or '$(PUBLIC_REMOTE)' remote found$(NC)"; exit 1; }; }
	@git remote get-url $(DEV_REMOTE) >/dev/null 2>&1 || { \
		[ -n "$(DEV_URL)" ] || { echo -e "$(RED)Usage: make setup-remotes DEV_URL=git@github.com:USER/enhanced-log-collector-dev.git$(NC)"; exit 1; }; \
		git remote add $(DEV_REMOTE) "$(DEV_URL)"; }
	@git config remote.$(PUBLIC_REMOTE).push refs/heads/$(MAIN_BRANCH):refs/heads/$(MAIN_BRANCH)
	@$(MAKE) --no-print-directory install-hooks
	@echo -e "$(GREEN)✓ Remotes ready ('git push $(PUBLIC_REMOTE)' now pushes only $(MAIN_BRANCH)):$(NC)"
	@git remote -v

install-hooks: ## Install the pre-push guard that blocks non-main pushes to public
	@mkdir -p "$$(git rev-parse --git-path hooks)"
	@install -m 755 scripts/hooks/pre-push "$$(git rev-parse --git-path hooks)/pre-push"
	@echo -e "$(GREEN)✓ pre-push hook installed$(NC)"

dev-backup: ## Push ALL branches and tags to the private dev repo
	@git push $(DEV_REMOTE) --all
	@git push $(DEV_REMOTE) --tags
	@echo -e "$(GREEN)✓ Everything pushed to $(DEV_REMOTE)$(NC)"

feature: ## Start a feature branch from latest main (NAME=my-idea)
	@[ -n "$(NAME)" ] || { echo -e "$(RED)Usage: make feature NAME=my-idea$(NC)"; exit 1; }
	@git diff --quiet && git diff --cached --quiet || { echo -e "$(RED)Working tree not clean; commit or stash first$(NC)"; exit 1; }
	@git switch $(MAIN_BRANCH)
	@git pull --ff-only $(DEV_REMOTE) $(MAIN_BRANCH)
	@git switch -c "feature/$(NAME)"
	@git push -u $(DEV_REMOTE) "feature/$(NAME)"
	@echo -e "$(GREEN)✓ On feature/$(NAME) (tracking $(DEV_REMOTE))$(NC)"

push-feature: ## Push the current branch to the private dev repo
	@branch=$$(git rev-parse --abbrev-ref HEAD) && \
	git push -u $(DEV_REMOTE) "$$branch" && \
	echo -e "$(GREEN)✓ Pushed $$branch to $(DEV_REMOTE) (private)$(NC)"

squash: ## Squash-merge a feature branch into main, uncommitted (BRANCH=feature/my-idea)
	@[ -n "$(BRANCH)" ] || { echo -e "$(RED)Usage: make squash BRANCH=feature/my-idea$(NC)"; exit 1; }
	@git diff --quiet && git diff --cached --quiet || { echo -e "$(RED)Working tree not clean$(NC)"; exit 1; }
	@git switch $(MAIN_BRANCH)
	@git pull --ff-only $(DEV_REMOTE) $(MAIN_BRANCH)
	@git merge --squash "$(BRANCH)"
	@echo -e "$(GREEN)✓ Changes staged on $(MAIN_BRANCH).$(NC) Next: make bump VERSION=x.y.z, edit CHANGELOG.md,"
	@echo "  then: git commit -am \"Release x.y.z: summary\" && make release"

bump: ## Set the version and add a CHANGELOG stub (VERSION=4.1.0)
	@echo "$(VERSION)" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$$' || { echo -e "$(RED)VERSION must look like 4.1.0$(NC)"; exit 1; }
	@grep -q '^## \[$(VERSION)\]' CHANGELOG.md || { \
		awk -v v="$(VERSION)" -v d="$$(date +%Y-%m-%d)" \
			'!done && /^## \[/ { print "## [" v "] - " d "\n\n### Added\n- \n\n### Fixed\n- \n"; done=1 } { print }' \
			CHANGELOG.md > CHANGELOG.md.new && mv CHANGELOG.md.new CHANGELOG.md; }
	@echo "$(VERSION)" > VERSION
	@echo -e "$(GREEN)✓ VERSION set to $(VERSION); fill in the CHANGELOG.md entry$(NC)"

release-check: ## Verify everything required for a release
	@echo -e "$(GREEN)Release checks for v$(VERSION)...$(NC)"
	@[ "$$(git rev-parse --abbrev-ref HEAD)" = "$(MAIN_BRANCH)" ] || { echo -e "$(RED)✗ Not on $(MAIN_BRANCH)$(NC)"; exit 1; }
	@git diff --quiet && git diff --cached --quiet || { echo -e "$(RED)✗ Uncommitted changes (commit them first)$(NC)"; exit 1; }
	@echo "$(VERSION)" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$$' || { echo -e "$(RED)✗ VERSION is not x.y.z$(NC)"; exit 1; }
	@grep -q '^## \[$(VERSION)\]' CHANGELOG.md || { echo -e "$(RED)✗ CHANGELOG.md has no entry for $(VERSION)$(NC)"; exit 1; }
	@grep -q 'SCRIPT_VERSION="$(VERSION)"' $(SCRIPT) || { echo -e "$(RED)✗ $(SCRIPT) SCRIPT_VERSION does not match $(VERSION)$(NC)"; exit 1; }
	@! git rev-parse -q --verify "refs/tags/v$(VERSION)" >/dev/null || { echo -e "$(RED)✗ Tag v$(VERSION) already exists$(NC)"; exit 1; }
	@git remote get-url $(PUBLIC_REMOTE) >/dev/null 2>&1 && git remote get-url $(DEV_REMOTE) >/dev/null 2>&1 \
		|| { echo -e "$(RED)✗ Remotes missing; run make setup-remotes$(NC)"; exit 1; }
	@$(MAKE) --no-print-directory lint
	@$(MAKE) --no-print-directory secrets-check
	@$(MAKE) --no-print-directory test
	@echo -e "$(GREEN)✓ Ready to release v$(VERSION)$(NC)"

release: release-check ## Tag and publish: dev gets main+tag, public gets main+tag only (YES=1 skips prompt)
	$(call confirm,Publish v$(VERSION) to PUBLIC remote '$(PUBLIC_REMOTE)'?)
	@git tag -a "v$(VERSION)" -m "Version $(VERSION)"
	@git push $(DEV_REMOTE) $(MAIN_BRANCH)
	@git push $(DEV_REMOTE) "v$(VERSION)"
	@git push $(PUBLIC_REMOTE) $(MAIN_BRANCH)
	@git push $(PUBLIC_REMOTE) "v$(VERSION)"
	@$(MAKE) --no-print-directory verify-public
	@echo -e "$(GREEN)✓ Released v$(VERSION). Optional: create a GitHub Release from tag v$(VERSION).$(NC)"

verify-public: ## Fail if the public remote has anything but main (and v* tags)
	@refs=$$(git ls-remote $(PUBLIC_REMOTE)) || { echo -e "$(RED)✗ Cannot read remote '$(PUBLIC_REMOTE)'$(NC)"; exit 1; }; \
	heads=$$(echo "$$refs" | awk '$$2 ~ /^refs\/heads\// {print $$2}' | grep -v '^refs/heads/$(MAIN_BRANCH)$$' || true); \
	if [ -n "$$heads" ]; then \
		echo -e "$(RED)✗ Public remote exposes extra branches:$(NC)"; echo "$$heads"; \
		echo "  Remove with: make delete-public-branch BRANCH=<name>"; exit 1; \
	fi; \
	bad=$$(echo "$$refs" | awk '$$2 ~ /^refs\/tags\// {print $$2}' | grep -v '\^{}$$' | grep -v '^refs/tags/v' || true); \
	if [ -n "$$bad" ]; then echo -e "$(RED)✗ Non-release tags are public:$(NC)"; echo "$$bad"; exit 1; fi; \
	echo -e "$(GREEN)✓ Public remote exposes only $(MAIN_BRANCH) and v* tags$(NC)"

delete-public-branch: ## Delete a branch from the public remote (BRANCH=name)
	@[ -n "$(BRANCH)" ] || { echo -e "$(RED)Usage: make delete-public-branch BRANCH=name$(NC)"; exit 1; }
	@[ "$(BRANCH)" != "$(MAIN_BRANCH)" ] || { echo -e "$(RED)Refusing to delete $(MAIN_BRANCH)$(NC)"; exit 1; }
	$(call confirm,Delete '$(BRANCH)' from PUBLIC remote '$(PUBLIC_REMOTE)'?)
	@git push $(PUBLIC_REMOTE) --delete "$(BRANCH)"
	@echo -e "$(YELLOW)Deleted. Commits may still be reachable by hash or in forks; rotate any exposed secrets.$(NC)"
