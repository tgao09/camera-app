#!/usr/bin/env bash
# Builds the Vogel film engine for iOS. Needs macOS with Xcode 27. See the Film engine tab of the spec.
set -euo pipefail
PIN=04abfa62b40d0bca7f6b5e5d2aebd2305e0110e2
SLANG=2026.24.2
SLANG_SHA=e32ec16326f23a1fe707d8006c185497f74e85075645ecf87c628d7d7b1f362f
work="$PWD/build/film-engine"; mkdir -p "$work"; cd "$work"
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
brew install flatbuffers
command -v cmake >/dev/null || brew install cmake
curl -fsSLO "https://github.com/shader-slang/slang/releases/download/v$SLANG/slang-$SLANG-macos-aarch64.tar.gz"
echo "$SLANG_SHA  slang-$SLANG-macos-aarch64.tar.gz" | shasum -a 256 -c -
mkdir -p slang && tar -xzf "slang-$SLANG-macos-aarch64.tar.gz" -C slang
git init -q src && cd src
git fetch -q --depth 1 https://github.com/DhaliwalX/fotufilm-engine "$PIN" && git checkout -q FETCH_HEAD && cd ..
mkdir -p headers && cp src/film-engine/include/film/capi/film_capi.h headers/
printf 'module FilmEngineC {\n  header "film_capi.h"\n  link "c++"\n  export *\n}\n' > headers/module.modulemap
# Links one call of each kind, so a missing symbol shows here and not in the app's build.
cat > link-check.c <<'C'
#include "film_capi.h"
int main(void) {
    ff_context_t context = 0; ff_session_stream_t stream = 0; ff_session_still_t still = 0;
    return ff_context_create_metal(0, 0, 0, &context) + ff_context_prewarm_pipelines(context, 0, 0)
        + ff_session_stream_create(context, &stream) + ff_session_still_create(context, 1024, &still)
        + ff_stream_encode_metal_ycbcr_command_buffer(stream, 0, 0, 0, 0, 0)
        + ff_stream_encode_metal_command_buffer(stream, 0, 0, 0, 0, 0)
        + ff_still_render_external(still, 0, 0, 0, 0, 0, 0);
}
C
libraries=()
for sdk in iphoneos iphonesimulator; do     # the simulator slice lets AppTests run the engine
  SLANG_ROOT="$PWD/slang" cmake -S src/film-engine -B "out-$sdk" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sdk" -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=27.0 -DFILM_BUILD_TOOLS=OFF -DFILM_BUILD_TESTS=OFF
  cmake --build "out-$sdk" -j"$(sysctl -n hw.ncpu)"
  xcrun libtool -static -o "out-$sdk/libFilmEngine.a" "out-$sdk"/libFilm{CAPI,Session,Graph,Compute,Assets}.a
  target=arm64-apple-ios27.0; [ "$sdk" = iphoneos ] || target=arm64-apple-ios27.0-simulator
  xcrun --sdk "$sdk" clang -target "$target" -Iheaders link-check.c "out-$sdk/libFilmEngine.a" \
    -lc++ -framework Metal -framework Foundation -o "link-check-$sdk"
  libraries+=(-library "$PWD/out-$sdk/libFilmEngine.a" -headers "$PWD/headers")
  mkdir -p "Resources/shaders-$sdk" && cp "out-$sdk"/shaders/metal/*.metallib "Resources/shaders-$sdk/"
done
rm -rf FilmEngine.xcframework
xcodebuild -create-xcframework "${libraries[@]}" -output FilmEngine.xcframework
cp out-iphoneos/assets/full_catalog.ffpack Resources/
cp src/LICENSE src/NOTICE src/THIRD_PARTY_NOTICES.md src/licenses/FILM-PROFILES.txt src/licenses/CC-BY-SA-4.0.txt Resources/
# Agents read this log but can't open the Mac, so show what was made.
for sdk in iphoneos iphonesimulator; do echo "$sdk shaders: $(ls "Resources/shaders-$sdk" | wc -l)"; done
du -sh FilmEngine.xcframework Resources Resources/*
rm -f film-engine.zip && zip -qry film-engine.zip FilmEngine.xcframework Resources && shasum -a 256 film-engine.zip
