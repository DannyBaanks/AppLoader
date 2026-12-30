#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SDK_DEFAULT="${HOME}/.swiftpm/swift-sdks/darwin.artifactbundle/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk"
SDKROOT="${SDKROOT:-$SDK_DEFAULT}"

if [[ ! -d "$SDKROOT" ]]; then
    echo "ERROR: iPhoneOS.sdk no encontrado en $SDKROOT" >&2
    exit 1
fi

CLANG_BIN="${CC_aarch64_apple_ios:-$(command -v clang)}"
AR_BIN="${AR_aarch64_apple_ios:-$(command -v llvm-ar || command -v ar)}"

export CARGO_HOME="${CARGO_HOME:-${HOME}/.cargo}"
export RUSTUP_HOME="${RUSTUP_HOME:-${HOME}/.rustup}"
export SDKROOT
export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-16.0}"
export CC_aarch64_apple_ios="$CLANG_BIN"
export CXX_aarch64_apple_ios="${CXX_aarch64_apple_ios:-${CLANG_BIN}++}"
export AR_aarch64_apple_ios="$AR_BIN"
export CFLAGS_aarch64_apple_ios="--target=arm64-apple-ios${IPHONEOS_DEPLOYMENT_TARGET} -isysroot ${SDKROOT}"
export CXXFLAGS_aarch64_apple_ios="--target=arm64-apple-ios${IPHONEOS_DEPLOYMENT_TARGET} -isysroot ${SDKROOT}"

# La IPA se publica: sin la carpeta personal de quien compila en los mensajes de panic.
export RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=${HOME}=/build"
export CFLAGS_aarch64_apple_ios="$CFLAGS_aarch64_apple_ios -ffile-prefix-map=${HOME}=/build"

cd "$ROOT_DIR/rust-core"
echo "==> Building libiloader_ios_core.a for aarch64-apple-ios (release)..."
cargo build --release --target aarch64-apple-ios

LIB_PATH="$ROOT_DIR/rust-core/target/aarch64-apple-ios/release/libiloader_ios_core.a"
if [[ ! -f "$LIB_PATH" ]]; then
    echo "ERROR: No se generó $LIB_PATH" >&2
    exit 1
fi

ls -lh "$LIB_PATH"
file "$LIB_PATH" || true
