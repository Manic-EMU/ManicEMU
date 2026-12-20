#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
src=CoresSources/WatermelonDS/app/src/main/cpp/pokewalker
out=ManicEmu/Pokewalker
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/Headers"
cp "$out/ManicWalker.h" "$tmp/Headers/"
for target in arm64-apple-ios15.0 arm64-apple-watchos11.0 arm64_32-apple-watchos11.0; do
    sdk=watchos
    [[ "$target" == *-ios* ]] && sdk=iphoneos
    dir="$tmp/$target"
    mkdir "$dir"
    sysroot=$(xcrun --sdk "$sdk" --show-sdk-path)
    for file in "$out/ManicWalker.cpp" "$src"/{VirtualPokewalker,WalkerDevice,PixelFont,PwProtocol,PwText,EepromStore}.cpp; do
        xcrun clang++ -std=c++17 -Os ${WALKER_FLAGS:-} -isysroot "$sysroot" -target "$target" -I"$src" -c "$file" -o "$dir/$(basename "$file").o"
    done
    xcrun libtool -static -o "$dir/libManicWalker.a" "$dir"/*.o
done
xcrun lipo -create "$tmp"/*-watchos*/libManicWalker.a -output "$tmp/libManicWalker.a"
xcodebuild -create-xcframework -library "$tmp/arm64-apple-ios15.0/libManicWalker.a" -headers "$tmp/Headers" \
    -library "$tmp/libManicWalker.a" -headers "$tmp/Headers" -output "$tmp/ManicWalker.xcframework"
ditto "$tmp/ManicWalker.xcframework" "$out/ManicWalker.xcframework"
