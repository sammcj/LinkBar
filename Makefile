# LinkBar: every build, lint, test and release step runs from here.
SHELL := /bin/bash
.DEFAULT_GOAL := help

APP_NAME := LinkBar
# The version is written once, in Sources/CameraKit/Version.swift.
VERSION := $(shell sed -n 's/.*static let current = "\(.*\)"/\1/p' Sources/CameraKit/Version.swift)
BUILD_NUMBER ?= $(shell git rev-list --count HEAD 2>/dev/null || echo 1)
BUNDLE_ID ?= net.smcleod.linkbar
CONFIGURATION ?= Release

BUILD_DIR := build
DIST := dist
DERIVED_DATA := $(BUILD_DIR)/DerivedData
APP := $(BUILD_DIR)/$(APP_NAME).app
CLI := $(BUILD_DIR)/linkctl
DMG_NAME := $(APP_NAME)-$(VERSION).dmg
APPCAST := $(DIST)/appcast.xml
# A release is assembled and checked here. dist/ only ever gets a DMG and appcast that passed every check.
STAGE := $(BUILD_DIR)/release

# Gated update service (RELEASING.md). Only `make release` builds with the feed, so a local build never checks
# for updates and cannot replace itself with a release. The hostname is baked into shipped builds, so it stays.
UPDATES_ORIGIN := https://linkbar.updates.smcleod.net
RELEASE_FEED_URL := $(UPDATES_ORIGIN)/appcast.xml
FEED_URL ?=
# Sparkle's default Keychain account is shared between projects, so this one has its own.
SPARKLE_ACCOUNT := linkbar
# Public half of the update key, from `make setup-update-key`. Shipped builds accept only updates signed by its
# private half, so changing it strands them.
SPARKLE_PUBLIC_ED_KEY ?= +EjS8iRUxr3bQNJwlpKjyC0FpIlo05acYpQufGtqXzs=
SPARKLE_BIN := .build/artifacts/sparkle/Sparkle/bin
SWIFT_SOURCES := Package.swift Sources Tests App Snapshot

APP_INSTALL_DIR ?= /Applications
CLI_INSTALL_DIR ?= $(HOME)/.local/bin

# Build credentials live in the login keychain under this service (`make setup-release-keychain`). Each is read on
# first use only, so lint and test never touch the Keychain. Environment variables override them. Accounts:
# dev-signing-identity, signing-identity, api-issuer, api-key (the key ID) and api-key-file (the .p8 contents, base64).
KEYCHAIN_SERVICE ?= linkbar-release
keychain = $(shell security find-generic-password -s $(KEYCHAIN_SERVICE) -a $(1) -w 2>/dev/null)
DEV_SIGNING_IDENTITY = $(eval DEV_SIGNING_IDENTITY := $(call keychain,dev-signing-identity))$(DEV_SIGNING_IDENTITY)

# Local builds sign with APPLE_SIGNING_IDENTITY, then the Keychain's development identity, then ad-hoc. macOS asks
# for the camera again after every ad-hoc rebuild, because an ad-hoc signature names one exact binary.
# `release` overrides both with the Developer ID identity and a secure timestamp.
SIGN_IDENTITY ?= $(or $(APPLE_SIGNING_IDENTITY),$(DEV_SIGNING_IDENTITY),-)
SIGN_TIMESTAMP ?= none

RELEASE_SIGNING_IDENTITY = $(eval RELEASE_SIGNING_IDENTITY := $(or $(DEVELOPER_ID_APPLICATION),$(call keychain,signing-identity)))$(RELEASE_SIGNING_IDENTITY)
RELEASE_API_ISSUER = $(eval RELEASE_API_ISSUER := $(or $(APPLE_API_ISSUER),$(call keychain,api-issuer)))$(RELEASE_API_ISSUER)
RELEASE_API_KEY = $(eval RELEASE_API_KEY := $(or $(APPLE_API_KEY),$(call keychain,api-key)))$(RELEASE_API_KEY)
# Make only checks the .p8 item exists. notarise.sh reads it into a private temporary file.
RELEASE_API_KEY_PATH = $(APPLE_API_KEY_PATH)
API_KEY_STORED = $(eval API_KEY_STORED := $(shell security find-generic-password -s $(KEYCHAIN_SERVICE) -a api-key-file \
	>/dev/null 2>&1 && echo yes))$(API_KEY_STORED)
