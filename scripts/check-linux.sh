#!/usr/bin/env bash
# Everything that can be checked without a Mac. Run it before every push.
set -euo pipefail
cd "$(dirname "$0")/.."
(cd Packages/CamCore && swift test 2>&1 | tail -n 3)
find App AppTests -name '*.swift' -print0 | xargs -0 swiftc -frontend -parse -swift-version 6
python3 - <<'PY'
import json, pathlib, re, sys
bad = []
for path in [*pathlib.Path("App").rglob("*.swift"), *pathlib.Path("Packages").rglob("Sources/**/*.swift")]:
    for number, line in enumerate(path.read_text().splitlines(), 1):
        code = line.split("//")[0]
        if re.search(r"\btry!|\bas!|\bfatalError\(", code):
            bad.append(f"{path}:{number}: {line.strip()}")
        if re.search(r"static let \w+: .*(CFString|CFDictionary|: Any\b|\bAny\])", code) or re.search(r"static let \w+ = \[ *kC\w", code):
            bad.append(f"{path}:{number}: a static let of a type that isn't Sendable doesn't compile, make it static var {{ }}")
# On Linux Foundation brings CGRect and its members, on Apple's systems it doesn't.
for path in pathlib.Path("Packages").rglob("*.swift"):
    text = path.read_text()
    if re.search(r"\bCG(Rect|Size|Point|Float|Vector)\b", text) and "import CoreGraphics" not in text:
        bad.append(f"{path}: uses CGRect or its kin, so it needs #if canImport(CoreGraphics) import CoreGraphics #endif")
for path in pathlib.Path("AppTests").rglob("*.swift"):
    for number, line in enumerate(path.read_text().splitlines(), 1):
        if len(re.findall(r"#(?:require|expect)\(", line)) > 1:
            bad.append(f"{path}:{number}: one #require or #expect inside another doesn't compile")
for path in pathlib.Path("App/Resources").glob("*.json"):
    json.loads(path.read_text())
# Real parts replace the fakes as packages land. Once the test bench exists (WP-13), none may be left.
environment = pathlib.Path("App/AppEnvironment.swift")
if environment.exists():
    code = re.sub(r"//[^\n]*", "", environment.read_text())
    live = re.search(r"static func live\(.*?(?=\n    (?:@\w+ )*static func |\Z)", code, re.S)
    fakes = sorted(set(re.findall(r"\bFake\w+", live.group(0)))) if live else ["no live() found"]
    if fakes:
        print("live() still uses:", ", ".join(fakes))
        if list(pathlib.Path("App/Diagnostics").glob("BenchRunner*.swift")):
            bad.append(f"{environment}: live() still uses {', '.join(fakes)}")
if bad:
    sys.exit("Not allowed (see the coding rules):\n" + "\n".join(bad))
print("Linux checks passed")
PY
