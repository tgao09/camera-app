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
  CODE_SIGNING_ALLOWED=NO -only-testing:AppTests/FinishTests test && status=0 || status=$?
echo "=== Measured"; grep -hE 'film engine (ready|probe)' build/logs/simulator.log | cut -c1-2000 || true
# xcodebuild also succeeds when it finds no tests at all, so count them and name each one in the log.
[ -d build/Tests.xcresult ] || exit "$status"
xcrun xcresulttool get test-results tests --path build/Tests.xcresult > build/logs/tests.json
python3 - build/logs/tests.json <<'PY'
import json, sys
results = []
def walk(node):
    if node.get("nodeType") == "Test Case":
        results.append(node.get("result"))
        print(node.get("result"), node.get("name"), node.get("duration", ""))
        for child in node.get("children", []):
            if child.get("nodeType") == "Failure Message":
                print("    error:", child.get("name"))
    else:
        for child in node.get("children", []):
            walk(child)
print("=== Tests")
for node in json.load(open(sys.argv[1]))["testNodes"]:
    walk(node)
print("===", len(results), "tests,", results.count("Passed"), "passed")
if not results:
    sys.exit("No tests ran")
PY
exit "$status"
