#!/usr/bin/env python3
"""Reads a report of the phone's test bench and says what follows from it.

    scripts/read_report.py report-2026-12-27-0915.json

The pass rules are in docs/spec/10-tests-and-report.md, and the app checks takes by BenchRules.swift. This script works
from the numbers again, so a wrong verdict of the app shows up too. It exits with 1 when something failed."""
import json
import sys

MOST_GAP_ERROR_MS, MOST_CLOSE_SECONDS, MOST_PREVIEW_MS = 1.0, 10.0, 12.0
# iOS counts the times of its own recordings in 600 a second.
MOST_MOVIE_FILE_GAP_ERROR_MS = 1.7
LEAST_DRAWN, MOST_DEVELOP_MS, MOST_EXPOSURE_ERROR = 23.0, 30.0, 0.05
CODECS = {"proRes422HQ": ["apch"], "proRes422": ["apcn"], "proRes422LT": ["apcs"], "proResRAW": ["aprn", "aprh"], "hevc10": ["hvc1", "hev1"]}
NAMES = {1: "Formats", 2: "Controls", 3: "Layouts", 4: "Lenses", 5: "Pro Video Storage", 6: "ProRes Log 2",
         7: "ProRes, fallback", 8: "HEVC Log 2", 9: "Open gate", 10: "Preview", 11: "Clip point", 12: "Own Log speed",
         13: "Photos", 14: "Film engine", 15: "Interruption"}
# What changes when a check fails, and who acts.
MEANS = {
    1: "WP-10: a mode is missing. Compare FormatChoice with `formats` in the report.",
    2: "WP-10 and WP-20: see which mixes of manual values are refused, in the values `mixes…`.",
    3: "WP-10: a layout that starts and delivers nothing. The first one that isn't switched off is the default, see Layouts.",
    4: "WP-10: changing lenses. WP-21 if the rail offers a stop that doesn't work.",
    5: "WP-11: ProRes needs this space or a drive. Without it, HEVC is the default (WP-52 has the choice).",
    6: "WP-11: the main way to record. With `movieFile` in use (see Layouts), looks and zebras are off while filming Log.",
    7: "WP-11: the fallback way to record. No change while check 6 passes.",
    8: "WP-11: recording without reserved space.",
    9: "WP-10 and WP-11: open gate. WP-50 needs the `rawDual` part.",
    10: "WP-12 for the plain picture, WP-23 for the stripes, WP-40 for the values `look…`.",
    11: "WP-23: the stripes keep their careful built-in values. The calibration can run again from the drawer.",
    12: "WP-50: own Log is only worth showing when this passes. At half size it may still be.",
    13: "WP-15 for size and exposure, WP-32 for the brightness of developed photos.",
    14: "WP-40: the baked LUTs are the live looks from now on. WP-30 looks at speed or colors.",
    15: "WP-11 and WP-25: a take must survive the lock button. This comes before everything else.",
}


def number(value):
    """Numbers that JSON can't hold are words in the report. nan compares as false with everything."""
    try:
        return float(value)
    except (TypeError, ValueError):
        return float("nan")


def close(value, wanted):
    return abs(number(value) - wanted) <= wanted * MOST_EXPOSURE_ERROR


def judge_take(take):
    """The same rules as BenchRules.problems."""
    result, found = take["result"], []
    mode = result["plan"]["mode"]
    seconds, frames = result["durationSeconds"], result["videoFrames"]
    rate = mode["rate"]["frames"] / mode["rate"]["seconds"]
    wanted_end = "interrupted" if take["check"] == 15 else "user"
    if result["endReason"] != wanted_end:
        found.append(f"ended by {result['endReason']}")
    if result["failedAppends"]:
        found.append(f"{result['failedAppends']} failed appends")
    if result["droppedFrames"] > max(1, int(seconds / 20)):
        found.append(f"{result['droppedFrames']} dropped frames")
    if frames == 0 or frames < (take["wantedSeconds"] * 0.9 - 1) * rate:
        found.append(f"only {frames} frames")
    if number(take.get("stopToClosedSeconds")) > MOST_CLOSE_SECONDS:
        found.append(f"closed after {take['stopToClosedSeconds']:.1f} s")
    file = take.get("readBack")
    if not file:
        return found + [f"can't be read back: {take.get('readBackError')}"]
    if abs(file["frames"] - frames) > 1:
        found.append(f"{file['frames']} frames in the file, {frames} counted")
    if (file["width"], file["height"]) != (mode["width"], mode["height"]):
        found.append(f"{file['width']}x{file['height']} instead of {mode['width']}x{mode['height']}")
    if file["codec"] not in CODECS.get(mode["codec"], []):
        found.append(f"codec {file['codec']}")
    if not number(file["gapWorstErrorMs"]) <= (MOST_MOVIE_FILE_GAP_ERROR_MS if take["layout"] == "movieFile" else MOST_GAP_ERROR_MS):
        found.append(f"frames up to {number(file['gapWorstErrorMs']):.2f} ms off")
    if mode["codec"] != "proResRAW" and (file.get("logTransfer"), file.get("matrix")) != ("AppleLog2", "ITU_R_2020"):
        found.append(f"color tags {file.get('logTransfer')}, {file.get('matrix')}")
    if mode["codec"] == "proResRAW" and not file.get("metadata"):
        found.append("no metadata, which developing RAW needs")
    return found


