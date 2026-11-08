BIN_DIR := $(HOME)/.local/bin

.PHONY: build test coverage install-cfsync cron-line clean

build:
	swift build -c release

test:
	swift test

coverage:
	swift test --enable-code-coverage
	xcrun llvm-cov report .build/debug/CloudflareStatusBarPackageTests.xctest/Contents/MacOS/CloudflareStatusBarPackageTests \
		-instr-profile=.build/debug/codecov/default.profdata -ignore-filename-regex='Tests|\.build'

# Build cfsync and copy it to ~/.local/bin (the path used in the cron line).
install-cfsync: build
	mkdir -p $(BIN_DIR)
	cp .build/release/cfsync $(BIN_DIR)/cfsync
	$(BIN_DIR)/cfsync migrate
	@echo "✓ cfsync installed at $(BIN_DIR)/cfsync"

# Print the crontab line (does not modify your crontab).
cron-line:
	@echo '*/5 * * * * $(BIN_DIR)/cfsync sync >> $$HOME/Library/Logs/cfsync.log 2>&1'

clean:
	swift package clean
