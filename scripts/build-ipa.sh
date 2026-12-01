#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

LIB_PATH="$ROOT_DIR/rust-core/target/aarch64-apple-ios/release/libiloader_ios_core.a"
if [[ ! -f "$LIB_PATH" || "${REBUILD_RUST:-0}" == "1" ]]; then
    "$ROOT_DIR/scripts/build-rust-ios.sh"
fi

echo "==> Building iLoaderIOS.ipa with xtool (Linux -> arm64-apple-ios)..."
HOME="${HOME:-/home/danny}" \
    ILOADER_IOS_BUILD=1 \
    env -u XDG_CONFIG_HOME \
    xtool dev build -c release --ipa

echo "==> Build output:"
find "$ROOT_DIR/xtool" -maxdepth 3 \( -name '*.ipa' -o -name '*.app' \) 2>/dev/null || true