NOTARY_ENV = APPLE_API_ISSUER="$(RELEASE_API_ISSUER)" APPLE_API_KEY="$(RELEASE_API_KEY)" \
	APPLE_API_KEY_PATH="$(RELEASE_API_KEY_PATH)" KEYCHAIN_SERVICE="$(KEYCHAIN_SERVICE)"

.PHONY: help lint format test build cli app run snapshot install release clean _release-preflight \
	setup-signing setup-release-keychain setup-update-key deploy-worker publish _worker-deps

help: ## List targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "} {printf "  %-24s %s\n", $$1, $$2}'

lint: ## Check formatting and style
	swift format lint --strict --recursive $(SWIFT_SOURCES)

format: ## Rewrite sources in the project style
	swift format --in-place --recursive $(SWIFT_SOURCES)

test: ## Run the unit tests (no camera needed)
	swift test

build: app ## Build LinkBar.app with linkctl inside it

cli: ## Build linkctl into build/
	swift build -c release --product linkctl
	@mkdir -p $(BUILD_DIR)
	cp "$$(swift build -c release --show-bin-path)/linkctl" $(CLI)

app: cli ## Build and sign LinkBar.app into build/
	xcodegen generate --quiet
	@# The full log goes to a file. Only the errors are printed.
	xcodebuild -project $(APP_NAME).xcodeproj -scheme $(APP_NAME) -configuration $(CONFIGURATION) \
		-derivedDataPath $(DERIVED_DATA) -destination 'platform=macOS,arch=arm64' \
		MARKETING_VERSION=$(VERSION) CURRENT_PROJECT_VERSION=$(BUILD_NUMBER) \
		PRODUCT_BUNDLE_IDENTIFIER=$(BUNDLE_ID) build > $(BUILD_DIR)/xcodebuild.log 2>&1 \
		|| { grep -E -A8 'error:' $(BUILD_DIR)/xcodebuild.log | head -n 80; echo "Full log: $(BUILD_DIR)/xcodebuild.log"; exit 1; }
	@rm -rf $(APP)
	ditto $(DERIVED_DATA)/Build/Products/$(CONFIGURATION)/$(APP_NAME).app $(APP)
	@mkdir -p $(APP)/Contents/Helpers
	cp $(CLI) $(APP)/Contents/Helpers/linkctl
	@# Stamped before signing, because the app's signature seals Info.plist.
	@if [ -n "$(FEED_URL)" ]; then \
		[ -n "$(SPARKLE_PUBLIC_ED_KEY)" ] || { echo "ERROR: FEED_URL is set but SPARKLE_PUBLIC_ED_KEY is empty." >&2; exit 1; }; \
		plist=$(APP)/Contents/Info.plist; \
		plutil -replace SUFeedURL -string "$(FEED_URL)" $$plist; \
		plutil -replace SUPublicEDKey -string "$(SPARKLE_PUBLIC_ED_KEY)" $$plist; \
		: "Daily checks from the first launch, so Sparkle shows no permission prompt."; \
		plutil -replace SUEnableAutomaticChecks -bool YES $$plist; \
		plutil -replace SUScheduledCheckInterval -integer 86400 $$plist; \
		: "The app refuses a feed that fails its EdDSA check, and checks a DMG before attaching it."; \
		plutil -replace SURequireSignedFeed -bool YES $$plist; \
		plutil -replace SUVerifyUpdateBeforeExtraction -bool YES $$plist; \
		: "Sparkle otherwise keeps taking a feed that fails verification for 20 days."; \
		plutil -replace SUSignedFeedFailureExpirationInterval -integer 0 $$plist; \
	fi
	@APP="$(APP)" IDENTITY="$(SIGN_IDENTITY)" TIMESTAMP=$(SIGN_TIMESTAMP) BUNDLE_ID=$(BUNDLE_ID) scripts/sign.sh
	@echo "Built $(APP) ($(VERSION), build $(BUILD_NUMBER))"

