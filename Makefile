export MACOSX_DEPLOYMENT_TARGET := 13.0
.DEFAULT_GOAL := build
export CARGO_TARGET_DIR := target
export PATH := $(CURDIR)/target/build-tools/cmake/data/bin:$(PATH)
APP := target/Muesli.app
BIN := $(APP)/Contents/MacOS/Muesli
RUST_PROFILE := debug
LIB := $(CARGO_TARGET_DIR)/$(RUST_PROFILE)/libmuesli_ffi.a
GEN := target/generated
SWIFTC := xcrun swiftc -target $(shell uname -m)-apple-macosx$(MACOSX_DEPLOYMENT_TARGET)
SWIFT_CORE := $(GEN)/muesli_ffi.swift -Xcc -fmodule-map-file=$(GEN)/muesli_ffiFFI.modulemap \
	$(LIB) -lc++ -lsqlite3 -framework Accelerate -framework Metal
PROVIDERS := apps/macos/ChatGPT.swift apps/macos/ChatCallback.swift apps/macos/ProvidersView.swift apps/macos/SummaryRequest.swift apps/macos/Theme.swift

.PHONY: build run rust test test-capture test-long test-models cmake
cmake:
	@command -v cmake >/dev/null || uv pip install --target target/build-tools cmake==3.31.6

target/AppIcon.icns: icon.svg apps/macos/build-icon.sh
	/bin/sh apps/macos/build-icon.sh "$<" "$@"

rust: cmake
	cargo build --locked -p muesli-ffi --lib $(if $(filter release,$(RUST_PROFILE)),--release)
	cargo run --locked --features bindgen -p muesli-ffi --bin uniffi-bindgen -- \
		generate --library "$(LIB)" --language swift --out-dir "$(GEN)" --no-format

build: rust target/AppIcon.icns
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp LICENSE apps/macos/Notices.txt target/AppIcon.icns $(APP)/Contents/Resources/
	cp apps/macos/Info.plist $(APP)/Contents/
	$(SWIFTC) -parse-as-library apps/macos/*.swift $(SWIFT_CORE) -o $(BIN)
	codesign --force --sign - $(APP)

run: build
	open $(APP)

clean:
	rm -rf target

test: build test-capture
	cargo test --locked --workspace
	$(SWIFTC) apps/macos/LocalModels.swift apps/macos/MeetingsView.swift apps/macos/PlaybackView.swift apps/macos/Echo.swift apps/macos/StickyNote.swift \
		apps/macos/Transcription.swift apps/macos/SummaryReview.swift $(PROVIDERS) apps/macos/tests/LibraryTests.swift $(SWIFT_CORE) -o target/library-tests
	target/library-tests
	$(SWIFTC) $(PROVIDERS) apps/macos/tests/ProviderTests.swift $(SWIFT_CORE) -o target/provider-tests
	target/provider-tests
	test -s $(APP)/Contents/Resources/$$(plutil -extract CFBundleIconFile raw $(APP)/Contents/Info.plist)
	codesign --verify --strict $(APP)
	test "$$($(BIN) --version)" = "$$(awk -F '"' '/^version =/ {print $$2}' Cargo.toml)"

test-capture test-long:
	mkdir -p target
	$(SWIFTC) apps/macos/Capture.swift apps/macos/Tracks.swift apps/macos/tests/CaptureTests.swift -o target/capture-tests
	target/capture-tests $(if $(filter test-long,$@),--long)

test-models: build
	say -o target/fixture.aiff "Today we are testing the local transcription system. The meeting starts tomorrow at ten o'clock."
	afconvert -f caff -d LEI16@48000 -c 1 target/fixture.aiff target/fixture.caf
	$(SWIFTC) apps/macos/LocalModels.swift apps/macos/Echo.swift apps/macos/Transcription.swift \
		apps/macos/tests/TranscriptionTests.swift $(SWIFT_CORE) -o target/transcription-tests
	target/transcription-tests $(MODELS)

dmg:
	STAGE=$$(mktemp -d -t muesli-dmg); \
	echo "Creating DMG in $$STAGE"; \
	ditto builds/Muesli.app "$$STAGE/Muesli.app"; \
	ln -s /Applications "$$STAGE/Applications"; \
	rm -f builds/Muesli.dmg; \
	hdiutil create -volname Muesli -srcfolder "$$STAGE" -format UDZO builds/Muesli.dmg