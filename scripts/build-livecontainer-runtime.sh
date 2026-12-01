#!/usr/bin/env bash
set -euo pipefail

# Deterministic Linux -> arm64-apple-ios build for the embedded LiveContainer runtime:
# 1. Frameworks/LiveContainerShared.framework (upstream LiveContainer runtime + litehook)
# 2. Frameworks/TestJITLess.dylib (upstream JIT-less diagnostic dylib)
# 3. PlugIns/LiveProcess.appex (kernel-isolated extension host for guest apps + LC-12 audit probe)
# 4. libAppLoaderContainerHost.a (static host bridge linked into AppLoader)
#
# Pinned upstream LiveContainer commit: f7965ef83fe281f008de180c2ac4a90f093451f9 (AGPL-3.0)

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LC_DIR="$ROOT_DIR/third_party/LiveContainer"
HOST_DIR="$ROOT_DIR/Sources/ContainerHost"
OUT_DIR="$ROOT_DIR/build/livecontainer"
OBJ_DIR="$OUT_DIR/obj"

SDK_BUNDLE="${XTOOL_SDK_BUNDLE:-/home/danny/.swiftpm/swift-sdks/darwin.artifactbundle}"
SDK_ROOT="$(find -L "$SDK_BUNDLE/Developer/Platforms/iPhoneOS.platform/Developer/SDKs" -maxdepth 1 -name 'iPhoneOS[0-9]*.sdk' -type d | sort -V | tail -n 1)"
SDK_VER="$(basename "$SDK_ROOT" | sed -E 's/iPhoneOS([0-9]+\.[0-9]+)\.sdk/\1/')"
LD="$SDK_BUNDLE/toolset/bin/ld64.lld"
RT="$(find "$SDK_BUNDLE" -name 'libclang_rt.ios.a' | head -n 1)"
LLVM_AR="$(which llvm-ar || echo "$SDK_BUNDLE/toolset/bin/llvm-lib")"
DYLD_HDR="$LC_DIR/litehook/external/include"

if [[ ! -d "$LC_DIR/LiveContainer" ]]; then
    echo "ERROR: third_party/LiveContainer missing. Run git clone/submodule setup." >&2
    exit 1
fi
if [[ ! -d "$SDK_ROOT" || ! -x "$LD" || ! -f "$RT" ]]; then
    echo "ERROR: Darwin iOS SDK / ld64.lld / libclang_rt.ios.a not found under $SDK_BUNDLE" >&2
    exit 1
fi

rm -rf "$OBJ_DIR" "$OUT_DIR/LiveContainerShared.framework" "$OUT_DIR/LiveProcess.appex"
mkdir -p "$OBJ_DIR" \
    "$OUT_DIR/LiveContainerShared.framework" \
    "$OUT_DIR/LiveProcess.appex"

COMMON_CFLAGS=(
    --target=arm64-apple-ios16.0
    -isysroot "$SDK_ROOT"
    -O2
    -fobjc-arc
    -fmodules
    -fmodules-cache-path="$OUT_DIR/module-cache"
    -I"$LC_DIR/LiveContainer"
    -I"$LC_DIR/LiveContainer/Tweaks"
    -I"$LC_DIR/LiveContainer/LivePlugInSupport"
    -I"$LC_DIR/LiveContainerSwiftUI/Utilities"
    -I"$LC_DIR/LiveContainerSwiftUI/MultitaskSupport"
    -I"$LC_DIR/litehook/src"
    -I"$DYLD_HDR"
    -Wno-deprecated-declarations
    -Wno-arc-performSelector-leaks
    -Wno-objc-duplicate-category-definition
    -Wno-incompatible-pointer-types-discards-qualifiers
)

echo "==> [1/4] Building TestJITLess.dylib (iOS arm64, SDK $SDK_VER)..."
clang "${COMMON_CFLAGS[@]}" -c "$LC_DIR/TestJITLess/TestJITLess.m" -o "$OBJ_DIR/TestJITLess.o"
"$LD" -dylib -arch arm64 -platform_version ios 16.0 "$SDK_VER" -syslibroot "$SDK_ROOT" \
    -install_name "@executable_path/Frameworks/TestJITLess.dylib" \
    -framework Foundation -lobjc -lSystem "$RT" \
    "$OBJ_DIR/TestJITLess.o" -o "$OUT_DIR/TestJITLess.dylib"