run: app ## Build and launch the app, replacing a copy that is already running
	@# `open` only brings a running copy forward, which would leave the old build on screen.
	-@osascript -e 'if application id "$(BUNDLE_ID)" is running then tell application id "$(BUNDLE_ID)" to quit' 2>/dev/null; sleep 1
	open $(APP)

snapshot: ## Render the app's windows to PNG files in build/snapshots
	xcodegen generate --quiet
	@mkdir -p $(BUILD_DIR)
	xcodebuild -project $(APP_NAME).xcodeproj -scheme $(APP_NAME)Snapshot -configuration Debug \
		-derivedDataPath $(DERIVED_DATA) -destination 'platform=macOS,arch=arm64' build > $(BUILD_DIR)/snapshot.log 2>&1 \
		|| { grep -E -A8 'error:' $(BUILD_DIR)/snapshot.log | head -n 80; echo "Full log: $(BUILD_DIR)/snapshot.log"; exit 1; }
	$(DERIVED_DATA)/Build/Products/Debug/$(APP_NAME)Snapshot $(BUILD_DIR)/snapshots

install: app ## Install the app and put linkctl on the PATH
	rm -rf "$(APP_INSTALL_DIR)/$(APP_NAME).app"
	ditto $(APP) "$(APP_INSTALL_DIR)/$(APP_NAME).app"
	mkdir -p "$(CLI_INSTALL_DIR)"
	ln -sf "$(APP_INSTALL_DIR)/$(APP_NAME).app/Contents/Helpers/linkctl" "$(CLI_INSTALL_DIR)/linkctl"
	@echo "Installed $(APP_INSTALL_DIR)/$(APP_NAME).app and $(CLI_INSTALL_DIR)/linkctl"

setup-signing: ## Show the identities and credentials each build will use
	@echo "Codesigning identities:"
	@security find-identity -v -p codesigning | sed 's/^/  /'
	@echo ""
	@echo "Local builds (make app, install): $(SIGN_IDENTITY)"
	@echo "Release (make release):"
	@echo "  Identity:   $(or $(RELEASE_SIGNING_IDENTITY),not set)"
	@echo "  API issuer: $(or $(RELEASE_API_ISSUER),not set)"
	@echo "  API key ID: $(or $(RELEASE_API_KEY),not set)"
	@echo "  API key:    $(or $(RELEASE_API_KEY_PATH),$(if $(API_KEY_STORED),Keychain ($(KEYCHAIN_SERVICE)/api-key-file)),not set)"

setup-release-keychain: ## Store signing and notarisation settings in the Keychain
	@# COPY_FROM names another app's Keychain service to offer values from.
	@KEYCHAIN_SERVICE="$(KEYCHAIN_SERVICE)" COPY_FROM="$(COPY_FROM)" scripts/setup-release-keychain.sh

