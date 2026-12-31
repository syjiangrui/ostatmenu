#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=13.0
export CARGO_TARGET_DIR="$PWD/ui/target"
cargo fmt --manifest-path ui/Cargo.toml -- --check
cargo clippy --locked --release --manifest-path ui/Cargo.toml --no-deps -- -D warnings
cargo test --locked --release --manifest-path ui/Cargo.toml
./scripts/build.sh
mkdir -p .build/verification
OSTATMENU_PREVIEW_DIR="$PWD/.build/verification" swift test -c release
if [[ "${1:-}" == "--smoke" ]]; then
    shift
    app="$PWD/dist/oStatMenu.app/Contents/MacOS/oStatMenu"
    cd .build/verification
    "$app" --verify "$@"
fi
