export MACOSX_DEPLOYMENT_TARGET := 13.0
export CARGO_TARGET_DIR := target
APP := target/Muesli.app
BIN := $(APP)/Contents/MacOS/Muesli
LIB := target/debug/libmuesli_ffi.a
GEN := target/generated

.PHONY: build run test test-capture test-long
build:
	cargo build --locked -p muesli-ffi --lib
	cargo run --locked --features bindgen -p muesli-ffi --bin uniffi-bindgen -- \
		generate --library $(LIB) --language swift --out-dir $(GEN) --no-format
	mkdir -p $(APP)/Contents/MacOS
	cp apps/macos/Info.plist $(APP)/Contents/
	xcrun swiftc -parse-as-library apps/macos/*.swift $(GEN)/muesli_ffi.swift \
		-Xcc -fmodule-map-file=$(GEN)/muesli_ffiFFI.modulemap $(LIB) -o $(BIN)
	codesign --force --sign - $(APP)

run: build
	open $(APP)

test: build test-capture
	cargo test --locked --workspace
	codesign --verify --strict $(APP)
	test "$$($(BIN) --version)" = "$$(awk -F '"' '/^version =/ {print $$2}' Cargo.toml)"

test-capture test-long:
	mkdir -p target
	xcrun swiftc apps/macos/Capture.swift apps/macos/Tracks.swift apps/macos/tests/CaptureTests.swift -o target/capture-tests
	target/capture-tests $(if $(filter test-long,$@),--long)
