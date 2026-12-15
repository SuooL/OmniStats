# OmniStats — Apple Silicon menu-bar thermal/fan monitor with fan control.
# Requires only the Command Line Tools (clang + swiftc); full Xcode not needed.

APP        := OmniStats
HELPER     := omnistats-smcd
NETTOP     := omnistats-nettop
CLEANER    := omnistats-cleaner
BUILD      := build
DIST       := dist
SRC        := src

CLANG      := clang
XCODE_SWIFTC := /Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc
XCODE_SDK    := /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk
DEFAULT_SWIFTC := $(shell if printf '' | swiftc -module-cache-path "$${TMPDIR:-/tmp}/omnistats-swiftcheck" -typecheck - >/dev/null 2>&1; then echo "swiftc"; \
  elif [ -x "$(XCODE_SWIFTC)" ] && [ -d "$(XCODE_SDK)" ]; then echo "$(XCODE_SWIFTC) -sdk $(XCODE_SDK)"; \
  else echo "swiftc"; fi)
SWIFTC     ?= $(DEFAULT_SWIFTC)
SWIFT_EXTRA_FLAGS ?=
OBJC_FLAGS := -fobjc-arc -mmacosx-version-min=13.0
C_FRAMEWORKS := -framework Foundation -framework IOKit -framework CoreFoundation
SWIFT_FRAMEWORKS := -framework Cocoa -framework IOKit -framework CoreFoundation
# Without an explicit target, swiftc builds for the host OS (e.g. macOS 26), and
# the binary then refuses to launch on older systems despite LSMinimumSystemVersion.
SWIFT_TARGET := -target arm64-apple-macos13.0

# Code signing. The default "-" signs ad-hoc, which is fine for development and
# CI, but macOS ties privacy grants to that exact build. Releases sign with one
# fixed certificate so grants and the helper's client check survive updates:
#   make dmg SIGN_ID="OmniStats Release"     (see CONTRIBUTING → Release signing)
SIGN_ID    ?= -
CODESIGN   := codesign --force --sign "$(SIGN_ID)" --timestamp=none

# --- Sparkle auto-update framework (fetched at build, not committed) ---
# Pinned version + checksum; the tarball also carries the bin/ tools (generate_appcast,
# sign_update, generate_keys) that CI uses to sign the appcast.
SPARKLE_VER := 2.9.5
SPARKLE_SHA := 015336b601493e05c237964954bff6191370003d94edefe663724c88840d73cc
SPARKLE_URL := https://github.com/sparkle-project/Sparkle/releases/download/$(SPARKLE_VER)/Sparkle-$(SPARKLE_VER).tar.xz
SPARKLE_DIR := $(BUILD)/sparkle
SPARKLE_FW  := $(SPARKLE_DIR)/Sparkle.framework

.PHONY: all app helper bundle dmg clean install uninstall run test test-logic test-runtime ui-snapshots icon sparkle

all: bundle helper

$(BUILD):
	@mkdir -p $(BUILD)

# --- C/ObjC objects for the Swift app ---
$(BUILD)/sensors.o: $(SRC)/sensors.m $(SRC)/sensors.h $(SRC)/smc.h | $(BUILD)
	$(CLANG) $(OBJC_FLAGS) -c $(SRC)/sensors.m -o $@

$(BUILD)/control.o: $(SRC)/control.m $(SRC)/control.h | $(BUILD)
	$(CLANG) $(OBJC_FLAGS) -c $(SRC)/control.m -o $@

# --- Sparkle framework: download + verify checksum + extract ---
$(SPARKLE_FW): | $(BUILD)
	@echo "Fetching Sparkle $(SPARKLE_VER)…"
	@mkdir -p $(SPARKLE_DIR)
	@curl -sL -o $(BUILD)/sparkle.tar.xz "$(SPARKLE_URL)"
	@echo "$(SPARKLE_SHA)  $(BUILD)/sparkle.tar.xz" | shasum -a 256 -c -
	@tar -xJf $(BUILD)/sparkle.tar.xz -C $(SPARKLE_DIR)
	@touch $(SPARKLE_FW)

sparkle: $(SPARKLE_FW)

