PROJECT = finance
DATABASE = finance
MIX = mix
BUILD_DIR = _build
MAKEFLAGS = -j8
DATE := $(shell date +%F)
VERSION := $(shell grep -m1 -E 'version:' mix.exs | sed -E 's/.*"([^"]+)".*/\1/')
# Self-contained macOS app bundle (Phoenix + SQLite).
WEB_APP_DIR = $(BUILD_DIR)/prod/Finance.app
WEB_APP_DMG = $(BUILD_DIR)/prod/finance-$(VERSION).dmg

-include .env
export


# Docker deployment target: compose service `finance` in /opt/finance.
DOCKER_IMAGE = finance:latest
# Set DOCKER_HOST_SSH (e.g. root@myserver) in .env or on the command line.
DOCKER_HOST_SSH ?=
DOCKER_DEPLOY_DIR = /opt/finance
# SQLCIPHER=1 (e.g. in .env) builds the deploy image against SQLCipher, which
# DATABASE_KEY_FILE requires. Released images stay plain SQLite.
SQLCIPHER ?= 0

# GitLab release: image in the project's container registry, DMG in its
# generic package registry.
REGISTRY_IMAGE = registry.gitlab.com/elixir7442752/finance
RELEASE_TAG = v$(VERSION)
# Released images are multi-arch so the demo also runs on Apple Silicon and
# Raspberry Pi. The default docker driver cannot push multi-arch images, so a
# docker-container builder is created on first use. Not named BUILDX_BUILDER:
# every variable is exported and docker would pick it up for docker_image too.
RELEASE_PLATFORMS = linux/amd64,linux/arm64
RELEASE_BUILDER = finance-multiarch

.PHONY: clean test all release release_web release_app run_web coverage ngrok dmg_app osx_app osx_app_dev docker_image docker_deploy gitlab_release

all: app test release

# NOTE: the web release must be built on its target architecture (Linux).
release: test release_web

# Wipe the rel dir first: `mix release --overwrite` leaves stale app dirs behind,
# so a clean dir is required.
release_web:
	rm -rf _build/prod/rel/finance_web
	MIX_ENV=prod $(MIX) release finance_web

# Self-contained single-node release for the macOS app: Phoenix and SQLite in
# one node, with ERTS bundled.
release_app:
	rm -rf _build/prod/rel/finance_app
	MIX_ENV=prod $(MIX) do --app finance_web assets.deploy
	MIX_ENV=prod $(MIX) release finance_app

# Builds the double-clickable macOS bundle — the executable plus everything it
# needs, no DMG. Fast feedback loop while working on the app:
#
#     make osx_app && open _build/prod/Finance.app
#
# For a DMG (e.g. to reinstall or hand it over) run `make dmg_app`, which
# repacks this bundle. `osx_app` alone never touches the existing DMG.
#
# The bundle keeps its SQLite database and SECRET_KEY_BASE under
# ~/Library/Application Support/finance, runs migrations on every start and
# opens http://localhost:4100 (FINANCE_PORT overrides, but changing the port
# means a new cookie domain).
#
# Contents/MacOS/Finance is a small native host (rel/macos/FinanceApp.swift):
# it owns the menu bar item and the window, starts Resources/launcher as a
# child and stops it on Quit. Without it the bundle would just be a shell
# script that the Dock never sees finish launching.
#
# Set FINTS_PRODUCT_ID in ~/Library/Application Support/finance/fints.env;
# see README.md.
osx_app: release_app
	rm -rf $(WEB_APP_DIR)
	mkdir -p $(WEB_APP_DIR)/Contents/MacOS $(WEB_APP_DIR)/Contents/Resources
	sed 's|@VERSION@|$(VERSION)|g' rel/macos/Info-app.plist > $(WEB_APP_DIR)/Contents/Info.plist
	swiftc -O -framework Cocoa -framework WebKit rel/macos/FinanceApp.swift -o $(WEB_APP_DIR)/Contents/MacOS/Finance
	install -m 0755 rel/macos/launcher-app $(WEB_APP_DIR)/Contents/Resources/launcher
	cp rel/macos/finance_ml.icns $(WEB_APP_DIR)/Contents/Resources/finance_ml.icns
	cp -R $(BUILD_DIR)/prod/rel/finance_app $(WEB_APP_DIR)/Contents/Resources/finance_app
	@echo "Built $(WEB_APP_DIR)"
	@echo "Start it with: open $(WEB_APP_DIR)"
	@echo "This target does NOT create a DMG — run 'make dmg_app' for a fresh $(WEB_APP_DMG)."

