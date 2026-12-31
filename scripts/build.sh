#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=13.0
export CARGO_TARGET_DIR="$PWD/ui/target"
cargo build --release --locked --manifest-path ui/Cargo.toml
# The archive is linked externally. Make SwiftPM notice archive-only changes too.
if [ ! -e .build/ostata-linked ] || [ "$CARGO_TARGET_DIR/release/libostata_ui.a" -nt .build/ostata-linked ]; then
    mkdir -p .build
    touch app/App/Entry.swift
fi
swift build -c release
bin="$(swift build -c release --show-bin-path)"
touch .build/ostata-linked
bundle="$PWD/dist/OstataMenu.app"
resources="$bundle/Contents/Resources"
mkdir -p "$bundle/Contents/MacOS" "$resources" .build/AppIcon.iconset
cp app/Info.plist "$bundle/Contents/Info.plist"
install -m 755 "$bin/OstataMenu" "$bundle/Contents/MacOS/OstataMenu"
if [ ! -e .build/AppIcon.icns ] || [ scripts/icon.swift -nt .build/AppIcon.icns ]; then
    xcrun swift scripts/icon.swift "$PWD/.build/AppIcon.iconset"
    iconutil -c icns .build/AppIcon.iconset -o .build/AppIcon.icns
fi
cp .build/AppIcon.icns "$resources/AppIcon.icns"
cp ui/licenses/CPUI-* "$resources/"
codesign --force --sign - --identifier local.ostata.OstataMenu "$bundle"
codesign --verify --strict "$bundle"
echo "$bundle"
