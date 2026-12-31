#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET=13.0
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/target}"
cargo build --locked --release
lib="$CARGO_TARGET_DIR/release/libostatmenu_spike.a"
mkdir -p output
xcrun swiftc -O -parse-as-library -target "$(uname -m)-apple-macosx$MACOSX_DEPLOYMENT_TARGET" \
    -import-objc-header Bridge.h Metrics.swift Host.swift "$lib" \
    -framework AppKit -framework IOKit -framework UniformTypeIdentifiers -framework CoreText \
    -framework ApplicationServices -framework CoreVideo -framework Carbon -framework QuartzCore \
    -framework IOSurface -liconv -o output/probe
cd output
./probe "$@"