# --- SwiftUI menu-bar app binary ---
SWIFT_SRCS := $(wildcard $(SRC)/*.swift)
$(BUILD)/$(APP): $(SWIFT_SRCS) $(BUILD)/sensors.o $(BUILD)/control.o $(SRC)/bridge.h $(SPARKLE_FW) | $(BUILD)
	$(SWIFTC) -O $(SWIFT_TARGET) $(SWIFT_EXTRA_FLAGS) -parse-as-library $(SWIFT_SRCS) \
	  $(BUILD)/sensors.o $(BUILD)/control.o \
	  -import-objc-header $(SRC)/bridge.h \
	  -F $(SPARKLE_DIR) -framework Sparkle \
	  $(SWIFT_FRAMEWORKS) \
	  -Xlinker -rpath -Xlinker @executable_path/../Frameworks -o $@

app: $(BUILD)/$(APP)

# --- Privileged helper daemon ---
$(BUILD)/$(HELPER): $(SRC)/smcd.m $(SRC)/smc.h | $(BUILD)
	$(CLANG) $(OBJC_FLAGS) $(SRC)/smcd.m -framework Foundation -framework IOKit -framework Security -o $@

helper: $(BUILD)/$(HELPER)

# Unprivileged, event-driven lifetime supervisor for the network reader.
$(BUILD)/$(NETTOP): $(SRC)/nettop-runner.c | $(BUILD)
	$(CLANG) -O2 -Wall -Wextra -Werror -mmacosx-version-min=13.0 $< -o $@

# One-shot, administrator-authorized mover for an uninstalled app's system files.
$(BUILD)/$(CLEANER): $(SRC)/cleaner.c | $(BUILD)
	$(CLANG) -O2 -Wall -Wextra -Werror -mmacosx-version-min=13.0 $< -o $@

# --- .app bundle (signed with SIGN_ID; ad-hoc by default) ---
# The privileged helper + LaunchDaemon plist are embedded in Contents/Resources so
# the app can self-install them via a single native admin prompt (no Terminal needed).
# The helper must carry the same certificate as the app: it derives its client
# check from its own signature.
bundle: $(BUILD)/$(APP) $(BUILD)/$(HELPER) $(BUILD)/$(NETTOP) $(BUILD)/$(CLEANER) $(SPARKLE_FW) packaging/Info.plist packaging/com.omnistats.smcd.plist
	@rm -rf $(DIST)/$(APP).app
	@mkdir -p $(DIST)/$(APP).app/Contents/MacOS $(DIST)/$(APP).app/Contents/Resources $(DIST)/$(APP).app/Contents/Frameworks
	@cp packaging/Info.plist $(DIST)/$(APP).app/Contents/Info.plist
	@cp $(BUILD)/$(APP) $(DIST)/$(APP).app/Contents/MacOS/$(APP)
	@cp $(BUILD)/$(HELPER) $(DIST)/$(APP).app/Contents/Resources/$(HELPER)
	@$(CODESIGN) $(DIST)/$(APP).app/Contents/Resources/$(HELPER)
	@cp $(BUILD)/$(NETTOP) $(DIST)/$(APP).app/Contents/Resources/$(NETTOP)
	@$(CODESIGN) $(DIST)/$(APP).app/Contents/Resources/$(NETTOP)
	@cp $(BUILD)/$(CLEANER) $(DIST)/$(APP).app/Contents/Resources/$(CLEANER)
	@$(CODESIGN) $(DIST)/$(APP).app/Contents/Resources/$(CLEANER)
	@cp packaging/com.omnistats.smcd.plist $(DIST)/$(APP).app/Contents/Resources/com.omnistats.smcd.plist
	@[ -f icons/AppIcon.icns ] && cp icons/AppIcon.icns $(DIST)/$(APP).app/Contents/Resources/AppIcon.icns || echo "warn: icons/AppIcon.icns missing (run tools/gen-icon.sh)"
	@# Embed Sparkle (ditto preserves the framework's symlinks + its existing signature).
	@ditto $(SPARKLE_FW) $(DIST)/$(APP).app/Contents/Frameworks/Sparkle.framework
	@# Sign the outer app; Sparkle keeps its own signature (no hardened runtime
	@# here, so a differently-signed framework still loads).
	@$(CODESIGN) $(DIST)/$(APP).app
	@codesign --verify --deep --strict $(DIST)/$(APP).app
	@echo "Built $(DIST)/$(APP).app"

run: bundle
	@open $(DIST)/$(APP).app

# --- app icon (regenerate icons/AppIcon.icns from tools/make-icon.swift) ---
icon:
	@bash tools/gen-icon.sh

# --- distributable .dmg (drag-to-Applications) ---
dmg: bundle
	@rm -f $(DIST)/$(APP).dmg
	@STAGING=$$(mktemp -d); \
	 cp -R $(DIST)/$(APP).app "$$STAGING/"; \
	 ln -s /Applications "$$STAGING/Applications"; \
	 hdiutil create -volname "$(APP)" -srcfolder "$$STAGING" -ov -format UDZO "$(DIST)/$(APP).dmg" >/dev/null; \
	 rm -rf "$$STAGING"; \
	 echo "Built $(DIST)/$(APP).dmg"

# --- helper install / uninstall (need sudo) ---
install: helper
	@bash packaging/install-helper.sh $(BUILD)/$(HELPER)

uninstall:
	@bash packaging/uninstall-helper.sh

# --- CLI smoke test for the sensor/control layer (no GUI) ---
test: $(BUILD)/sensors.o $(BUILD)/control.o
	@$(CLANG) $(OBJC_FLAGS) $(SRC)/clitest.m $(BUILD)/sensors.o $(BUILD)/control.o \
	  $(C_FRAMEWORKS) -o $(BUILD)/clitest
	@$(BUILD)/clitest

# AppKit regression checks with simulated sensors; requires a logged-in desktop.
$(BUILD)/hardware_stubs.o: tests/hardware_stubs.c tests/hardware_stubs.h $(SRC)/sensors.h $(SRC)/control.h | $(BUILD)
	$(CLANG) -mmacosx-version-min=13.0 -I $(SRC) -c $< -o $@

$(BUILD)/runtime-tests: $(filter-out $(SRC)/OmniStatsApp.swift,$(SWIFT_SRCS)) tests/RuntimeTests.swift $(BUILD)/hardware_stubs.o $(SRC)/bridge.h $(SPARKLE_FW) | $(BUILD)
	$(SWIFTC) -O $(SWIFT_TARGET) $(SWIFT_EXTRA_FLAGS) -parse-as-library $(filter-out $(SRC)/OmniStatsApp.swift,$(SWIFT_SRCS)) tests/RuntimeTests.swift \
	  $(BUILD)/hardware_stubs.o -import-objc-header $(SRC)/bridge.h \
	  -F $(SPARKLE_DIR) -framework Sparkle $(SWIFT_FRAMEWORKS) \
	  -Xlinker -rpath -Xlinker $(abspath $(SPARKLE_DIR)) -o $@

test-runtime: $(BUILD)/runtime-tests $(BUILD)/$(NETTOP)
	@$(BUILD)/runtime-tests

# Every Settings page per language and theme, for UI review; requires a logged-in desktop.
# Its own identifier (never the app's preferences), with the app's version shown in About.
$(BUILD)/ui-snapshots-Info.plist: packaging/Info.plist | $(BUILD)
	@rm -f $@ && plutil -create xml1 $@
	@plutil -insert CFBundleIdentifier -string io.github.suool.omnistats.snapshots $@
	@plutil -insert CFBundleShortVersionString -string "$$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' $<)" $@

$(BUILD)/ui-snapshots-tool: $(filter-out $(SRC)/OmniStatsApp.swift,$(SWIFT_SRCS)) tests/UISnapshots.swift $(BUILD)/hardware_stubs.o $(BUILD)/ui-snapshots-Info.plist $(SRC)/bridge.h $(SPARKLE_FW) | $(BUILD)
	$(SWIFTC) -O $(SWIFT_TARGET) $(SWIFT_EXTRA_FLAGS) -parse-as-library $(filter-out $(SRC)/OmniStatsApp.swift,$(SWIFT_SRCS)) tests/UISnapshots.swift \
	  $(BUILD)/hardware_stubs.o -import-objc-header $(SRC)/bridge.h \
	  -F $(SPARKLE_DIR) -framework Sparkle $(SWIFT_FRAMEWORKS) \
	  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker $(BUILD)/ui-snapshots-Info.plist \
	  -Xlinker -rpath -Xlinker $(abspath $(SPARKLE_DIR)) -o $@

ui-snapshots: $(BUILD)/ui-snapshots-tool
	@OMNISTATS_SNAPSHOT_DIR=$(BUILD)/ui-snapshots $(BUILD)/ui-snapshots-tool

$(BUILD)/logic-tests: $(filter-out $(SRC)/OmniStatsApp.swift,$(SWIFT_SRCS)) tests/LogicTests.swift tests/test_bridge.h tests/hardware_stubs.h $(BUILD)/hardware_stubs.o $(SPARKLE_FW) | $(BUILD)
	$(SWIFTC) -O $(SWIFT_TARGET) $(SWIFT_EXTRA_FLAGS) -parse-as-library $(filter-out $(SRC)/OmniStatsApp.swift,$(SWIFT_SRCS)) tests/LogicTests.swift \
	  $(BUILD)/hardware_stubs.o -import-objc-header tests/test_bridge.h \
	  -F $(SPARKLE_DIR) -framework Sparkle $(SWIFT_FRAMEWORKS) \
	  -Xlinker -rpath -Xlinker $(abspath $(SPARKLE_DIR)) -o $@

$(BUILD)/helper-safety-tests: tests/helper_safety_tests.m $(SRC)/smcd.m | $(BUILD)
	$(CLANG) $(OBJC_FLAGS) tests/helper_safety_tests.m -framework Foundation -framework IOKit -framework Security -o $@

$(BUILD)/cleaner-tests: tests/cleaner_tests.c $(SRC)/cleaner.c | $(BUILD)
	$(CLANG) -Wall -Wextra -mmacosx-version-min=13.0 tests/cleaner_tests.c -o $@

$(BUILD)/control-transport-tests: tests/control_transport_tests.m $(SRC)/control.m $(SRC)/control.h | $(BUILD)
	$(CLANG) $(OBJC_FLAGS) tests/control_transport_tests.m -framework Foundation -o $@

test-logic: $(BUILD)/logic-tests $(BUILD)/helper-safety-tests $(BUILD)/control-transport-tests $(BUILD)/cleaner-tests $(BUILD)/$(NETTOP)
	@$(BUILD)/logic-tests
	@$(BUILD)/helper-safety-tests
	@$(BUILD)/control-transport-tests
	@$(BUILD)/cleaner-tests
	@python3 tests/nettop_lifecycle_tests.py $(BUILD)/$(NETTOP)

clean:
	@rm -rf $(BUILD) $(DIST)
	@echo "cleaned"
