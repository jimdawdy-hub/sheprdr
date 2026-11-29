.PHONY: test test-companion companion-trial

SWIFT ?= swift
SWIFT_FLAGS ?=
COMPANION_BUILD_DIR ?= app/.build/companion

ifeq ($(shell uname -s),Darwin)
test: test-companion
endif

test:
	cd cliphub && go test ./...

test-companion:
	$(SWIFT) test --package-path app --disable-xctest $(SWIFT_FLAGS)

companion-trial:
	$(SWIFT) build --package-path app --product SheprdrCompanion $(SWIFT_FLAGS)
	mkdir -p "$(COMPANION_BUILD_DIR)"
	cp "$$($(SWIFT) build --package-path app --show-bin-path $(SWIFT_FLAGS))/SheprdrCompanion" "$(COMPANION_BUILD_DIR)/SheprdrCompanion"
