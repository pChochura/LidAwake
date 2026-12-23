#!/bin/sh
set -e
cd "$(dirname "$0")"
app=build/LidAwake.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" main.swift -o "$app/Contents/MacOS/LidAwake"
codesign --force --sign - "$app"
echo "Built $PWD/$app"
