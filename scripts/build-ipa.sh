#!/usr/bin/env bash
set -euo pipefail

# Build reproducible desde Linux -> arm64-apple-ios.
# - APPLOADER_ENABLE_CONTAINER=1 (default): compila AppLoader unificado (Native + LiveContainer JIT-less)
#   e inyecta Frameworks/LiveContainerShared.framework, Frameworks/TestJITLess.dylib y PlugIns/LiveProcess.appex.
# - APPLOADER_ENABLE_CONTAINER=0: compila la variante nativa pura sin LiveContainer (rollback / control).

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

ENABLE_CONTAINER="${APPLOADER_ENABLE_CONTAINER:-1}"

# Apps incluidas: copia bundledapps/*.ipa dentro del .app ya extraído en $APP_BUNDLE.
# Viajan sueltas junto al binario; AppLoader las firma/instala on-device (BundledAppCatalog).
inject_bundled_apps() {
    local bundled
    for bundled in "$ROOT_DIR"/bundledapps/*.ipa; do
        [ -e "$bundled" ] || continue
        cp -f "$bundled" "$APP_BUNDLE/"
        echo "    + app incluida: $(basename "$bundled")"
    done
}

LIB_PATH="$ROOT_DIR/rust-core/target/aarch64-apple-ios/release/libiloader_ios_core.a"
if [[ ! -f "$LIB_PATH" || "${REBUILD_RUST:-0}" == "1" ]]; then
    "$ROOT_DIR/scripts/build-rust-ios.sh"
fi

if [[ "$ENABLE_CONTAINER" == "1" ]]; then
    if [[ ! -f "$ROOT_DIR/build/livecontainer/libAppLoaderContainerHost.a" || "${REBUILD_LC:-1}" == "1" ]]; then
        "$ROOT_DIR/scripts/build-livecontainer-runtime.sh"
    fi
    echo "==> Building AppLoader (Unified Native + LiveContainer) with xtool..."
else
    echo "==> Building AppLoader-NativeOnly (without LiveContainer) with xtool..."
fi

HOME="${HOME}" \
    ILOADER_IOS_BUILD=1 \
    APPLOADER_ENABLE_CONTAINER="$ENABLE_CONTAINER" \
    env -u XDG_CONFIG_HOME \
    xtool dev build -c release --ipa

RAW_IPA="$ROOT_DIR/xtool/iLoaderIOS.ipa"
if [[ ! -f "$RAW_IPA" ]]; then
    echo "ERROR: Expected IPA at $RAW_IPA not found" >&2
    exit 1
fi

if [[ "$ENABLE_CONTAINER" == "1" ]]; then
    STAGE_DIR="$ROOT_DIR/build/stage_ipa"
    rm -rf "$STAGE_DIR"
    mkdir -p "$STAGE_DIR"
    unzip -q "$RAW_IPA" -d "$STAGE_DIR"

    APP_BUNDLE="$(find "$STAGE_DIR/Payload" -maxdepth 1 -name '*.app' -type d | head -n 1)"
    if [[ -z "$APP_BUNDLE" ]]; then
        echo "ERROR: No Payload/*.app found inside $RAW_IPA" >&2
        exit 1
    fi

    mkdir -p "$APP_BUNDLE/Frameworks" "$APP_BUNDLE/PlugIns"
    rm -rf "$APP_BUNDLE/Frameworks/LiveContainerShared.framework" \
           "$APP_BUNDLE/Frameworks/TestJITLess.dylib" \
           "$APP_BUNDLE/PlugIns/LiveProcess.appex" \
           "$APP_BUNDLE/_CodeSignature"

    cp -R "$ROOT_DIR/build/livecontainer/LiveContainerShared.framework" "$APP_BUNDLE/Frameworks/"
    cp "$ROOT_DIR/build/livecontainer/TestJITLess.dylib" "$APP_BUNDLE/Frameworks/"
    cp -R "$ROOT_DIR/build/livecontainer/LiveProcess.appex" "$APP_BUNDLE/PlugIns/"

    inject_bundled_apps

    python3 "$ROOT_DIR/scripts/stamp-apploader.py" "$APP_BUNDLE"
    OUT_IPA="$ROOT_DIR/xtool/AppLoader.ipa"
    rm -f "$OUT_IPA"
    (cd "$STAGE_DIR" && zip -qry "$OUT_IPA" Payload)
    cp "$OUT_IPA" "$RAW_IPA"
    rm -rf "$STAGE_DIR"

    echo "==> Unified AppLoader IPA packaged:"
    sha256sum "$OUT_IPA"
    ls -lh "$OUT_IPA"
else
    STAGE_DIR="$ROOT_DIR/build/stage_ipa_native"
    rm -rf "$STAGE_DIR"
    mkdir -p "$STAGE_DIR"
    unzip -q "$RAW_IPA" -d "$STAGE_DIR"

    APP_BUNDLE="$(find "$STAGE_DIR/Payload" -maxdepth 1 -name '*.app' -type d | head -n 1)"
    if [[ -z "$APP_BUNDLE" ]]; then
        echo "ERROR: No Payload/*.app found inside $RAW_IPA" >&2
        exit 1
    fi
    rm -rf "$APP_BUNDLE/_CodeSignature"

    inject_bundled_apps

    OUT_IPA="$ROOT_DIR/xtool/AppLoader-NativeOnly.ipa"
    rm -f "$OUT_IPA"
    (cd "$STAGE_DIR" && zip -qry "$OUT_IPA" Payload)
    cp "$OUT_IPA" "$RAW_IPA"
    rm -rf "$STAGE_DIR"

    echo "==> Native-only AppLoader IPA packaged:"
    sha256sum "$OUT_IPA"
    ls -lh "$OUT_IPA"
fi
