#!/bin/sh
# Builds a universal build/LidAwake.app and the build/LidAwake.zip that install.sh downloads.
set -e
cd "$(dirname "$0")"
app=build/LidAwake.app
rm -rf build
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
cp AppIcon.icns "$app/Contents/Resources/"
for arch in arm64 x86_64; do
    swiftc -O -swift-version 5 -target "$arch-apple-macos14.0" *.swift -o "build/$arch"
done
lipo -create build/arm64 build/x86_64 -output "$app/Contents/MacOS/LidAwake"
rm build/arm64 build/x86_64
codesign --force --sign - "$app"
ditto -c -k --keepParent "$app" build/LidAwake.zip
echo "Built $PWD/$app"
