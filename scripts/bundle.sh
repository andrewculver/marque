#!/bin/sh
# Turns the built executable into Marque.app.
#
#   scripts/bundle.sh [debug|release] [path/to/Marque.app]
#
# Settings, both optional:
#
#   SWIFT_BUILD_FLAGS   how the executable was built, when it was not the
#                       plain way: "--arch arm64 --arch x86_64"
#   BUNDLE_ID           another bundle identifier than the one in
#                       Support/Info.plist
set -eu

CONFIG=${1:-release}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP=${2:-$ROOT/build/Marque.app}

cd "$ROOT"
# shellcheck disable=SC2086
BIN=$(swift build -c "$CONFIG" ${SWIFT_BUILD_FLAGS:-} --show-bin-path)

if [ ! -f Editor/dist/editor.js ] || [ ! -f ACKNOWLEDGEMENTS.md ] || [ ! -d Licenses ]; then
  echo "The editor is not built. Run: make editor" >&2
  exit 1
fi

# Not over an app that is open: it would lose the files it is made of, and
# Marque has no autosave to fall back on.
if [ -d "$APP" ]; then
  OPEN=$(cd "$APP" && pwd -P)/Contents/MacOS/Marque
  if pgrep -f "^$OPEN" >/dev/null 2>&1; then
    echo "$APP is open. Quit Marque first, or build beside it: make app APP=build/next/Marque.app" >&2
    exit 1
  fi
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/editor"

cp "$BIN/Marque" "$APP/Contents/MacOS/Marque"
cp Support/Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# The built-in stylesheets are not copied: they are compiled into the binary.
cp Support/Marque.sdef Support/PrivacyInfo.xcprivacy "$APP/Contents/Resources/"
# The packages the editor is built on, and next to the list the terms of
# each, which its links lead to.
cp ACKNOWLEDGEMENTS.md "$APP/Contents/Resources/Acknowledgements.md"
cp -R Licenses "$APP/Contents/Resources/Licenses"
# The command for a terminal. A script is a resource, and not code to sign.
mkdir -p "$APP/Contents/Resources/bin"
cp Support/marque "$APP/Contents/Resources/bin/marque"
chmod 755 "$APP/Contents/Resources/bin/marque"
cp Editor/dist/index.html Editor/dist/editor.js Editor/dist/editor.css "$APP/Contents/Resources/editor/"

plist() { /usr/libexec/PlistBuddy -c "$1" "$APP/Contents/Info.plist" >/dev/null; }
if [ -n "${BUNDLE_ID:-}" ]; then
  OWN_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Contents/Info.plist")
  if [ "$BUNDLE_ID" != "$OWN_ID" ]; then
    plist "Set :CFBundleIdentifier $BUNDLE_ID"
    # The folder in iCloud Drive goes by the identifier.
    plist "Copy :NSUbiquitousContainers:iCloud.$OWN_ID :NSUbiquitousContainers:iCloud.$BUNDLE_ID"
    plist "Delete :NSUbiquitousContainers:iCloud.$OWN_ID"
  fi
fi

# What Xcode writes into every app it builds: what it was built with and
# for.
plist "Add :CFBundleSupportedPlatforms array"
plist "Add :CFBundleSupportedPlatforms:0 string MacOSX"
plist "Add :BuildMachineOSBuild string $(sw_vers -buildVersion)"
if SDK_VERSION=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null) && XCODE=$(xcodebuild -version 2>/dev/null); then
  SDK_BUILD=$(xcrun --sdk macosx --show-sdk-build-version)
  # "Xcode 27.3" is written 2730, and "Xcode 16.0.1" 1601.
  XCODE_VERSION=$(echo "$XCODE" | sed -n 's/^Xcode //p' | awk -F. '{ printf "%d%d%d", $1, $2 + 0, $3 + 0 }')
  XCODE_BUILD=$(echo "$XCODE" | sed -n 's/^Build version //p')
  plist "Add :DTCompiler string com.apple.compilers.llvm.clang.1_0"
  plist "Add :DTPlatformName string macosx"
  plist "Add :DTPlatformVersion string $SDK_VERSION"
  plist "Add :DTPlatformBuild string $SDK_BUILD"
  plist "Add :DTSDKName string macosx$SDK_VERSION"
  plist "Add :DTSDKBuild string $SDK_BUILD"
  plist "Add :DTXcode string $XCODE_VERSION"
  plist "Add :DTXcodeBuild string $XCODE_BUILD"
fi

# Signed for nobody in particular, with what Marque is allowed to do.
codesign --force --sign - --entitlements Support/Marque.entitlements "$APP"

echo "Built $APP"
