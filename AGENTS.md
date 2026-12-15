# Working on DBGram

Rules for everyone who changes this repository: people and AI agents. `CLAUDE.md` imports this file.

DBGram is a native macOS viewer for database schemas. Version 2.0 moves it to the Schematic language (`.schm`);
see [PLAN.md](PLAN.md) for the plan and [the v2.0.0 milestone](https://github.com/n1klion/dbgram/milestone/1)
for the tasks.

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

- `Sources/DBMLKit`: DBML parser, model and auto layout (pure Swift). In 2.0 it is only used by `dbgram convert`.
- `Sources/SchmConvert`: `dbgram convert` (DBML and Moon Modeler `.dmm` to `.schm`, with stored positions); tested by `SchmConvertTests`.
- `Sources/SchmKit` (2.0): Swift port of [schematic-core](https://github.com/n1klion/schematic/tree/main/crates/core),
  pinned to a schematic commit and checked against it by golden tests.
- `Sources/DBGramCore`: app logic without UI (diagram model on SchmKit, auto layout, layout storage, diagnostics formatting); tested by `DBGramCoreTests`.
- `Sources/DBGram`: the app (AppKit canvas, SwiftUI window) and the CLI.
- `samples/`: example schemas, also parsed by the tests. `scripts/`: bundling, screenshots, generators.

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

## Style

- Match the surrounding code; keep changes focused on the issue.
- Docs are short and concrete; update README and `docs/` in the same pull request as the behavior they describe.
- Performance matters: the target is smooth pan and zoom with 2,000+ tables.
