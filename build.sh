#!/bin/bash
# Builds foo_album_grid.component for foobar2000 for Mac (Apple Silicon).
#
#   ./build.sh            build only
#   ./build.sh install    build, then copy into ~/Library/foobar2000-v2/user-components
#
# The foobar2000 SDK is fetched once into ../../foobar2000-SDK (shared by all components)
# and its static libraries are built there with Xcode. Set FB2K_SDK to use another copy,
# or REBUILD_SDK=1 to rebuild its libraries.
set -euo pipefail

NAME="foo_album_grid"
VERSION="0.1.1"
SDK_TAG="SDK-2026-12-03-v2"
SDK_REPO="https://github.com/reupen/foobar2000-sdk-unmodified.git"
# Current Xcode refuses deployment targets below macOS 12, so build everything for 12.0.
MIN_MACOS="12.0"

ROOT="$(cd "$(dirname "$0")" && pwd)"
SDK_ROOT="${FB2K_SDK:-$(cd "$ROOT/../.." && pwd)/foobar2000-SDK}"
SDK_DERIVED="$SDK_ROOT/.build"
SDK_PRODUCTS="$SDK_DERIVED/Build/Products/Release"
BUILD="$ROOT/build"
BUNDLE="$BUILD/$NAME.component"
PACKAGE="$BUILD/$NAME-$VERSION-macos-arm64.fb2k-component"

# Everything printed below is also saved to build/build.log.
mkdir -p "$BUILD"
exec > >(tee "$BUILD/build.log") 2>&1

step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

# --- Toolchain check --------------------------------------------------------
if ! xcrun --sdk macosx --show-sdk-path >/dev/null 2>&1 || [[ "$(xcode-select -p)" == *CommandLineTools* ]]; then
    echo "Xcode isn't the active developer directory. Run:"
    echo "  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
    echo "  sudo xcodebuild -license accept"
    exit 1
fi
MACSDK="$(xcrun --sdk macosx --show-sdk-path)"

# --- foobar2000 SDK -----------------------------------------------------------
if [ ! -d "$SDK_ROOT/foobar2000/SDK" ]; then
    step "Downloading foobar2000 SDK ($SDK_TAG) into $SDK_ROOT"
    git clone --depth 1 --branch "$SDK_TAG" "$SDK_REPO" "$SDK_ROOT"
fi

if [ "${REBUILD_SDK:-0}" = "1" ] || [ ! -f "$SDK_PRODUCTS/libfoobar2000_SDK.a" ]; then
    step "Building foobar2000 SDK libraries (first time only, takes a minute or two)"
    xcodebuild \
        -workspace "$SDK_ROOT/foobar2000/foo_sample/foo_sample.xcworkspace" \
        -scheme foo_sample \
        -configuration Release \
        -derivedDataPath "$SDK_DERIVED" \
        -destination "generic/platform=macOS" \
        ARCHS=arm64 ONLY_ACTIVE_ARCH=NO MACOSX_DEPLOYMENT_TARGET="$MIN_MACOS" \
        CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY="" \
        -quiet build 2>&1 | grep -v "^note:" || true
    [ -f "$SDK_PRODUCTS/libfoobar2000_SDK.a" ] || { echo "SDK build failed, see build/build.log"; exit 1; }
fi

PFC_LIB="pfc"
[ -f "$SDK_PRODUCTS/libpfc-Mac.a" ] && PFC_LIB="pfc-Mac"
for lib in foobar2000_SDK foobar2000_SDK_helpers foobar2000_component_client shared "$PFC_LIB"; do
    if [ ! -f "$SDK_PRODUCTS/lib$lib.a" ]; then
        echo "Missing $SDK_PRODUCTS/lib$lib.a - try: REBUILD_SDK=1 ./build.sh"
        exit 1
    fi
done

# --- Compile ------------------------------------------------------------------
step "Compiling $NAME"
mkdir -p "$BUILD/obj"
FLAGS=(
    -arch arm64 -target arm64-apple-macos$MIN_MACOS -isysroot "$MACSDK"
    -std=gnu++20 -stdlib=libc++ -fobjc-arc -fmodules -O2
    -DNDEBUG=1 -DNS_BLOCK_ASSERTIONS=1
    -I"$ROOT/src" -I"$SDK_ROOT" -I"$SDK_ROOT/foobar2000"
    -Wno-deprecated-declarations
)
clang++ "${FLAGS[@]}" -x c++ -c "$ROOT/src/main.cpp" -o "$BUILD/obj/main.o"
clang++ "${FLAGS[@]}" -x objective-c++ -c "$ROOT/src/album_grid.mm" -o "$BUILD/obj/album_grid.o"

# --- Link into a bundle -------------------------------------------------------
step "Linking"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS"
clang++ -arch arm64 -target arm64-apple-macos$MIN_MACOS -isysroot "$MACSDK" -bundle \
    -o "$BUNDLE/Contents/MacOS/$NAME" \
    "$BUILD/obj/main.o" "$BUILD/obj/album_grid.o" \
    -L"$SDK_PRODUCTS" \
    -lfoobar2000_component_client -lshared -lfoobar2000_SDK -lfoobar2000_SDK_helpers -l"$PFC_LIB" \
    -framework Cocoa -framework ImageIO -framework QuartzCore \
    -Wl,-no_adhoc_codesign

cat > "$BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>io.github.tbrazel.foo-album-grid</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>BNDL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$BUNDLE"
rm -f "$PACKAGE"
ditto -c -k --sequesterRsrc --keepParent "$BUNDLE" "$PACKAGE"
echo "Built $BUNDLE"

# --- Install ------------------------------------------------------------------
if [ "${1:-}" = "install" ]; then
    DEST="$HOME/Library/foobar2000-v2/user-components"
    step "Installing into $DEST"
    if pgrep -xq foobar2000; then
        echo "Note: foobar2000 is running. Quit and reopen it to load the new version."
    fi
    mkdir -p "$DEST"
    rm -rf "$DEST/$NAME.component"
    cp -R "$BUNDLE" "$DEST/"
    echo "Installed. Restart foobar2000, then add 'album-grid' to your layout."
fi
