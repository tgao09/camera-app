#!/usr/bin/env bash
# Puts the simulator screenshots on the ci/screenshots branch. Agents can fetch a branch but not a build artifact.
set -euo pipefail
cd "$(dirname "$0")/.."
test -d build/Tests.xcresult || exit 0
mkdir -p build/screenshots
xcrun xcresulttool export attachments --path build/Tests.xcresult --output-path build/screenshots || true
cd build/screenshots
git init -q
git add -A
git -c user.name="ProCam CI" -c user.email="ci@procam.invalid" commit -q --allow-empty \
  -m "Screenshots from run ${GITHUB_RUN_NUMBER:-local}"
git push -q --force "https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}" HEAD:refs/heads/ci/screenshots
