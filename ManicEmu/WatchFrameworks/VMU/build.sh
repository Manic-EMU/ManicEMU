#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
src="$root/CoresSources/libevmu"
out="$root/build/device-debug/vmu/core"
mkdir -p "$out"
# Device archive only. Use https://github.com/gyrovorbis/libevmu.git at
# d6f31e4ebc8cb897369e2626f23f65d568dcf874 with its pinned recursive submodules.
# The separate iOS core uses flycast-lcd.patch in the Flycast checkout.
if [[ ! -f "$src/lib/lib/libgimbal/CMakeLists.txt" ]]; then
    echo "Missing libevmu dependencies. Run git -C CoresSources/libevmu submodule update --init --recursive" >&2
    exit 1
fi
cat > "$out/CMakeLists.txt" <<CMAKE
cmake_minimum_required(VERSION 3.16)
project(ManicVMU LANGUAGES C CXX)
add_subdirectory("$src" evmu)
target_sources(libLibElysianVMU PRIVATE "$here/ManicVMU.c")
CMAKE
cmake -S "$out" -B "$out/build" -G Ninja -DCMAKE_SYSTEM_NAME=watchOS \
    -DCMAKE_OSX_SYSROOT=watchos -DCMAKE_OSX_DEPLOYMENT_TARGET=11.0 \
    '-DCMAKE_OSX_ARCHITECTURES=arm64;arm64_32' -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DEVMU_RESULT_ERROR_ASSERT=OFF -DEVMU_ENABLE_TESTS=OFF
cmake --build "$out/build" --target libLibElysianVMU -j 8
find "$out/build/evmu" -name '*.a' -print > "$out/archives"
xcrun libtool -static -filelist "$out/archives" -o "$out/libManicVMU.a"
architectures="$(xcrun lipo -archs "$out/libManicVMU.a")"
[[ " $architectures " == *" arm64 "* && " $architectures " == *" arm64_32 "* ]]
cp "$out/libManicVMU.a" "$here/libManicVMU.a"
