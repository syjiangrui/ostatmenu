#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=13.0
export CARGO_TARGET_DIR="$PWD/ui/target"
cargo build --release --locked --manifest-path ui/Cargo.toml
# The archive is linked externally. Make SwiftPM notice archive-only changes too.
if [ ! -e .build/ostatmenu-linked ] || [ "$CARGO_TARGET_DIR/release/libostatmenu_ui.a" -nt .build/ostatmenu-linked ]; then
    mkdir -p .build
    touch app/App/Entry.swift
fi
swift build -c release
bin="$(swift build -c release --show-bin-path)"
touch .build/ostatmenu-linked
bundle="$PWD/dist/ostatmenu.app"
resources="$bundle/Contents/Resources"
mkdir -p "$bundle/Contents/MacOS" "$resources" .build/AppIcon.iconset
cp app/Info.plist "$bundle/Contents/Info.plist"
install -m 755 "$bin/ostatmenu" "$bundle/Contents/MacOS/ostatmenu"
if [ ! -e .build/AppIcon.icns ] || [ scripts/icon.swift -nt .build/AppIcon.icns ]; then
    xcrun swift scripts/icon.swift "$PWD/.build/AppIcon.iconset"
    iconutil -c icns .build/AppIcon.iconset -o .build/AppIcon.icns
fi
cp .build/AppIcon.icns "$resources/AppIcon.icns"
cp ui/licenses/CPUI-* "$resources/"
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
echo "$bundle"
