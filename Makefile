BIN_DIR := $(HOME)/.local/bin

.PHONY: build test coverage install-cfsync clean

build:
	swift build -c release

test:
	swift test

coverage:
	swift test --enable-code-coverage
	xcrun llvm-cov report .build/debug/CloudflareStatusBarPackageTests.xctest/Contents/MacOS/CloudflareStatusBarPackageTests \
		-instr-profile=.build/debug/codecov/default.profdata -ignore-filename-regex='Tests|\.build'

# Build cfsync and copy it to ~/.local/bin (the path used by the cron job).
install-cfsync: build
	mkdir -p $(BIN_DIR)
	cp .build/release/cfsync $(BIN_DIR)/cfsync
	$(BIN_DIR)/cfsync migrate
	@echo "✓ cfsync installed at $(BIN_DIR)/cfsync"

clean:
	swift package clean

# ---- Menu bar app (XcodeGen) ----
.PHONY: project app install-app

project:
	xcodegen generate --quiet

app: project
	xcodebuild -project CloudflareStatusBar.xcodeproj -scheme CloudflareStatusBar -configuration Release \
		-derivedDataPath build | grep -E "BUILD|error:" || true

install-app: app
	pkill -x "CloudflareStatusBar" 2>/dev/null || true
	rm -rf /Applications/CloudflareStatusBar.app
	cp -r build/Build/Products/Release/CloudflareStatusBar.app /Applications/CloudflareStatusBar.app
	open /Applications/CloudflareStatusBar.app
	@echo "✓ CloudflareStatusBar installed and running"