# Same bundle, but the launcher uses the repository's finance_dev.db for local
# tests. Stop `mix phx.server` first: two writers on one SQLite file are a bad
# idea. A later `make osx_app` removes the marker again.
osx_app_dev: osx_app
	@test -f finance_dev.db || (echo "finance_dev.db missing; run mix ecto.setup" && exit 1)
	@printf '%s\n' "$(abspath finance_dev.db)" > $(WEB_APP_DIR)/Contents/Resources/dev_database_path
	@echo "Dev bundle uses: $(abspath finance_dev.db)"
	@echo "Stop 'mix phx.server' before starting it."

# Same bundle, shipped as a compressed, read-only DMG.
dmg_app: osx_app
	rm -rf $(BUILD_DIR)/prod/dmg
	mkdir -p $(BUILD_DIR)/prod/dmg
	cp -R $(WEB_APP_DIR) $(BUILD_DIR)/prod/dmg/
	ln -s /Applications $(BUILD_DIR)/prod/dmg/Applications
	hdiutil create \
		-volname "Finance-$(VERSION)" \
		-srcfolder $(BUILD_DIR)/prod/dmg \
		-fs HFS+ \
		-format UDZO \
		-ov \
		$(WEB_APP_DMG)
	rm -rf $(BUILD_DIR)/prod/dmg
	@echo "Built $(WEB_APP_DMG)"

app: deps test format_test
	$(MIX) compile --warnings-as-errors

deps:
	$(MIX) deps.get

clean:
	@$(MIX) clean
	@if [ -f erl_crash.dump ]; then rm erl_crash.dump; fi
	
test:
	MIX_ENV=test SECRET_KEY_BASE=RhjWjhJaIwXKSvffWEHWyaUcgld/6lkt17a5LFn3WU9ns215uQQ0gdAUHrk1BCOP $(MIX) test

analyse:
	$(MIX) credo 

format:
	@$(MIX) format

format_test:
	$(MIX) format --check-formatted

coverage:
	MIX_ENV=test $(MIX) --cover

ssh:
	ssh $(FINANCE_HOST)

db_create:
	SECRET_KEY_BASE=RhjWjhJaIwXKSvffWEHWyaUcgld/6lkt17a5LFn3WU9ns215uQQ0gdAUHrk1BCOP $(MIX) ecto.create ecto.migrate

# SQLite lives in one file, so this must run on the host that owns it (or
# against a mounted volume) — not over the network like the old Postgres setup.
db_migrate_prod:
	MIX_ENV=prod DATABASE_PATH=$(or $(DATABASE_PATH),./finance_prod.db) \
	SECRET_KEY_BASE=RhjWjhJaIwXKSvffWEHWyaUcgld/6lkt17a5LFn3WU9ns215uQQ0gdAUHrk1BCOP \
	$(MIX) ecto.migrate

run_dev:
	 @set -a; source .env; set +a; MIX_ENV=dev PORT=4000 PHX_HOST=localhost HOST=localhost iex --sname crypto-app --cookie secret -S mix phx.server

# Runs the web release locally (build first: `make release_web`).
run_web:
	PHX_HOST=localhost \
	PORT=4000 \
	SECRET_KEY_BASE=RhjWjhJaIwXKSvffWEHWyaUcgld/6lkt17a5LFn3WU9ns215uQQ0gdAUHrk1BCOP \
	DATABASE_PATH=$(or $(DATABASE_PATH),./finance_dev.db) \
	_build/prod/rel/finance_web/bin/finance_web start_iex


# Deploys the web release to the Linux host. Built with include_erts: false, so
# the host must provide a compatible Erlang/Elixir runtime and extract the
# tarball itself.
cp: cp_web

