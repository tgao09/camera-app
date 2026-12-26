#!/usr/bin/env bash
# Vendor/FilmEngine/version.txt holds two words: the release tag and the SHA-256 of film-engine.zip.
set -euo pipefail
cd "$(dirname "$0")/.."
read -r tag sum < Vendor/FilmEngine/version.txt
cd Vendor/FilmEngine
gh release download "$tag" --repo "${GITHUB_REPOSITORY:-tgao09/camera-app}" --pattern film-engine.zip --clobber
echo "$sum  film-engine.zip" | shasum -a 256 -c -
rm -rf FilmEngine.xcframework Resources FilmEngine
unzip -q film-engine.zip && mv Resources FilmEngine && rm film-engine.zip
cat > project.include.yml <<'YML'
targets:
  ProCam:
    sources:
      - path: Vendor/FilmEngine/FilmEngine
        type: folder
        buildPhase: resources
    dependencies:
      - framework: Vendor/FilmEngine/FilmEngine.xcframework
        embed: false
      - sdk: Metal.framework
      - sdk: libc++.tbd
YML
