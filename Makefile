export MACOSX_DEPLOYMENT_TARGET := 13.0
.DEFAULT_GOAL := build
export CARGO_TARGET_DIR := target
export PATH := $(CURDIR)/target/build-tools/cmake/data/bin:$(PATH)
APP := target/Muesli.app
BIN := $(APP)/Contents/MacOS/Muesli
LIB := target/debug/libmuesli_ffi.a
GEN := target/generated
SWIFT_CORE := $(GEN)/muesli_ffi.swift -Xcc -fmodule-map-file=$(GEN)/muesli_ffiFFI.modulemap \
	$(LIB) -lc++ -lsqlite3 -framework Accelerate -framework Metal
PROVIDERS := apps/macos/ChatGPT.swift apps/macos/ChatCallback.swift apps/macos/ProvidersView.swift apps/macos/SummaryRequest.swift apps/macos/Theme.swift

.PHONY: build run test test-capture test-long test-models cmake
cmake:
	@command -v cmake >/dev/null || uv pip install --target target/build-tools cmake==3.31.6

target/AppIcon.icns: icon.svg
	mkdir -p target/AppIcon.iconset
	@set -e; for size in 16 32 128 256 512; do \
		sips -s format png -Z $$size $< --out target/AppIcon.iconset/icon_$${size}x$${size}.png >/dev/null; \
		sips -s format png -Z $$((size * 2)) $< --out target/AppIcon.iconset/icon_$${size}x$${size}@2x.png >/dev/null; \
	done
	iconutil -c icns target/AppIcon.iconset -o $@

build: cmake target/AppIcon.icns
	cargo build --locked -p muesli-ffi --lib
	cargo run --locked --features bindgen -p muesli-ffi --bin uniffi-bindgen -- \
		generate --library $(LIB) --language swift --out-dir $(GEN) --no-format
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp LICENSE apps/macos/Notices.txt target/AppIcon.icns $(APP)/Contents/Resources/
	cp apps/macos/Info.plist $(APP)/Contents/
	xcrun swiftc -parse-as-library apps/macos/*.swift $(SWIFT_CORE) -o $(BIN)
	codesign --force --sign - $(APP)

run: build
	open $(APP)

clean:
	rm -rf target

test: build test-capture
	cargo test --locked --workspace
	xcrun swiftc apps/macos/LocalModels.swift apps/macos/MeetingsView.swift apps/macos/PlaybackView.swift apps/macos/Echo.swift apps/macos/StickyNote.swift \
		apps/macos/Transcription.swift apps/macos/SummaryReview.swift $(PROVIDERS) apps/macos/tests/LibraryTests.swift $(SWIFT_CORE) -o target/library-tests
	target/library-tests
	xcrun swiftc $(PROVIDERS) apps/macos/tests/ProviderTests.swift $(SWIFT_CORE) -o target/provider-tests
	target/provider-tests
	test -s $(APP)/Contents/Resources/$$(plutil -extract CFBundleIconFile raw $(APP)/Contents/Info.plist)
	codesign --verify --strict $(APP)
	test "$$($(BIN) --version)" = "$$(awk -F '"' '/^version =/ {print $$2}' Cargo.toml)"

test-capture test-long:
	mkdir -p target
	xcrun swiftc apps/macos/Capture.swift apps/macos/Tracks.swift apps/macos/tests/CaptureTests.swift -o target/capture-tests
	target/capture-tests $(if $(filter test-long,$@),--long)

test-models: build
	say -o target/fixture.aiff "Today we are testing the local transcription system. The meeting starts tomorrow at ten o'clock."
	afconvert -f caff -d LEI16@48000 -c 1 target/fixture.aiff target/fixture.caf
	xcrun swiftc apps/macos/LocalModels.swift apps/macos/Echo.swift apps/macos/Transcription.swift \
		apps/macos/tests/TranscriptionTests.swift $(SWIFT_CORE) -o target/transcription-tests
	target/transcription-tests $(MODELS)