echo "==> [2/4] Building LiveContainerShared.framework (upstream f7965ef8)..."
# Non-destructive Clang 21 compatibility patch for file-scope @[...] in NSUserDefaults.m
python3 -c '
src = "'"$LC_DIR"'/LiveContainer/Tweaks/NSUserDefaults.m"
dst = "'"$OBJ_DIR"'/NSUserDefaults_clang21.m"
s = open(src, "r", encoding="utf-8").read()
old = """NSArray* appleIdentifierPrefixes = @[
    @"com.apple.",
    @"group.com.apple.",
    @"systemgroup.com.apple."
];"""
new = """static NSArray* appleIdentifierPrefixes(void) {
    static NSArray *arr;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ arr = @[@"com.apple.", @"group.com.apple.", @"systemgroup.com.apple."]; });
    return arr;
}"""
assert old in s, "Expected appleIdentifierPrefixes block not found"
s = s.replace(old, new).replace("for(NSString* cur in appleIdentifierPrefixes)", "for(NSString* cur in appleIdentifierPrefixes())")
open(dst, "w", encoding="utf-8").write(s)
'

clang --target=arm64-apple-ios16.0 -isysroot "$SDK_ROOT" -O2 \
    -I"$DYLD_HDR" -I"$LC_DIR/litehook/src" \
    -c "$LC_DIR/litehook/src/litehook.c" -o "$OBJ_DIR/litehook.o"

SHARED_SRCS=(
    "$LC_DIR/LiveContainer/LCBootstrap.m"
    "$LC_DIR/LiveContainer/LCMachOUtils.m"
    "$LC_DIR/LiveContainer/LCSharedUtils.m"
    "$LC_DIR/LiveContainer/utils.m"
    "$LC_DIR/LiveContainer/Localization.m"
    "$LC_DIR/LiveContainer/Tweaks/SecItem.m"
    "$OBJ_DIR/NSUserDefaults_clang21.m"
    "$LC_DIR/LiveContainer/Tweaks/NSFileManager+GuestHooks.m"
    "$LC_DIR/LiveContainer/Tweaks/NSURLSessionConfiguration+GuestHooks.m"
    "$LC_DIR/LiveContainer/Tweaks/IDFV.m"
    "$LC_DIR/LiveContainer/Tweaks/Dead10ccFix.m"
    "$LC_DIR/LiveContainer/Tweaks/NSBundle+FixCydiaSubstrate.m"
    "$LC_DIR/LiveContainer/Tweaks/mach_excServer.c"
    "$LC_DIR/LiveContainer/LivePlugInSupport/LivePlugInServer.m"
    "$LC_DIR/LiveContainer/LivePlugInSupport/NSExtension+GuestHooks.m"
)

SHARED_OBJS=("$OBJ_DIR/litehook.o")
for f in "${SHARED_SRCS[@]}"; do
    base="$(basename "$f")"
    clang "${COMMON_CFLAGS[@]}" -c "$f" -o "$OBJ_DIR/$base.o"
    SHARED_OBJS+=("$OBJ_DIR/$base.o")
done

# Dyld.m + dyld_bypass_validation.m share tentative globals orig_dyld_mmap/orig_dyld_fcntl (-fcommon)
for f in "$LC_DIR/LiveContainer/Tweaks/Dyld.m" "$LC_DIR/LiveContainer/dyld_bypass_validation.m"; do
    base="$(basename "$f")"
    clang "${COMMON_CFLAGS[@]}" -fcommon -c "$f" -o "$OBJ_DIR/$base.o"
    SHARED_OBJS+=("$OBJ_DIR/$base.o")
done

"$LD" -dylib -arch arm64 -platform_version ios 16.0 "$SDK_VER" -syslibroot "$SDK_ROOT" \
    -install_name "@rpath/LiveContainerShared.framework/LiveContainerShared" \
    -framework Foundation -framework UIKit -framework Security -framework CoreFoundation \
    -framework CoreGraphics -framework CoreServices -framework MobileCoreServices \
    -framework QuartzCore -framework UniformTypeIdentifiers -framework UserNotifications \
    -framework SafariServices -framework WebKit -framework AVFoundation \
    -U '_OBJC_CLASS_$_RBSTarget' -U '_OBJC_CLASS_$_RBSProcessPredicate' -U '_OBJC_CLASS_$_RBSProcessHandle' \
    -U '_OBJC_CLASS_$_LSApplicationWorkspace' -U '_OBJC_CLASS_$_LiveProcessHandler' \
    -U '_OBJC_CLASS_$_LiveProcessSideStoreHandler' \
    -lobjc -lSystem "$RT" \
    "${SHARED_OBJS[@]}" \
    -o "$OUT_DIR/LiveContainerShared.framework/LiveContainerShared"