# Fails before anything is built when a credential is missing or the tag could not name what was built.
_release-preflight:
	@[ -n "$(VERSION)" ] || { echo "ERROR: no version found in Sources/CameraKit/Version.swift." >&2; exit 1; }
	@if [ -z "$(NO_TAG)" ]; then \
		[ -z "$$(git status --porcelain)" ] || { \
			echo "ERROR: uncommitted changes. Commit them first, or pass NO_TAG=1." >&2; exit 1; }; \
		! git rev-parse -q --verify "refs/tags/v$(VERSION)" >/dev/null || { \
			echo "ERROR: tag v$(VERSION) exists. Raise the version in Sources/CameraKit/Version.swift, or pass NO_TAG=1." >&2; \
			exit 1; }; \
	fi
	@# The build number is the commit count. From a commit that does not follow the last release it could be lower,
	@# and Sparkle offers a lower build to nobody.
	@last=$$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null) || exit 0; \
	git merge-base --is-ancestor "$$last" HEAD || { \
		echo "ERROR: HEAD does not follow the last release, $$last, so its build number may not be higher." >&2; exit 1; }
	@identity="$(RELEASE_SIGNING_IDENTITY)"; \
	case "$$identity" in \
		"") echo "ERROR: no Developer ID signing identity." >&2; \
			echo "  Run 'make setup-release-keychain' or export DEVELOPER_ID_APPLICATION." >&2; exit 1;; \
		"Developer ID Application:"*) ;; \
		*) echo "ERROR: '$$identity' is not a Developer ID Application identity." >&2; exit 1;; \
	esac; \
	security find-identity -v -p codesigning | grep -qF "$$identity" \
		|| { echo "ERROR: no certificate for '$$identity' in the Keychain." >&2; exit 1; }
	@if [ -z "$(RELEASE_API_ISSUER)" ] || [ -z "$(RELEASE_API_KEY)" ] || [ -z "$(RELEASE_API_KEY_PATH)$(API_KEY_STORED)" ]; then \
		echo "ERROR: notarisation API key not configured (api-issuer, api-key, api-key-file)." >&2; \
		echo "  Run 'make setup-release-keychain' or export APPLE_API_ISSUER, APPLE_API_KEY and APPLE_API_KEY_PATH." >&2; \
		exit 1; \
	fi
	@f="$(RELEASE_API_KEY_PATH)"; [ -z "$$f" ] || [ -s "$${f/#\~/$$HOME}" ] || { echo "ERROR: $$f not found." >&2; exit 1; }
	@# A build whose public key has no matching private key would refuse the appcast this release signs.
	@[ -n "$(SPARKLE_PUBLIC_ED_KEY)" ] || { \
		echo "ERROR: SPARKLE_PUBLIC_ED_KEY is empty. Run 'make setup-update-key' and set it in the Makefile." >&2; exit 1; }
	@[ -x $(SPARKLE_BIN)/generate_keys ] || { \
		echo "ERROR: Sparkle's tools are not in $(SPARKLE_BIN). Run 'make cli' once to fetch them." >&2; exit 1; }
	@key=$$($(SPARKLE_BIN)/generate_keys --account $(SPARKLE_ACCOUNT) -p 2>/dev/null) || key=; \
	[ "$$key" = "$(SPARKLE_PUBLIC_ED_KEY)" ] || { \
		echo "ERROR: the Keychain's Sparkle key for account '$(SPARKLE_ACCOUNT)' does not match SPARKLE_PUBLIC_ED_KEY." >&2; exit 1; }
	@[ -n "$(NO_PUBLISH)$(NO_TAG)" ] || { $(MAKE) --no-print-directory _worker-deps \
		&& UPDATES_ORIGIN="$(UPDATES_ORIGIN)" scripts/publish-update.sh --check; }

