.PHONY: test test-companion companion-trial

SWIFTC ?= swiftc
SWIFT_FLAGS ?= -target x86_64-apple-macosx14.0
COMPANION_BUILD_DIR ?= app/.build/companion
COMPANION_SHELL := app/Sheprdr/Shell

ifeq ($(shell uname -s),Darwin)
test: test-companion
endif

test:
	cd cliphub && go test ./...

test-companion:
	mkdir -p "$(COMPANION_BUILD_DIR)"
	$(SWIFTC) $(SWIFT_FLAGS) $(COMPANION_SHELL)/CompanionWindow.swift app/Tests/CompanionWindowTests.swift -o "$(COMPANION_BUILD_DIR)/window-tests"
	"$(COMPANION_BUILD_DIR)/window-tests"

companion-trial:
	mkdir -p "$(COMPANION_BUILD_DIR)"
	$(SWIFTC) $(SWIFT_FLAGS) $(COMPANION_SHELL)/CompanionWindow.swift $(COMPANION_SHELL)/CompanionTrial.swift -o "$(COMPANION_BUILD_DIR)/SheprdrCompanion"