# Builds the linux/amd64 image for the server. Always built here on the Mac,
# never on the server itself.
docker_image:
	docker build --platform linux/amd64 --build-arg SQLCIPHER=$(SQLCIPHER) -t $(DOCKER_IMAGE) .

# Ships the image over ssh and restarts the container. Migrations run on
# container start; the SQLite DB lives in $(DOCKER_DEPLOY_DIR)/data.
docker_deploy: docker_image
	@test -n "$(DOCKER_HOST_SSH)" || (echo "Set DOCKER_HOST_SSH, e.g. in .env." && exit 1)
	docker save $(DOCKER_IMAGE) | gzip | ssh $(DOCKER_HOST_SSH) 'gunzip | docker load'
	ssh $(DOCKER_HOST_SSH) 'cd $(DOCKER_DEPLOY_DIR) && docker compose up -d finance && docker image prune -f'
	@echo "Deployed $(DOCKER_IMAGE) to $(DOCKER_HOST_SSH):$(DOCKER_DEPLOY_DIR)"

cp_web: release_web
	scp _build/prod/finance_web-*.tar.gz $(FINANCE_HOST):/opt/$(PROJECT)/
	@echo "Copied finance_web release to $(FINANCE_HOST):/opt/$(PROJECT)/ — extract & restart it there."

# Publishes the version in mix.exs as a GitLab release: builds the multi-arch
# Docker image and the DMG, pushes the image as $(REGISTRY_IMAGE):$(VERSION), tags HEAD as
# $(RELEASE_TAG) and creates the release with the DMG attached. Bump the
# version in mix.exs and push main first. Needs `glab auth login` and a one-time
# `docker login registry.gitlab.com` (token with write_registry).
# Does not deploy: docker_deploy stays a separate step.
gitlab_release:
	@test -z "$$(git status --porcelain)" || (echo "Working tree is not clean." && exit 1)
	@test "$$(git rev-parse --abbrev-ref HEAD)" = main || (echo "Releases are cut from main." && exit 1)
	@git fetch -q --tags origin main
	@test "$$(git rev-parse HEAD)" = "$$(git rev-parse origin/main)" || (echo "main differs from origin/main: push or pull first." && exit 1)
	@! git rev-parse -q --verify "refs/tags/$(RELEASE_TAG)" >/dev/null || (echo "Tag $(RELEASE_TAG) exists: bump the version in mix.exs." && exit 1)
	@grep -q '"registry.gitlab.com"' ~/.docker/config.json || (echo "Run 'docker login registry.gitlab.com' first." && exit 1)
	$(MAKE) dmg_app
	docker buildx inspect $(RELEASE_BUILDER) >/dev/null 2>&1 || docker buildx create --name $(RELEASE_BUILDER) --driver docker-container
	docker buildx build --builder $(RELEASE_BUILDER) --platform $(RELEASE_PLATFORMS) \
		-t $(REGISTRY_IMAGE):$(VERSION) --push .
	@prev=$$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null); \
	{ \
		echo "Docker image ($(RELEASE_PLATFORMS)):"; echo; \
		echo '```'; echo "docker pull $(REGISTRY_IMAGE):$(VERSION)"; echo '```'; echo; \
		echo "macOS app: finance-$(VERSION).dmg (Apple Silicon, not signed)."; echo; \
		if [ -n "$$prev" ]; then \
			echo "Changes since $$prev:"; echo; \
			git log --no-merges --invert-grep --grep='^Release [0-9]' --format='- %s' "$$prev..HEAD"; \
		else \
			echo "First release."; \
		fi; \
	} > $(BUILD_DIR)/prod/release-notes.md
	git tag -a $(RELEASE_TAG) -m "Release $(VERSION)"
	git push origin $(RELEASE_TAG)
	glab release create $(RELEASE_TAG) "$(WEB_APP_DMG)#finance-$(VERSION).dmg (macOS)" \
		--name "Finance $(VERSION)" \
		--notes-file $(BUILD_DIR)/prod/release-notes.md \
		--use-package-registry --package-name finance