release: _release-preflight lint test ## Sign, notarise, tag and publish a DMG (NO_PUBLISH=1 skips the upload, NO_TAG=1 the tag too)
	@$(MAKE) --no-print-directory app CONFIGURATION=Release FEED_URL="$(RELEASE_FEED_URL)" \
		SIGN_IDENTITY="$(RELEASE_SIGNING_IDENTITY)" SIGN_TIMESTAMP=release
	ditto -c -k --keepParent $(APP) $(BUILD_DIR)/submission.zip
	@$(NOTARY_ENV) scripts/notarise.sh $(BUILD_DIR)/submission.zip $(APP)
	@rm -rf $(STAGE) && mkdir -p $(STAGE)
	@# The DMG is made from the stapled app, so the copy inside opens offline. It gets a ticket of its own.
	@APP="$(APP)" DMG="$(STAGE)/$(DMG_NAME)" IDENTITY="$(RELEASE_SIGNING_IDENTITY)" scripts/create-dmg.sh
	@$(NOTARY_ENV) scripts/notarise.sh $(STAGE)/$(DMG_NAME) $(STAGE)/$(DMG_NAME)
	spctl --assess --type execute --verbose=2 $(APP)
	spctl --assess --type open --context context:primary-signature --verbose=2 $(STAGE)/$(DMG_NAME)
	xcrun stapler validate $(APP)
	xcrun stapler validate $(STAGE)/$(DMG_NAME)
	@GENERATE_APPCAST=$(SPARKLE_BIN)/generate_appcast SPARKLE_ACCOUNT=$(SPARKLE_ACCOUNT) \
		DOWNLOAD_URL_PREFIX="$(UPDATES_ORIGIN)/download/" scripts/appcast.sh $(STAGE)/$(DMG_NAME) $(STAGE)/appcast.xml
	@# The DMG and the feed must pass against the public key in the built app before anything is kept or tagged.
	@APPCAST_REQUIRED=1 swift scripts/verify-appcast.swift $(APP)/Contents/Info.plist $(STAGE)/appcast.xml $(DMG_NAME)
	@# Moved as a pair after every check, so dist/ never holds a DMG beside another build's appcast.
	@mkdir -p $(DIST)
	mv $(STAGE)/$(DMG_NAME) $(DIST)/$(DMG_NAME)
	mv $(STAGE)/appcast.xml $(APPCAST)
	@# Tagged after every check, so a failed release takes no tag.
	@[ -n "$(NO_TAG)" ] || { git tag -a "v$(VERSION)" -m "$(APP_NAME) $(VERSION)" \
		&& echo "Tagged v$(VERSION) at $$(git rev-parse --short HEAD)"; }
	@echo "Release: $(DIST)/$(DMG_NAME)"
	@# An untagged build is a trial, which must not reach the live feed.
	@[ -n "$(NO_PUBLISH)$(NO_TAG)" ] || $(MAKE) --no-print-directory publish

publish: ## Upload the built DMG and appcast to the update service (retry after a failed upload)
	@# The tag is made only after a build passes every check, so it marks what may be uploaded.
	@git rev-parse -q --verify "refs/tags/v$(VERSION)" >/dev/null || { \
		echo "ERROR: no tag v$(VERSION). Only a release that 'make release' built and tagged is uploaded." >&2; exit 1; }
	@scripts/publish-update.sh $(DIST)/$(DMG_NAME) $(APPCAST) || { \
		echo "ERROR: upload failed. The release is built and tagged. Retry with 'make publish'." >&2; exit 1; }

setup-update-key: ## Create this project's Sparkle update signing key and print its public half
	@[ -x $(SPARKLE_BIN)/generate_keys ] || { \
		echo "ERROR: Sparkle's tools are not in $(SPARKLE_BIN). Run 'make cli' once to fetch them." >&2; exit 1; }
	$(SPARKLE_BIN)/generate_keys --account $(SPARKLE_ACCOUNT)

# --ignore-scripts: wrangler runs before the build is signed, so nothing a package ships runs at install.
_worker-deps:
	@cd updates-worker && npm ci --ignore-scripts --silent

deploy-worker: _worker-deps ## Test and deploy the update service Worker
	@! grep -q '"id": "0\{32\}"' updates-worker/wrangler.jsonc || { \
		echo "ERROR: updates-worker/wrangler.jsonc has no KV namespace id. See RELEASING.md." >&2; exit 1; }
	cd updates-worker && node --test && node_modules/.bin/wrangler deploy

clean: ## Remove build output
	rm -rf $(BUILD_DIR) $(DIST) .build $(APP_NAME).xcodeproj updates-worker/node_modules