def judge_preview(values):
    found = []
    for prefix, name in (("", "plain"), ("look.", "film look")):
        if prefix and "look.drawn" not in values:
            continue
        time, drawn = number(values.get(prefix + "gpuWorstMs")), number(values.get(prefix + "drawnPerSecond"))
        # One second measured by a timer can miss one more frame than the picture did.
        worst = number(values.get(prefix + "drawnWorstSecond", LEAST_DRAWN))
        if not time < MOST_PREVIEW_MS:
            found.append(f"{name}: GPU {time:.1f} ms" if prefix + "gpuWorstMs" in values else f"{name}: no GPU time was measured")
        if not (drawn >= LEAST_DRAWN and worst >= LEAST_DRAWN - 1):
            found.append(f"{name}: {drawn:.1f} frames a second drawn, {worst:.1f} in the worst one")
    return found


def judge_own_log(values):
    found = []
    if not number(values.get("alone.developed")) > 0:
        found.append("no frame was developed")
    if not number(values.get("alone.gpu95thMs")) < MOST_DEVELOP_MS:
        found.append(f"95 of 100 frames within {number(values.get('alone.gpu95thMs')):.1f} ms")
    if number(values.get("alone.missed")) != 0:
        found.append(f"{number(values.get('alone.missed')):.0f} missed frames")
    if any(level in str(values.get("alone.heat")) for level in ("serious", "critical", "shutdown")):
        found.append("too hot")
    return found


def judge_photos(values):
    found = []
    for key in sorted(values):
        name, _, what = key.rpartition(".")
        is_bayer = name.endswith("bayer12") or name == "longShutter"
        if what == "error":
            found.append(f"{name}: {values[key]}")
        elif what == "size":
            width, height = (number(side) for side in str(values[key]).split("x"))
            wanted = (4032, 3024) if is_bayer else (8064, 6048)
            # With a crop iOS may deliver a smaller picture, and nothing was promised about it.
            if not name.startswith(("mm48", "mm200")) and not (close(width, wanted[0]) and close(height, wanted[1])):
                found.append(f"{name} is {values[key]}")
        elif what == "announced" and f"{name}.size" not in values:
            found.append(f"{name} can't be read")
        elif what == "shutter" and is_bayer:
            wanted = 1 / 15 if name == "longShutter" else 1 / 60
            if not (close(values[key], wanted) and close(values.get(f"{name}.iso"), 200)):
                found.append(f"{name}: {number(values[key]):.4f} s, ISO {values.get(f'{name}.iso')}")
    return found


def judge_open_gate(values, takes):
    """RAW may go into the phone in two ways, and one that works is enough."""
    found, raw, works = [], [], False
    for take in takes:
        problems = [f"{take['layout']}: {problem}" for problem in judge_take(take)]
        if take["result"]["plan"]["mode"]["codec"] == "proResRAW":
            if take["result"]["endReason"] == "user" and take.get("readBack"):
                works, raw = True, problems
            elif not works:
                raw += problems
        else:
            found += problems
    # What isn't about a take, such as a part that never started.
    for key, text in values.items():
        name = key.split(".")[0]
        if key.endswith(".error") and not key.endswith("decoded.error") and (name == "log" or not works):
            (found if name == "log" else raw).append(f"{name}: {text}")
    return found + raw


def judge(check, takes):
    """What the numbers say. Checks without a number to compare keep the errors of the app."""
    values = check["values"]
    if check["id"] == 9:
        return judge_open_gate(values, takes)
    if check["id"] in (6, 7, 8, 15) and takes:
        found = [f"{take['layout']}: {problem}" for take in takes for problem in judge_take(take)]
        return found
    if check["id"] == 10 and "drawn" in values:
        return judge_preview(values)
    if check["id"] == 12 and "alone.developed" in values:
        return judge_own_log(values)
    if check["id"] == 13:
        return judge_photos(values)
    return []


def print_layouts(checks, takes, settings):
    """What each layout did, and which one the app now uses: the first in its order that isn't switched off."""
    print("\nLayouts")
    off = {(entry["mode"], entry["layout"]) for entry in settings.get("layouts", []) if not entry["works"]}
    modes = {}
    for take in takes:
        mode, layout = take["result"]["plan"]["mode"], take["layout"]
        # The takes of check 12 come from the app and not from the camera, so they prove no layout.
        if take["check"] in (12, 15):
            continue
        rate = mode["rate"]
        key = f"{mode['source']}-{mode['width']}x{mode['height']}-{rate['frames']}:{rate['seconds']}-{mode['codec']}"
        modes.setdefault(key, {})[layout] = not judge_take(take)
    for key, tried in modes.items():
        order = ["rawDual" if key.startswith("raw") else "singleStream", "movieFile"]
        default = next((layout for layout in order if (key, layout) not in off), order[0])
        told = ", ".join(f"{layout} {'works' if works else 'has problems'}" for layout, works in tried.items())
        print(f"  {key}: {told}. The app uses {default}.")
    if not modes:
        print("  No take was recorded, so nothing is proven.")
    values = checks.get(3, {}).get("values", {})
    for layout in ("singleStream", "rawDual", "movieFile", "movieFileRAW", "photo"):
        if f"{layout}.works" in values:
            print(f"  {layout}: {'starts' if values[f'{layout}.works'] == 'yes' else 'does not start'}, "
                  f"cost {values.get(f'{layout}.hardwareCost', '?')}")


