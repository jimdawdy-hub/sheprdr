.PHONY: test test-companion test-native test-native-frame test-native-media test-native-rdp test-native-moonlight native-deps native-sdk native-xcframeworks companion-trial package-mac package-linux

SWIFT ?= swift
SWIFT_FLAGS ?=
GO ?= go
PYTHON ?= python3
COMPANION_BUILD_DIR ?= app/.build/companion
FRAME_BUILD_DIR ?= bridges/frame-buffer/build
MEDIA_BUILD_DIR ?= bridges/media-bridge/build
RDP_BUILD_DIR ?= bridges/freerdp-bridge/build
MOONLIGHT_BUILD_DIR ?= bridges/moonlight-bridge/build
RDP_PREFIX ?= $(CURDIR)/vendor/build/freerdp-prefix
RDP_OPENSSL_HEADERS ?= $(CURDIR)/vendor/build/openssl-include
XCFRAMEWORK_DIR ?= $(CURDIR)/vendor/xcframeworks
MAC_APP ?= $(CURDIR)/app/.build/Sheprdr.app
LINUX_HELPER ?= $(CURDIR)/cliphub/bin/cliphub-linux

ifeq ($(shell uname -s),Darwin)
test: test-companion
endif

test: test-native-frame test-native-media
	cd cliphub && $(GO) test ./...

test-native-frame:
	cmake -S bridges/frame-buffer -B "$(FRAME_BUILD_DIR)"
	cmake --build "$(FRAME_BUILD_DIR)"
	ctest --test-dir "$(FRAME_BUILD_DIR)" --output-on-failure --no-tests=error

test-native-media:
	cmake -S bridges/media-bridge -B "$(MEDIA_BUILD_DIR)"
	cmake --build "$(MEDIA_BUILD_DIR)"
	ctest --test-dir "$(MEDIA_BUILD_DIR)" --output-on-failure --no-tests=error

native-deps:
	bash scripts/build-deps.sh

define with-openssl
if [ -z "$$OPENSSL_ROOT_DIR" ] && [ -L "$(RDP_OPENSSL_HEADERS)/openssl" ]; then \
	sheprdr_openssl_include=$$(readlink "$(RDP_OPENSSL_HEADERS)/openssl"); \
	export OPENSSL_ROOT_DIR="$${sheprdr_openssl_include%/include/openssl}"; \
fi; if [ -n "$$OPENSSL_ROOT_DIR" ]; then \
	export PKG_CONFIG_PATH="$$OPENSSL_ROOT_DIR/lib/pkgconfig$${PKG_CONFIG_PATH:+:$$PKG_CONFIG_PATH}"; \
fi; $(1)
endef

test-native-rdp:
	@$(call with-openssl,cmake -U '*OPENSSL*' -S bridges/freerdp-bridge -B "$(RDP_BUILD_DIR)" \
		-DSHEPRDR_OPENSSL_HEADERS="$(RDP_OPENSSL_HEADERS)" -DCMAKE_PREFIX_PATH="$(RDP_PREFIX)")
	cmake --build "$(RDP_BUILD_DIR)"
	ctest --test-dir "$(RDP_BUILD_DIR)" --output-on-failure --no-tests=error

test-native-moonlight:
	@$(call with-openssl,cmake -U '*OPENSSL*' -U '*OPUS*' -S bridges/moonlight-bridge -B "$(MOONLIGHT_BUILD_DIR)" \
		-DSHEPRDR_OPENSSL_HEADERS="$(RDP_OPENSSL_HEADERS)")
	cmake --build "$(MOONLIGHT_BUILD_DIR)"
	ctest --test-dir "$(MOONLIGHT_BUILD_DIR)" --output-on-failure --no-tests=error

native-sdk: test-native-rdp test-native-moonlight
	cmake --install "$(RDP_BUILD_DIR)" --prefix "$(RDP_PREFIX)"
	cmake --install "$(MOONLIGHT_BUILD_DIR)" --prefix "$(RDP_PREFIX)"

native-xcframeworks: native-sdk
	$(PYTHON) scripts/package-mac.py --prefix "$(RDP_PREFIX)" xcframeworks "$(XCFRAMEWORK_DIR)"

