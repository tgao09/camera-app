#!/usr/bin/env bash
# Writes App/Resources/LUTs/film.*.cube with the film engine. Only needed again when the engine's pin or a look's film changes.
#
# Runs on Linux and needs cmake, a C++20 compiler, flatc and libflatbuffers-dev, libvulkan-dev, and a Vulkan driver.
# A cloud container has no GPU. SwiftShader works there, Mesa's llvmpipe crashes:
#   FILM_VULKAN_ALLOW_SOFTWARE=1 FILM_VULKAN_LIBRARY=/opt/swiftshader-llvm-fast/libvk_swiftshader.so scripts/bake-looks.sh
# With the engine already built: scripts/bake-looks.sh <its source folder> <its build folder>
set -euo pipefail
cd "$(dirname "$0")/.."
PIN=04abfa62b40d0bca7f6b5e5d2aebd2305e0110e2
SLANG=2026.24.2
SLANG_SHA=3f44ec49175057f46ec4391d632c0ee32088e44c84b621694f744684cf39bafc
work="$PWD/build/bake-looks"; mkdir -p "$work" App/Resources/LUTs
source="${1:-$work/src}" build="${2:-$work/out}"
if [ $# -lt 2 ]; then
  archive="slang-$SLANG-linux-x86_64.tar.gz"
  curl -fsSL -o "$work/$archive" "https://github.com/shader-slang/slang/releases/download/v$SLANG/$archive"
  echo "$SLANG_SHA  $work/$archive" | sha256sum -c -
  mkdir -p "$work/slang" && tar -xzf "$work/$archive" -C "$work/slang"
  git init -q "$source"
  git -C "$source" fetch -q --depth 1 https://github.com/DhaliwalX/fotufilm-engine "$PIN"
  git -C "$source" checkout -q FETCH_HEAD
  cmake -S "$source/film-engine" -B "$build" -DCMAKE_BUILD_TYPE=Release -DFILM_BUILD_TOOLS=OFF -DFILM_BUILD_TESTS=OFF \
    -DSLANGC_EXECUTABLE="$work/slang/bin/slangc"
  cmake --build "$build" -j"$(nproc)"
fi
c++ -std=c++20 -O2 -I "$source/film-engine/include" scripts/bake_looks.cpp -o "$work/bake_looks" \
  "$build"/libFilm{CAPI,Session,Graph,Compute,Assets}.a -ldl -lpthread
"$work/bake_looks" "$build" App/Resources/LUTs