def print_numbers(checks):
    """Answers that other packages wait for."""
    print("\nAnswers for other packages")
    photos, gate = checks.get(13, {}).get("values", {}), checks.get(9, {}).get("values", {})
    controls = checks.get(2, {}).get("values", {})
    lines = []
    if "allByHand" in controls:
        lines.append(f"WP-20: iris, shutter and ISO together by hand: {controls['allByHand']}")
    if "live.missing" in gate:
        lines.append(f"WP-50: live RAW frames lack: {gate['live.missing']}. Packing: {gate.get('live.packing')}")
    if "rawWay" in gate:
        ways = {"rawDual": "with the app's recorder (in ordinary space if the log says so)", "movieFile": "recorded by iOS itself", "none": "not at all"}
        lines.append(f"WP-11: RAW inside the phone works {ways.get(gate['rawWay'], gate['rawWay'])}")
    if "rawDual.decoded.missing" in gate:
        lines.append(f"WP-50: decoded RAW frames lack: {gate['rawDual.decoded.missing']}")
    if "bayerOffsetEV" in photos:
        offset = number(photos["bayerOffsetEV"])
        lines.append(f"WP-32: set DevelopRAW.offsetEV(.bayer12) to {offset:+.2f}" if abs(offset) > 0.1
                     else f"WP-32: both kinds of RAW are equally bright ({offset:+.2f} stops)")
    bright = [number(photos[key]) for key in photos if key.endswith(".brightest")]
    if bright and max(bright) <= 1.02:
        lines.append("WP-32: developed photos stop at 1.0. If a lamp was in the picture, raise extendedDynamicRangeAmount.")
    print("\n".join(f"  {line}" for line in lines) or "  None were measured.")


def main(path):
    with open(path, encoding="utf-8") as file:
        report = json.load(file)
    if report.get("schema") != 1:
        sys.exit(f"This script reads schema 1, and the report has {report.get('schema')}.")
    app, device, storage = report.get("app", {}), report.get("device", {}), report.get("proStorage", {})
    print(f"ProCam {app.get('version')} build {app.get('build')} ({app.get('commit')}) on {device.get('model')}, "
          f"iOS {device.get('ios')} ({device.get('iosBuild')}), Pro Video Storage {storage.get('status')}")
    if app.get("fakeParts"):
        print("Test parts, so this says nothing about a real camera:", ", ".join(app["fakeParts"]))
    checks, takes = {check["id"]: check for check in report["checks"]}, report["takes"]
    for problem in checks.get(0, {}).get("errors", []):
        print("Before the test:", problem)

    failed = []
    for number_, name in NAMES.items():
        check = checks.get(number_)
        if not check:
            print(f"{number_:3} {name:18} NOT RUN")
            continue
        found = judge(check, [take for take in takes if take["check"] == number_])
        status = check["status"]
        verdict = {"passed": "passed", "failed": "FAILED", "skipped": "skipped", "unsure": "UNCLEAR"}.get(status, status)
        if found and status != "skipped":
            verdict = "FAILED"
        note = " (the app says it passed)" if status == "passed" and found else ""
        print(f"{number_:3} {name:18} {verdict}{note}, {check['seconds']:.0f} s")
        for take in takes:
            missing = (take.get("readBack") or {}).get("missingAtSeconds")
            if take["check"] == number_ and missing:
                print(f"      {take['layout']}, frames missing at: {', '.join(f'{time:.1f} s' for time in missing)}")
        for key, text in check["values"].items():
            if key.endswith(".skipped") and isinstance(text, str):
                print(f"      Left out: {key.removesuffix('.skipped')}. {text}")
        # The app says the same things in its own words, so its errors come only where the numbers are silent.
        for line in found or check["errors"]:
            print(f"      - {line}")
        if check.get("answer"):
            print(f"      Answers: {check['answer']}")
        if verdict == "FAILED":
            failed.append(number_)
        if found and check["errors"]:
            for line in dict.fromkeys(check["errors"]):
                print(f"      The app: {line}")

    print_layouts(checks, takes, report.get("settings", {}))
    print_numbers(checks)
    print("\nWhat to do")
    for number_ in failed:
        print(f"  {number_}. {MEANS[number_]}")
    if not failed:
        print("  Nothing failed.")
    if report.get("log"):
        print(f"\n{len(report['log'])} warnings and errors in the log. The last ones:")
        for line in report["log"][-5:]:
            print("  " + str(line)[:300])
    return 1 if failed else 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1]))
