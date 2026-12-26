#!/bin/sh
# `swift build` for Marque, with the one thing the plain command leaves out.
#
#   scripts/swift-build.sh -c release [--arch arm64 --arch x86_64] ...
#
# The linker has to be told which SDK the app is built with. Left alone it
# writes the oldest macOS the app runs on (14.0) in that place too, and
# then macOS takes the app for one from 2023: it gets the windows and
# controls of that year, and Apple turns it away at the door of the App
# Store for being built with an SDK that is too old.
set -eu

MINIMUM=14.0
SDK=$(xcrun --sdk macosx --show-sdk-version)

exec swift build "$@" \
  -Xlinker -platform_version -Xlinker macos -Xlinker "$MINIMUM" -Xlinker "$SDK"
