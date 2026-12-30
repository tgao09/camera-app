# ProCam

An iPhone camera app for one phone, an iPhone 18 Pro on iOS 27. Swift 6, SwiftUI, Metal.

## Before you change code

1. Read `docs/status.md`: what works, what is unproven, what is left to do.
2. Read `docs/spec/00-overview.md`, then the tab about the part you change. `docs/spec/02-ios-camera-rules.md` is required for camera code.
3. The code on `main` is the truth. If a doc, Apple's header or a test on the phone says something else, fix the doc in the same commit.

## Check on Linux before every push

```bash
scripts/install-swift-linux.sh ~/swift && export PATH="$HOME/swift/usr/bin:$PATH"   # once
scripts/check-linux.sh
```

It can't see type errors in code that uses Apple's frameworks. Re-read that code yourself before asking for a Mac build.

## Mac minutes

- Nobody has a Mac. GitHub's cloud Macs build the app. They are free and unlimited while the repository is public.
- Merge everything that is ready first, then run `app.yml` once. A build takes 8 to 16 minutes, so don't start one for each small change.
- Read the whole log and fix every error in it before the next run.
- Add each run to `docs/mac-minutes.md`. If the repository becomes private again, only about 190 minutes a month are free: stop at 170 and ask the owner.
- How to start a run and read its log: `docs/spec/06-build-from-windows.md`.

## Rules

- Coding rules: `docs/spec/00-overview.md`, section *Coding rules*. No `try!`, `as!` or `fatalError`.
- Outside code: only from the first table in `docs/spec/05-reuse-register.md`, credited in `App/Resources/licences.json`.
- One branch and one pull request per change. Claude reviews and merges. Commit messages start with the ID of the part, such as `WP-41:`, or with `Docs:`.
- Keep personal details of the owner out of code, docs, commits and reports.
