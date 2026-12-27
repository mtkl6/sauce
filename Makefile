BLOOD ?= blood
BUILD := build
DEPLOYMENT := 27.0
APP := $(BUILD)/Sauce.app
NATIVE := mac/Preferences.m mac/Manager.m
FLAGS := -fobjc-arc -Wall -Wextra -Werror -Imac -I$(BUILD) -mmacosx-version-min=$(DEPLOYMENT)
OBJECTS := $(BUILD)/Preferences.o $(BUILD)/Manager.o
SWIFT := xcrun swiftc -swift-version 5 -target arm64-apple-macos$(DEPLOYMENT) -parse-as-library
SOURCES := $(wildcard mac/*.swift)

ifdef SPARKLE_DIR
UPDATE_FLAGS := -D RELEASE -F$(SPARKLE_DIR) -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks
# Release signing happens in scripts/release.sh.
CODE_SIGN_IDENTITY ?= -
else
# An ad hoc signature ties Accessibility approval to one exact build.
# Keep the local app's designated requirement stable across recompiles.
CODE_SIGN_IDENTITY ?= $(shell security find-identity -v -p codesigning | awk '/"Apple Development:/ {found=1} END {print found ? "Apple Development" : "-"}')
endif

.PHONY: app test test-layout test-signing run
app: $(APP)/Contents/MacOS/Sauce

$(BUILD):
	mkdir -p $@

$(BUILD)/sauce.a: package.blood $(wildcard *.blood) | $(BUILD)
	$(BLOOD) build sauce --release --opt 3 --emit staticlib --emit-header $(BUILD)/sauce.h -o $@

$(BUILD)/%.o: mac/%.m mac/Preferences.h mac/Manager.h $(BUILD)/sauce.a
	xcrun clang $(FLAGS) -O2 -c $< -o $@

$(BUILD)/Sauce.icns: mac/Mark.swift | $(BUILD)
	$(SWIFT) -D BUILD_ICON $< -o $(BUILD)/render-icon
	$(BUILD)/render-icon $(BUILD)/Sauce.iconset
	iconutil -c icns $(BUILD)/Sauce.iconset -o $@

$(APP)/Contents/MacOS/Sauce: $(SOURCES) $(OBJECTS) $(BUILD)/sauce.a $(BUILD)/Sauce.icns mac/Info.plist LICENSE Makefile
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp mac/Info.plist $(APP)/Contents/Info.plist
	cp $(BUILD)/Sauce.icns LICENSE $(APP)/Contents/Resources/
	$(SWIFT) -O $(UPDATE_FLAGS) -I$(BUILD) -import-objc-header mac/Manager.h $(SOURCES) $(OBJECTS) $(BUILD)/sauce.a -o $@
ifdef SPARKLE_DIR
	mkdir -p $(APP)/Contents/Frameworks
	ditto $(SPARKLE_DIR)/Sparkle.framework $(APP)/Contents/Frameworks/Sparkle.framework
endif
	@codesign --force --sign "$(CODE_SIGN_IDENTITY)" --timestamp=none "$(APP)"
	codesign --verify --strict $(APP)

test-signing: app
	@set -eu; \
	dir=$$(mktemp -d "$$TMPDIR/sauce-sign.XXXXXXXX"); \
	trap 'find "$$dir" -depth -delete' EXIT; \
	copy="$$dir/Sauce.app"; \
	ditto "$(APP)" "$$copy"; \
	req=$$(codesign -d -r- "$$copy" 2>&1 | sed -n 's/^.*designated => //p'); \
	test -n "$$req"; \
	plutil -replace CFBundleVersion -string 2 "$$copy/Contents/Info.plist"; \
	codesign --force --sign "$(CODE_SIGN_IDENTITY)" --timestamp=none "$$copy"; \
	codesign --verify --strict --deep -R="$$req" "$$copy"; \
	echo "Updated Sauce matches the previous build’s signing requirement."

run: app
	open $(APP)

test-layout: $(BUILD)/sauce.a $(OBJECTS)
	$(BLOOD) test
	xcrun clang $(FLAGS) -O2 tests/Preferences.m $(OBJECTS) $(BUILD)/sauce.a -framework Foundation -o $(BUILD)/preferences-test
	$(BUILD)/preferences-test

test: test-layout
	$(SWIFT) -D TEST_VIEWS -I$(BUILD) -import-objc-header mac/Manager.h $(SOURCES) tests/AppTests.swift $(OBJECTS) $(BUILD)/sauce.a -o $(BUILD)/app-tests
	$(BUILD)/app-tests