# SwiftPM can reuse Swift callers compiled against an older C struct layout.
# Expand after staging, using only header contents so archive changes just relink.
NATIVE_HEADER_FLAGS = -Xcc -DSHEPRDR_NATIVE_HEADERS_$(firstword $(shell \
	for header in "$(XCFRAMEWORK_DIR)"/Sheprdr-*.xcframework/*/Headers/*.h; do \
		if test -f "$$header"; then cksum < "$$header"; fi; \
	done | cksum))

# SwiftPM tracks the pkg-config flags but misses changes to the static archives.
# Relink the generated products while retaining the compiled Swift objects.
# Only forward output location options to swift build. Test filters belong to swift test.
define prepare-native-link
set --; take_value=; \
for arg in $(SWIFT_FLAGS); do \
	if [ -n "$$take_value" ]; then set -- "$$@" "$$arg"; take_value=; continue; fi; \
	case "$$arg" in \
		--scratch-path|--build-path|--triple|--arch|--configuration|-c) set -- "$$@" "$$arg"; take_value=1 ;; \
		--scratch-path=*|--build-path=*|--triple=*|--arch=*|--configuration=*) set -- "$$@" "$$arg" ;; \
	esac; \
done; \
bin_dir=$$($(SWIFT) build --package-path app -c $(1) --show-bin-path "$$@") && \
	test -n "$$bin_dir" && rm -f "$$bin_dir/SheprdrCompanion"
endef

test-native: native-xcframeworks test-native-frame test-native-media
	@$(call with-openssl,export SHEPRDR_NATIVE_SDK=1; \
		export PKG_CONFIG_PATH="$(XCFRAMEWORK_DIR)/pkgconfig:$(RDP_PREFIX)/lib/pkgconfig$${PKG_CONFIG_PATH:+:$$PKG_CONFIG_PATH}"; \
		$(call prepare-native-link,debug) && \
		rm -f "$$bin_dir/SheprdrPackageTests.xctest/Contents/MacOS/SheprdrPackageTests" && \
		$(SWIFT) test --package-path app --disable-xctest $(NATIVE_HEADER_FLAGS) \
			-Xlinker -rpath -Xlinker "$(RDP_PREFIX)/lib" $(SWIFT_FLAGS))

package-mac: native-xcframeworks
	mkdir -p "$(CURDIR)/cliphub/bin"
	cd cliphub && MACOSX_DEPLOYMENT_TARGET=14.0 GOOS=darwin CGO_ENABLED=1 \
		$(GO) build -trimpath -o bin/cliphub-mac ./cmd/cliphub-mac
	@$(call with-openssl,export SHEPRDR_NATIVE_SDK=1; \
		export PKG_CONFIG_PATH="$(XCFRAMEWORK_DIR)/pkgconfig:$(RDP_PREFIX)/lib/pkgconfig$${PKG_CONFIG_PATH:+:$$PKG_CONFIG_PATH}"; \
		$(call prepare-native-link,release) && \
		$(SWIFT) build --package-path app -c release --product SheprdrCompanion \
			$(NATIVE_HEADER_FLAGS) -Xlinker -headerpad_max_install_names $(SWIFT_FLAGS) && \
		$(PYTHON) scripts/package-mac.py --prefix "$(RDP_PREFIX)" bundle "$(MAC_APP)" \
			"$$bin_dir/SheprdrCompanion" "$(CURDIR)/cliphub/bin/cliphub-mac" "$(CURDIR)/app/.build/checkouts/TOMLDecoder" && \
		$(PYTHON) scripts/tests/test_package_mac.py "$(MAC_APP)" --linked "$$bin_dir/SheprdrCompanion" "$(XCFRAMEWORK_DIR)")

package-linux:
	mkdir -p "$$(dirname "$(LINUX_HELPER)")"
	cd cliphub && GOOS=linux GOARCH=amd64 CGO_ENABLED=1 \
		$(GO) build -trimpath -o "$(LINUX_HELPER)" ./cmd/cliphub-linux

test-companion:
	$(SWIFT) test --package-path app --disable-xctest $(SWIFT_FLAGS)

companion-trial:
	$(SWIFT) build --package-path app --product SheprdrCompanion $(SWIFT_FLAGS)
	mkdir -p "$(COMPANION_BUILD_DIR)"
	cp "$$($(SWIFT) build --package-path app --show-bin-path $(SWIFT_FLAGS))/SheprdrCompanion" "$(COMPANION_BUILD_DIR)/SheprdrCompanion"