cat > "$OUT_DIR/LiveContainerShared.framework/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>LiveContainerShared</string>
    <key>CFBundleIdentifier</key>
    <string>dev.isyco.iloaderios.LiveContainerShared</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>LiveContainerShared</string>
    <key>CFBundlePackageType</key>
    <string>FMWK</string>
    <key>CFBundleShortVersionString</key>
    <string>3.8.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>MinimumOSVersion</key>
    <string>16.0</string>
</dict>
</plist>
EOF

echo "==> [3/4] Building PlugIns/LiveProcess.appex (isolated guest process + LC-12 audit probe)..."
clang "${COMMON_CFLAGS[@]}" -c "$HOST_DIR/AppLoaderLiveProcessMain.m" -o "$OBJ_DIR/AppLoaderLiveProcessMain.o"
clang "${COMMON_CFLAGS[@]}" -c "$LC_DIR/LiveProcess/LivePlugIn.m" -o "$OBJ_DIR/LivePlugIn.o"

"$LD" -execute -arch arm64 -platform_version ios 16.0 "$SDK_VER" -syslibroot "$SDK_ROOT" \
    -e _NSExtensionMain -application_extension \
    -rpath "@executable_path/Frameworks" -rpath "@executable_path/../../Frameworks" \
    -framework Foundation -framework UIKit -framework Security -framework CoreFoundation \
    -lobjc -lSystem "$RT" \
    "$OUT_DIR/LiveContainerShared.framework/LiveContainerShared" \
    "$OBJ_DIR/AppLoaderLiveProcessMain.o" \
    "$OBJ_DIR/LivePlugIn.o" \
    -o "$OUT_DIR/LiveProcess.appex/LiveProcess"

# Prepare LiveProcess.appex/Info.plist with AppLoader's extension bundle ID
python3 -c '
import plistlib
src = "'"$LC_DIR"'/LiveProcess/Info.plist"
dst = "'"$OUT_DIR"'/LiveProcess.appex/Info.plist"
with open(src, "rb") as f:
    pl = plistlib.load(f)
pl["CFBundleIdentifier"] = "dev.isyco.iloaderios.LiveProcess"
pl["CFBundleExecutable"] = "LiveProcess"
pl["CFBundleName"] = "LiveProcess"
pl["CFBundleDisplayName"] = "LiveProcess"
pl["CFBundlePackageType"] = "XPC!"
pl["CFBundleShortVersionString"] = "0.2.0"
pl["CFBundleVersion"] = "1"
pl["MinimumOSVersion"] = "16.0"
with open(dst, "wb") as f:
    plistlib.dump(pl, f)
'

echo "==> [4/4] Building libAppLoaderContainerHost.a (host scene controller + Mach-O patcher)..."
clang "${COMMON_CFLAGS[@]}" -c "$HOST_DIR/AppLoaderContainerHost.m" -o "$OBJ_DIR/AppLoaderContainerHost.o"
clang "${COMMON_CFLAGS[@]}" -c "$LC_DIR/LiveContainerSwiftUI/MultitaskSupport/UIKitHooks.m" -o "$OBJ_DIR/UIKitHooks.o"

rm -f "$OUT_DIR/libAppLoaderContainerHost.a"
"$LLVM_AR" rcs "$OUT_DIR/libAppLoaderContainerHost.a" \
    "$OBJ_DIR/AppLoaderContainerHost.o" \
    "$OBJ_DIR/UIKitHooks.o"

echo "==> LiveContainer runtime artifacts built successfully:"
ls -lh \
    "$OUT_DIR/TestJITLess.dylib" \
    "$OUT_DIR/LiveContainerShared.framework/LiveContainerShared" \
    "$OUT_DIR/LiveProcess.appex/LiveProcess" \
    "$OUT_DIR/libAppLoaderContainerHost.a"
