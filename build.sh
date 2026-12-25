#!/bin/zsh
# Builds build/Cue.app. Pass --zip to also package it into dist/. Pass --testing to point Gemini at a local stand-in (http://127.0.0.1:47899).
set -e
cd "$(dirname "$0")"
OUT=build; FLAGS=()
[[ "$1" == "--testing" ]] && { OUT=build-testing; FLAGS=(-D TESTING); }
APP="$OUT/Cue.app"
# Newer SDKs need full Xcode for SwiftUI macros, the 26.5 one builds with just the Command Line Tools
SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
[[ -d "$SDK" ]] || SDK=$(xcrun --show-sdk-path)
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -file-prefix-map "$PWD=." -sdk "$SDK" -swift-version 5 -parse-as-library -enable-bare-slash-regex -target arm64-apple-macos26.0 $FLAGS Sources/*.swift -o "$APP/Contents/MacOS/Cue"
cp Resources/Info.plist "$APP/Contents/"
cp Plugin/cue.mjs "$APP/Contents/Resources/"
[[ -f Resources/Cue.icns ]] && cp Resources/Cue.icns "$APP/Contents/Resources/"
codesign --force --sign - "$APP"
echo "Built $APP"
if [[ "$1" == "--zip" ]]; then
  VERSION=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
  mkdir -p dist; rm -f "dist/Cue-$VERSION.zip"
  ditto -c -k --keepParent "$APP" "dist/Cue-$VERSION.zip"
  (cd dist && shasum -a 256 "Cue-$VERSION.zip")
fi
