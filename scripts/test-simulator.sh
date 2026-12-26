#!/usr/bin/env bash
# Runs AppTests on the newest iPhone simulator, with the fake camera.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/generate.sh
udid="$(xcrun simctl list devices available --json | python3 -c '
import json, sys
runtimes = json.load(sys.stdin)["devices"]
phones = [(name, d) for name in sorted(runtimes, reverse=True) if ".iOS-" in name
          for d in runtimes[name] if d["name"].startswith("iPhone 18 Pro") or d["name"].startswith("iPhone")]
phones.sort(key=lambda p: "18 Pro" not in p[1]["name"])
print(phones[0][1]["udid"])')"
scripts/run-xcodebuild.sh build/logs/simulator.log -project ProCam.xcodeproj -scheme ProCam -configuration Debug \
  -destination "platform=iOS Simulator,id=$udid" -derivedDataPath build/Simulator \
  -resultBundlePath build/Tests.xcresult -parallel-testing-enabled NO \
  CODE_SIGNING_ALLOWED=NO test
