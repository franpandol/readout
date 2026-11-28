BIN_DIR := $(HOME)/.local/bin

.PHONY: build test coverage install-cfsync install-agent uninstall-agent logs logs-recent icon set-version clean

LOG_PREDICATE := subsystem == "com.fpandol.cloudflare-status-bar"

build:
	swift build -c release

test:
	swift test

coverage:
	swift test --enable-code-coverage
	xcrun llvm-cov report .build/debug/CloudflareStatusBarPackageTests.xctest/Contents/MacOS/CloudflareStatusBarPackageTests \
		-instr-profile=.build/debug/codecov/default.profdata -ignore-filename-regex='Tests|\.build'

# Build cfsync and install it to ~/.local/bin (the path the launchd agent runs).
# `install` writes a new file and renames it: overwriting a running signed binary in place with
# `cp` can get the next launch killed by the kernel's cached code signature.
install-cfsync: build
	mkdir -p $(BIN_DIR)
	install -m 755 .build/release/cfsync $(BIN_DIR)/cfsync
	$(BIN_DIR)/cfsync migrate
	@echo "✓ cfsync installed at $(BIN_DIR)/cfsync"

# Run `cfsync sync` every 5 minutes via launchd (re-run after upgrading cfsync).
install-agent: install-cfsync
	$(BIN_DIR)/cfsync agent install

uninstall-agent:
	$(BIN_DIR)/cfsync agent uninstall

# Unified log for cfsync and the app (ids show as <private>; the token is never logged).
logs:
	log stream --predicate '$(LOG_PREDICATE)' --level debug

logs-recent:
	log show --last 1h --info --predicate '$(LOG_PREDICATE)'

# Regenerate the app icon PNGs (committed; not needed for a normal build).
icon:
	swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset

# Change the version everywhere at once: VERSION (source of truth), the Swift constant cfsync
# prints, and MARKETING_VERSION in project.yml. VersionTests fails if they ever disagree.
set-version:
	@echo "$(V)" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$$' || { echo "usage: make set-version V=x.y.z"; exit 1; }
	echo "$(V)" > VERSION
	sed -i '' -E 's/(public static let current = ")[^"]*"/\1$(V)"/' Sources/CloudflareKit/Version.swift
	sed -i '' -E 's/(MARKETING_VERSION: ")[^"]*"/\1$(V)"/' project.yml
	@echo "✓ version set to $(V); run make test"

clean:
	swift package clean

# ---- Menu bar app (XcodeGen) ----
.PHONY: project app install-app

# Build number (CFBundleVersion) = commit count, so every build from a new commit sorts higher.
BUILD_NUMBER := $(shell git rev-list --count HEAD 2>/dev/null || echo 1)

project:
	xcodegen generate --quiet

app: project
	xcodebuild -project CloudflareStatusBar.xcodeproj -scheme CloudflareStatusBar -configuration Release \
		-derivedDataPath build CURRENT_PROJECT_VERSION=$(BUILD_NUMBER) | grep -E "BUILD|error:" || true

install-app: app
	pkill -x "CloudflareStatusBar" 2>/dev/null || true
	rm -rf /Applications/CloudflareStatusBar.app
	cp -r build/Build/Products/Release/CloudflareStatusBar.app /Applications/CloudflareStatusBar.app
	open /Applications/CloudflareStatusBar.app
	@echo "✓ CloudflareStatusBar installed and running"
