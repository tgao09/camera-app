#!/usr/bin/env bash
# Makes ProCam.xcodeproj. The film engine is linked only when its framework has been fetched.
set -euo pipefail
cd "$(dirname "$0")/.."
export FILM_ENGINE_ENABLED=NO
[ -d Vendor/FilmEngine/FilmEngine.xcframework ] && export FILM_ENGINE_ENABLED=YES
xcodegen generate
