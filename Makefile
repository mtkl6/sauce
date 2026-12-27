BLOOD ?= blood
BUILD := build
APP := $(BUILD)/Sauce.app
NATIVE := mac/Preferences.m mac/Manager.m
FLAGS := -fobjc-arc -Wall -Wextra -Werror -Imac -I$(BUILD) -mmacosx-version-min=27.0
OBJECTS := $(BUILD)/Preferences.o $(BUILD)/Manager.o
SWIFT := xcrun swiftc -swift-version 5 -target arm64-apple-macos27.0 -parse-as-library
SOURCES := $(wildcard mac/*.swift)

.PHONY: app test run
app: $(APP)/Contents/MacOS/Sauce

$(BUILD):
	mkdir -p $@

$(BUILD)/sauce.a: package.blood $(wildcard *.blood) | $(BUILD)
	$(BLOOD) build sauce --emit staticlib --emit-header $(BUILD)/sauce.h -o $@

$(BUILD)/%.o: mac/%.m mac/Preferences.h mac/Manager.h $(BUILD)/sauce.a
	xcrun clang $(FLAGS) -O2 -c $< -o $@

$(BUILD)/Sauce.icns: mac/Mark.swift | $(BUILD)
	$(SWIFT) -D BUILD_ICON $< -o $(BUILD)/render-icon
	$(BUILD)/render-icon $(BUILD)/Sauce.iconset
	iconutil -c icns $(BUILD)/Sauce.iconset -o $@

$(APP)/Contents/MacOS/Sauce: $(SOURCES) $(OBJECTS) $(BUILD)/sauce.a $(BUILD)/Sauce.icns mac/Info.plist Makefile
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp mac/Info.plist $(APP)/Contents/Info.plist
	cp $(BUILD)/Sauce.icns $(APP)/Contents/Resources/
	$(SWIFT) -O -I$(BUILD) -import-objc-header mac/Manager.h $(SOURCES) $(OBJECTS) $(BUILD)/sauce.a -o $@
	codesign --force --sign - --timestamp=none $(APP)
	codesign --verify --strict $(APP)

run: app
	open $(APP)

test: $(BUILD)/sauce.a $(OBJECTS)
	$(BLOOD) test
	xcrun clang $(FLAGS) -O2 tests/Preferences.m $(OBJECTS) $(BUILD)/sauce.a -framework Foundation -o $(BUILD)/preferences-test
	$(BUILD)/preferences-test
	$(SWIFT) -D TEST_VIEWS -I$(BUILD) -import-objc-header mac/Manager.h $(SOURCES) tests/AppTests.swift $(OBJECTS) $(BUILD)/sauce.a -o $(BUILD)/app-tests
	$(BUILD)/app-tests
