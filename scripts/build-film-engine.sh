#!/usr/bin/env bash
# Builds the Vogel film engine for iOS. Needs macOS with Xcode 27. See the Film engine tab of the spec.
set -euo pipefail
PIN=04abfa62b40d0bca7f6b5e5d2aebd2305e0110e2
SLANG=2026.24.2
work="$PWD/build/film-engine"; mkdir -p "$work"; cd "$work"
brew install flatbuffers
curl -fsSLO "https://github.com/shader-slang/slang/releases/download/v$SLANG/slang-$SLANG-macos-aarch64.tar.gz"
mkdir -p slang && tar -xzf "slang-$SLANG-macos-aarch64.tar.gz" -C slang
git init -q src && cd src
git fetch -q --depth 1 https://github.com/DhaliwalX/fotufilm-engine "$PIN" && git checkout -q FETCH_HEAD && cd ..
mkdir -p headers && cp src/film-engine/include/film/capi/film_capi.h headers/
printf 'module FilmEngineC {\n  header "film_capi.h"\n  link "c++"\n  export *\n}\n' > headers/module.modulemap
libraries=()
for sdk in iphoneos iphonesimulator; do     # the simulator slice lets AppTests run the engine
  SLANG_ROOT="$PWD/slang" cmake -S src/film-engine -B "out-$sdk" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sdk" -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=27.0 -DFILM_BUILD_TOOLS=OFF -DFILM_BUILD_TESTS=OFF
  cmake --build "out-$sdk" -j"$(sysctl -n hw.ncpu)"
  xcrun libtool -static -o "out-$sdk/libFilmEngine.a" "out-$sdk"/libFilm{CAPI,Session,Graph,Compute,Assets}.a
  libraries+=(-library "$PWD/out-$sdk/libFilmEngine.a" -headers "$PWD/headers")
  mkdir -p "Resources/shaders-$sdk" && cp "out-$sdk"/shaders/metal/*.metallib "Resources/shaders-$sdk/"
done
rm -rf FilmEngine.xcframework
xcodebuild -create-xcframework "${libraries[@]}" -output FilmEngine.xcframework
cp out-iphoneos/assets/full_catalog.ffpack Resources/
cp src/LICENSE src/NOTICE src/THIRD_PARTY_NOTICES.md src/licenses/FILM-PROFILES.txt src/licenses/CC-BY-SA-4.0.txt Resources/
rm -f film-engine.zip && zip -qry film-engine.zip FilmEngine.xcframework Resources && shasum -a 256 film-engine.zip
