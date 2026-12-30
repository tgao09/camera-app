# Mac minutes

**The repository is public since 30 December 2026, so GitHub's standard machines, `xcode-27` included, are free and unlimited.** The table goes on as a record of the builds.
If the repository becomes private again, about 190 minutes a month are free for the whole project. Stop at 170 then and ask the owner. GitHub then bills each job's time rounded up to whole minutes. Film engine runs go in this table too.

## December 2026

| Date (UTC) | Run | Job | Minutes | Total | Result |
| --- | --- | --- | --- | --- | --- |
| 26 Dec | Cloud build test, 2 runs | ipa | 2 | 2 | Green, before this repository's own build |
| 26 Dec | App build 1 | ipa | 1 | 3 | Green, WP-00 |
| 26 Dec | App build 2 | both | 3 | 6 | Green, WP-01 compiled at the first try. |
| 26 Dec | App build 3 | tests | 3 | 9 | Green, 11 of 11 tests passed in the Simulator |
| 26 Dec | Film engine build 1 | film-engine | 2 | 11 | Green, release film-engine-04abfa62 |
| 26 Dec | App build 4 | both | 1 | 12 | Red: CamCore used CGRect without importing CoreGraphics |
| 26 Dec | App build 5 | both | 4 | 16 | Green, wave 1 without WP-30, and WP-20. 68 of 68 tests passed |
| 26 Dec | App build 6 | both | 2 | 18 | Install file green with WP-11. Tests didn't compile: one #require inside another |
| 26 Dec | App build 7 | tests | 4 | 22 | Red: 77 of 78. The Simulator's encoder fell behind for one frame of a recorder test |
| 26 Dec | App build 8 | both | 5 | 27 | Install file green with the film engine in it. 92 of 93 tests passed, all of the engine's too. Red: the same recorder test as in build 7 |
| 26 Dec | App build 9 | both | 5 | 32 | Install file green with WP-10 and WP-22, both compiled at the first try. 106 of 107 tests passed. Red: a crash when a texture cache was freed while the GPU still used its textures |
| 26 Dec | App build 10 | both | 4 | 36 | Install file green with everything merged so far. No test ran: the app ended at launch, because the Simulator's Metal can't save the film engine's shaders |
| 26 Dec | App build 11 | both | 5 | 41 | Install file green, with the film engine starting in 5.3 s in the Simulator. 118 of 119 tests passed. Red: a dial test looked at the new lens a moment too early, fixed after this run |
| 26 Dec | App build 12 | both | 6 | 47 | Green: WP-15, 23, 24, 25, 26 and 40 compiled at the first try, 159 of 159 tests passed |
| 26 Dec | App build 13 | both | 1 | 48 | Red: two static lists of CFString in `DevelopFile.swift` (WP-32), which Swift 6 doesn't allow. The only errors with WP-23, 31, 32, 41 and 52 merged |
| 26 Dec | App build 14 | both | 7 | 55 | Green: WP-23, 31, 32, 41, 42 and 52 merged, 218 of 218 tests passed |
| 26 Dec | App build 15 | both | 8 | 63 | Green: WP-13 and WP-53 merged as well, 226 of 226 tests passed. This run holds the install file for the phone test |
| 27 Dec | App build 16 | both | 1 | 64 | Stopped: a newer push replaced it |
| 27 Dec | App build 17 | both | 1 | 65 | Red: `BakedLookFrames` (WP-51) called `FinishWork.settings`, which was in a private class |
| 27 Dec | App build 18 | both | 8 | 73 | Green: phone test fixes, WP-60 and WP-61, 244 of 244 tests passed |
| 27 Dec | App build 19 | both | 8 | 81 | Green: first build of WP-62, 248 of 248 tests passed |
| 27 Dec | App build 20 | both | 1 | 82 | Stopped: a newer push replaced it |
| 27 Dec | App build 21 | both | 8 | 90 | Red: the new picture of the export screen waited for a camera picture that screen doesn’t have. Meanwhile the Simulator’s encoder stood still for 30 seconds in two tests |
| 27 Dec | App build 22 | both | 8 | 98 | Red: the same again, with another export test |
| 27 Dec | App build 23 | both | 8 | 106 | Green: WP-62 complete, 249 of 249 tests passed. This run holds the install file for the next phone test, `ProCam-23` until 10 January |
| 27 Dec | App build 24 | tests | 4 | 110 | Probe for the exports that stop on the phone: the Simulator can't encode ProRes |
| 27 Dec | App build 25 | tests | 1 | 111 | Stopped: a newer push replaced it |
| 27 Dec | App build 26 | tests | 5 | 116 | Probe: crashed, the test made its adaptor too late |
| 27 Dec | App build 27 | tests | 7 | 123 | Probe: the reader's last sound buffers are empty and have no time |
| 27 Dec | App build 28 | tests | 4 | 127 | Probe: a sound input that isn't marked as finished stops the picture |
| 27 Dec | App build 29 | tests | 5 | 132 | Red on purpose: the new test for sound that ends early fails with the old code |
| 27 Dec | App build 30 | both | 8 | 140 | Green: exports end again, 250 of 250 tests. Install file `ProCam-30` until 10 January |
| 27 Dec | App build 31 | both | 2 | 142 | Red: `PhotoModel.mode` is private, so the app didn't compile |
| 27 Dec | App build 32 | both | 8 | 150 | Green: thin flares, photo crops, 252 of 252 tests. Install file `ProCam-32` until 10 January |
| 27 Dec | App build 33 | both | 8 | 158 | Green: stabilization while recording, final flares, 256 of 256 tests. Install file `ProCam-33` until 10 January |
| 30 Dec | App build 34 | both | 0 | 158 | Stopped before it began: build 35 has one more change. First build on a public repository |
| 30 Dec | App build 35 | both | 16, free | 158 | Green: pull requests 40, 41, 42, 44 and 45, 258 of 258 tests. Install file `ProCam-35` until 13 January |
| 30 Dec | App build 36 | tests | 0 | 158 | Stopped before it began: a newer push replaced it |
| 30 Dec | App build 37 | both | 0 | 158 | Stopped before it began: a newer push replaced it |
| 30 Dec | App build 39 | tests | 14, free | 158 | Green: Liquid Glass, both ways of holding the phone, 258 of 258 tests |
| 30 Dec | App build 40 | both | 0 | 158 | Never began: GitHub had no free Mac for 15 minutes and gave up. Start such a run again. Builds 38, 42 and 45 ended the same way |
| 30 Dec | App build 43 | both | 3, free | 158 | Stopped: a newer push replaced it |
| 30 Dec | App build 44 | both | 21, free | 158 | Red: upright shooting (pull request 50) compiled at the first try. One screenshot test gave the first turn of the screen only a second, and the app now starts upright |
| 30 Dec | App build 46 | tests | 14, free | 158 | Green: pull requests 47, 48, 51, 52 and 53 together, 259 of 259 tests |
| 30 Dec | App build 48 | tests | 14, free | 158 | Green: the Film Fridge (pull request 49), 262 of 262 tests. Its swatches were still empty on the screenshot, so they are kept in a model with a test now. Build 41 was stopped by a newer push |
| 30 Dec | App builds 49, 50, 51 and 53 | both, tests | 0 | 158 | Never began: no free Mac for 15 minutes |
| 30 Dec | App build 52 | ipa | 4, free | 158 | Green: only the install file, `ProCam-52` until 13 January, with pull requests 47 to 55 |
| 30 Dec | App build 54 | tests | 16, free | 158 | Green: the code of build 52 and a branch that hides the controls, 264 of 264 tests |
| 30 Dec | App build 55 | both | 16, free | 158 | Green: pull requests 56 and 57, 265 of 265 tests. Install file `ProCam-55` until 13 January |

From 27 December, 21:50 UTC, to 30 December GitHub started no jobs, not even the Linux check, and named failed payments or the spending limit. Jobs run again since the repository became public.
