# DBGram 2.0: plan

DBGram becomes a native macOS viewer for **Schematic** schemas (`.schm`), the language from
[n1klion/schematic](https://github.com/n1klion/schematic): PostgreSQL, MongoDB and ClickHouse in one text format,
with relationships across databases. DBML is no longer opened directly; `.dbml` and Moon Modeler `.dmm` files are
converted to `.schm` with `dbgram convert`. The app updates itself with Sparkle 2.

Work is tracked in GitHub issues, milestone **v2.0.0**. Everything written on GitHub (issues, PRs, commits,
docs) is in English.

## Decisions

| Topic | Decision |
|-------|----------|
| Format | `.schm` only. The full language: postgres, mongodb, clickhouse, cross-database refs, groups, diagrams |
| Engine | A Swift port of `schematic-core` (lexer, syntax tree, lowering, resolution, checks) as the `SchmKit` target. Pinned to a schematic commit; conformance is proven by golden tests against `schematic model` |
| Not ported (for now) | formatter, semantic diff, SQL/Mongoose export. Can be added later as separate issues |
| UI | DBGram's canvas (cached CALayer per table), plus MongoGram's pieces: embedded documents as dashed boxes beside their parent, embedding lines with a crow's foot for arrays, diagram picker, field inspector |
| Layout | DBGram's three auto layouts, extended to keep embeds next to their parent. Positions stay out of the text, stored per file and per diagram in `~/Library/Application Support/DBGram` |
| Old formats | `dbgram convert in.dbml|in.dmm [-o out.schm]`. DBMLKit stays only as a converter input; MongoGram's `.dmm` parser is ported for the same purpose |
| Auto-update | Sparkle 2, EdDSA-signed appcast built by the release workflow, "Check for Updates…" menu item, background checks |
| Agents | `docs/writing-schemas.md` (adapted from schematic) + `dbgram guide` prints it; `AGENTS.md` points agents to it |
| Version | v2.0.0 (breaking: `.dbml` no longer opens) |

## Workflow

- Each task is a GitHub issue in the milestone, with labels (`enhancement`, `bug`, `documentation`, plus area
  labels `area:schmkit`, `area:app`, `area:cli`, `area:release`).
- Branch from `develop`: `feature/<issue>-<slug>` (or `fix/…`, `docs/…`). The PR targets `develop` and says
  `Closes #<issue>`. Releases keep the existing `release/vX.Y.Z` flow.
- Conventional commit messages in English (`feat:`, `fix:`, `docs:`, `ci:`…).
- The rules live in `AGENTS.md` (read by every agent; `CLAUDE.md` imports it) and issue/PR templates.

## Tasks

Order: 1 → 2 → 3 → 4 → 5 → 6 → 7–11 in parallel → 13 → 14. Task 12 (Sparkle) only needs task 1.

1. **Workflow: issues-driven development.** `AGENTS.md` + `CLAUDE.md`, `.github/ISSUE_TEMPLATE` (feature, bug),
   PR template, area labels, milestone v2.0.0. Move open items from `TODO.md` to issues and delete it.
2. **SchmKit: lexer and syntax tree.** Comments, strings (`'''` with dedent), expressions, colors, numbers,
   quoted names; generic `terms [settings] { body }` grammar with error recovery and exact spans; diagnostics
   with line and column.
3. **SchmKit: model and lowering.** Project, databases (with aliases), tables, collections, embeds (named and
   inline, ids like `app.orders.shipping`), views, materialized views, dictionaries, columns and types
   (parametrized, nested, arrays), indexes, enums, notes, groups, diagrams, engine settings.
4. **SchmKit: resolution and checks.** Path lookup rules, composite columns, `db.*` / `*`, inline and standalone
   refs, cross-database refs, derived embedding and lineage relationships, per-engine known types and settings,
   all diagnostic codes from the spec.
5. **SchmKit: conformance suite.** Vendor `spec/examples` and the `schm` blocks of the docs; golden JSON from
   `schematic model` at the pinned commit; `scripts/sync-schematic.sh` refreshes fixtures and goldens; a
   2,200-table parse benchmark (target: well under 300 ms).
6. **App: switch to SchmKit.** Document type and UTI for `.schm` (DBGram as the default app), DocumentModel and
   renderer on the new model, engine badge per table, cross-database line style, groups, diagram picker
   (⌘[ / ⌘]) with a layout per diagram, diagnostics panel, live reload unchanged. Remove DBML from the app.
7. **App: MongoDB.** Collections, named and inline embeds as dashed boxes beside their parent, embedding lines
   (crow's foot for arrays), `_id`/required/array flags, inspector for fields, embeds, indexes and collection
   options (capped, ttl, validation…).
8. **App: PostgreSQL and ClickHouse.** Schemas (`billing.invoices`), enums, views and materialized views with
   lineage lines, dictionaries, ClickHouse engine settings and column options in the inspector.
9. **Auto layout for the new model.** Left to Right, Pipeline, Compact with embeds kept beside their parent,
   per-diagram layouts, undo as today.
10. **CLI for `.schm`.** `open --table db.name --diagram NAME --group NAME --ref db.table.column`, `check [--json]`
    with schematic's output format and codes, `render --diagram`, `guide`. `dbgram://` links updated.
11. **Converters.** `dbgram convert` from `.dbml` (DBMLKit) and `.dmm` (ported MoonKit parser), with a report of
    what could not be carried over; the result must pass `dbgram check`.
12. **Auto-update with Sparkle 2.** SPM dependency, framework embedded and signed in `build-app.sh` (universal),
    EdDSA public key in Info.plist, private key as the `SPARKLE_PRIVATE_KEY` secret, `generate_appcast` in the
    release workflow, appcast served from the latest release, pre-releases on a separate channel.
13. **Docs for agents and people.** `docs/writing-schemas.md` (rules, cheat sheet, per-engine recipes, common
    mistakes, diagnostics and fixes, the edit → `dbgram check` → `dbgram open` loop); its `schm` blocks are
    parsed by the tests. README rewrite, new samples (`shop-postgres`, `shop-mongo`, `analytics`), screenshots,
    `.schm` stress generator.
14. **Release v2.0.0.** Release notes with the migration path (`dbgram convert`), check that 1.x installs update
    to 2.0 by hand and 2.0 updates itself afterwards.

## Risks

- **Language drift.** Schematic changes daily. SchmKit is pinned to a commit; `sync-schematic.sh` plus the
  golden tests show what a bump breaks.
- **Sparkle without notarization.** EdDSA signatures protect the updates; Gatekeeper still blocks the first
  manual install, as today. Updates installed by Sparkle are not quarantined.
- **1.x users don't have Sparkle**, so the first 2.0 install is manual.
