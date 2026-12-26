# ProCam

An iPhone camera app for one phone, an iPhone 18 Pro on iOS 27. Swift 6, SwiftUI, Metal.

## Before you write code

1. Read `docs/spec/00-overview.md` and `docs/spec/01-shared-contracts.md` in full.
2. Read your work package and the tabs it names. `docs/spec/02-ios-camera-rules.md` is required for camera code.
3. Create only the files your package owns, then plug your part in (table *Plugging in* in the overview).

`docs/spec/` leads. If Apple's header or a real build proves it wrong, fix the spec in the same commit.

## Check on Linux before every push

```bash
scripts/install-swift-linux.sh ~/swift && export PATH="$HOME/swift/usr/bin:$PATH"   # once
scripts/check-linux.sh
```

It can't see type errors in code that uses Apple's frameworks. Re-read that code yourself before asking for a Mac build.

## Mac minutes

- Nobody has a Mac. GitHub's cloud Macs build the app, about 190 minutes a month in total.
- Merge a wave first, then run `app.yml` once. Never start a Mac build for one small change.
- Read the whole log and fix every error in it before the next run.
- Add each run to `docs/mac-minutes.md`. At 170 minutes, stop and tell the coordinator.
- How to start a run and read its log: `docs/spec/06-build-from-windows.md`.

## Rules

- Coding rules: `docs/spec/00-overview.md`, section *Coding rules*. No `try!`, `as!` or `fatalError`.
- Outside code: only from the first table in `docs/spec/05-reuse-register.md`, credited in `App/Resources/licences.json`.
- One branch and one pull request per package. Claude reviews and merges. Commit messages start with the package ID.
