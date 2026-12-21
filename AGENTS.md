# Working on DBGram

Rules for everyone who changes this repository: people and AI agents. `CLAUDE.md` imports this file.

DBGram is a native macOS viewer for database schemas. Version 2.0 moves it to the Schematic language (`.schm`);
see [PLAN.md](PLAN.md) for the plan and [the v2.0.0 milestone](https://github.com/n1klion/dbgram/milestone/1)
for the tasks.

## Writing schemas

To write or edit `.schm` files (the samples, test inputs, user schemas), read the guide first: `dbgram guide`
prints it, the source is [docs/writing-schemas.md](docs/writing-schemas.md). The loop is: edit, `dbgram check FILE --json`,
fix, `dbgram open FILE --table db.name`, `dbgram render FILE out.png`. The guide's code blocks are parsed by
`GuideTests`; keep them valid when you change the guide or the language.

## Language

**Everything written on GitHub is in English**: issues, pull requests, comments, commit messages, branch names,
code comments and every file in this repository.

## Issues first

1. Every change starts from a GitHub issue. If there is none, create it first (templates in
   `.github/ISSUE_TEMPLATE`), put it in the right milestone and add labels: a type (`enhancement`, `bug`,
   `documentation`) and an area (`area:schmkit`, `area:app`, `area:cli`, `area:release`, `area:workflow`).
2. Keep the issue up to date: tick its checklist, write down decisions and anything left for later. Work found
   along the way that is out of scope becomes a new issue, not part of the current change.
3. One issue, one branch, one pull request.

```sh
gh issue list --milestone v2.0.0          # what's planned
gh issue view 12                          # read the task, including "Depends on"
```

## Branches and pull requests

Git flow: `develop` is work in progress, `main` is released code only.

- Branch from `develop`: `feature/<issue>-<slug>`, `fix/<issue>-<slug>`, `docs/<issue>-<slug>`
  (e.g. `feature/12-schm-app`).
- Open the pull request into `develop` with the template; the body says `Closes #<issue>`.
- Before asking for review: `swift test` passes and `scripts/build-app.sh` builds.
- Releases use `release/vX.Y.Z` branches made by the **Start release** workflow (see README); never commit
  to `main` directly.

## Commits

[Conventional commits](https://www.conventionalcommits.org): `feat:`, `fix:`, `docs:`, `test:`, `refactor:`,
`ci:`, `chore:`, with an optional scope (`feat(schmkit): …`). Imperative mood, lowercase after the colon,
no period. Mention the issue in the body when it helps (`Refs #12`).

## Build, test, run

Tested with Xcode 26 (Swift 6), macOS 14+.

```sh
swift test                         # all tests
swift run DBGram samples/shop-postgres.schm # run the app from source
scripts/build-app.sh               # -> build/DBGram.app (--install, --universal)
scripts/screenshots.sh             # regenerate docs/images
```

The app binary is also the `dbgram` CLI (`dbgram help`). Use `dbgram check` to validate a schema and
`dbgram render` to look at it without opening a window.

## Layout

- `Sources/SchmKit`: Swift port of [schematic-core](https://github.com/n1klion/schematic/tree/main/crates/core),
  pinned to a schematic commit and checked against it by golden tests; tested by `SchmKitTests`.
- `Sources/DBGramCore`: app logic without UI (diagram model on SchmKit, auto layout, layout storage, diagnostics formatting, CLI arguments); tested by `DBGramCoreTests` (including `GuideTests` for the schema guide).
- `Sources/DBMLKit`: DBML parser, model and auto layout (pure Swift). In 2.0 it is only used by `dbgram convert`; tested by `DBMLKitTests`.
- `Sources/SchmConvert`: `dbgram convert` (DBML and Moon Modeler `.dmm` to `.schm`, with stored positions) and the Mongoose export; tested by `SchmConvertTests`.
- `Sources/UpdateKit`: update channel and feed rules, unit-tested without Sparkle or UI (`UpdateKitTests`).
- `Sources/DBGram`: the app (AppKit canvas, SwiftUI window, Sparkle updater) and the CLI.
- `samples/`: example `.schm` schemas (checked by the tests) and `samples/dbml/`, DBML inputs for `dbgram convert`.
- `docs/`: `writing-schemas.md` (bundled into the app) and the README images.
- `scripts/`: bundling, Sparkle helpers, `screenshots.sh`, stress generators (`gen-stress-schm.py` for `.schm`, `gen-stress.py` for DBML).

## SchmKit and schematic

`SCHEMATIC_VERSION` pins the schematic commit that SchmKit is ported from. `Tests/SchmKitTests/Fixtures` holds
copies of schematic's examples and docs, a corpus of broken inputs, and the output of the Rust CLI for each
file (`golden/`). `ConformanceTests` checks that SchmKit gives the same model and diagnostics.

To bump schematic:

1. Run `scripts/sync-schematic.sh` (uses `../schematic`, or `SCHEMATIC_DIR`, or an argument: a path or a commit).
   It needs `cargo` and `jq`. It rewrites the fixtures and `SCHEMATIC_VERSION` and prints what changed.
2. Fix SchmKit until `swift test` passes.
3. Commit fixtures and code together. CI does not need Rust: the goldens are in the repository.

Add a new broken input by dropping a `.schm` file into `Fixtures/broken` and running the script again.
The parse benchmark is skipped by default: `SCHMKIT_BENCH=1 swift test -c release --filter testParse2200TablesPerformance`
(budget: 300 ms).

## Releases and updates

The app updates itself with Sparkle 2 from GitHub Releases.

- **Keys.** Updates are signed with an EdDSA key pair. The public key is committed in
  `sparkle/public-ed-key.txt` and `scripts/build-app.sh` writes it to Info.plist as `SUPublicEDKey`
  (without the file it warns and builds without updater keys; the updater then stays off). The private key is the
  repository secret `SPARKLE_PRIVATE_KEY`. One-time setup, run locally by the maintainer:
  `scripts/sparkle-keys.sh` (runs Sparkle's `generate_keys`, which keeps the private key in the login Keychain,
  and writes the public key file), then `scripts/sparkle-keys.sh --upload` (exports the private key to a temporary
  directory, runs `gh secret set SPARKLE_PRIVATE_KEY` and deletes it; never prints the key). Back the key up:
  if it is lost, installed apps can only be updated by hand.
- **Feed.** `SUFeedURL` is `https://github.com/n1klion/dbgram/releases/latest/download/appcast.xml`, the
  `appcast.xml` asset of the latest stable release. One appcast lists all releases; pre-release items carry
  `<sparkle:channel>beta</sparkle:channel>` and only reach users who turned on "Include pre-releases" (the updater
  delegate returns `["beta"]` from `allowedChannels(for:)`, see `Sources/DBGram/Updater.swift`, rules in
  `Sources/UpdateKit`).
- **Release workflow** (`build.yml`, tag path): zips the app, signs the zip with Sparkle's `sign_update`
  (tools from `scripts/sparkle-tools.sh`: pinned version, SHA-256 checked; key passed via a temp file, never
  printed), adds an item with `scripts/make-appcast.py` to the appcast taken from the latest stable release,
  and uploads `appcast.xml` to the new release. A pre-release also overwrites `appcast.xml` on the latest stable
  release, so beta users see it. Without the secret (forks) the release is published without an appcast, with a warning.
  There must be at least one stable release for the feed URL to resolve.
- **Versions.** `CFBundleVersion` is `github.run_number`, which only grows, and Sparkle compares it;
  `CFBundleShortVersionString` is the tag. When bumping Sparkle, change both `Package.swift` and
  `scripts/sparkle-tools.sh` (version and checksum).
- **Bundle.** `build-app.sh` embeds `Sparkle.framework` (XPC services removed: the app is not sandboxed), adds the
  `@executable_path/../Frameworks` rpath and signs ad-hoc inside out: Autoupdate, Updater.app, the framework, the app.
  The updater starts only in GUI mode; `dbgram <command>` exits before it exists.

### Testing updates

- `scripts/test-appcast.sh` tests appcast generation (needs `xmllint`). CI runs it.
- `scripts/test-update.sh` builds 1.0.0 and 1.0.1 with a throwaway key pair, serves a local appcast on
  `127.0.0.1` and checks that the old build installs the new one. It uses the `DBGRAM_FEED_URL` override, which
  only builds made with `DEV_BUILD=1` (or debug builds) honour.
- By hand: build with `DEV_BUILD=1 SU_FEED_URL=http://127.0.0.1:8000/appcast.xml SPARKLE_PUBLIC_KEY_FILE=…`,
  sign the zip with `sign_update --ed-key-file`, build the item with `scripts/make-appcast.py`, serve with
  `python3 -m http.server`, and use Check for Updates….

## Style

- Match the surrounding code; keep changes focused on the issue.
- Docs are short and concrete; update README and `docs/` in the same pull request as the behavior they describe.
- Performance matters: the target is smooth pan and zoom with 2,000+ tables.
