# DBGram

A fast, native macOS viewer for database schemas written in **Schematic** (`.schm`): PostgreSQL, MongoDB and
ClickHouse in one text file, with relationships that cross databases.

I built it because big schemas got too slow to view in the browser. DBGram draws a `.schm` file natively, so
panning and zooming stay smooth even with thousands of tables, and it reloads the diagram every time you save
the file, so it works well next to an editor or an AI agent.

![DBGram showing an online-shop schema in dark mode, with the orders table selected](docs/images/overview-dark.png)

> **About Schematic.** `.schm` is the file format of [Schematic](https://github.com/n1klion/schematic), and
> DBGram contains a Swift port of its parser (`SchmKit`), pinned to a Schematic commit and checked against it
> by golden tests. Schematic also has a command line, a formatter, diff and SQL/Mongoose export; DBGram
> views, checks and renders, edits tables, fields and relationships, and writes collections as Mongoose schemas.

## Features

- **Three engines, one file.** `postgres`, `mongodb` and `clickhouse` databases side by side. Tables get an
  engine badge; relationships between databases are drawn in their own dashed style.
- **PostgreSQL:** schemas (`billing.invoices`), enums, views and materialized views, indexes, checks, defaults, notes.
- **MongoDB:** collections with their inline objects as a tree of fields that folds, named embeds drawn as dashed
  boxes beside their parent, embedding lines with a crow's foot for arrays, required and array markers, references
  between collections, collection options and indexes in the inspector.
- **ClickHouse:** engines, `order_by`, partitioning and TTL, materialized views, dictionaries, column codecs.
  Views and materialized views are joined to their sources and targets by dotted **lineage** lines.
- **Fast.** Each table is drawn once into a cached Core Animation layer, so pan, zoom and drag only move
  GPU textures. A schema with 2,200 tables opens in a few hundred milliseconds.
- **Live reload.** Keep editing the `.schm` in your editor; every open window updates when you save. This works
  with editors that save by replacing the file, and with files that are deleted and recreated (e.g. by
  `git checkout`). Tables you dragged stay where you put them. Mistakes are listed with line numbers and the rest
  still renders.
- **Edits on the diagram.** Windows open read-only; the **Edit** switch in the toolbar turns editing on and shows a
  bar above the diagram, and the inspector becomes a list of fields to edit in place: name, type, array, required,
  note and order. Add, rename, copy, paste and delete tables, collections and fields, change header colors, and add,
  change or delete relationships; the same actions are in the right-click menu. The `.schm` stays the source of
  truth: only the affected text is rewritten, refs, indexes, groups, diagrams and lineage follow a rename, tables
  keep their place, and ⌘Z undoes it. Deleting a table or field also deletes its refs and indexes; a table that a
  view reads from, or an embed that a field uses, is kept until those are gone. The `_id` of a collection is fixed.
  Text inside SQL, expressions and engine settings (`as:`, `` `lower(email)` ``, `order_by`) is not touched. Pasted
  schemas and files with syntax errors can't be edited.
- **Groups and diagrams.** `group` draws a colored cluster; `diagram` is a named view with its own layout.
  Pick them in the toolbar or step through them with ⌘[ / ⌘].
- **Auto layout in three styles** (the Arrange button in the toolbar): Left to Right, Pipeline (along the data
  lineage) and Compact. Embedded documents stay next to their collection. Each file remembers its style per
  diagram, and ⌘Z undoes an arrange.
- **Relationships you can inspect.** Click a line to highlight it and its columns, and read it in plain words:
  one/many, optional ends, cross-database, `on delete` / `on update`.
- **Notes and colors.** Hover a column or table header to read its note; the inspector shows notes, indexes,
  enum values and engine settings.
- **Light and dark mode**, PNG export (the whole diagram or just the visible area), find (⌘F), paste a schema
  from the clipboard.
- **Command line and automatic updates:** see below.

| Click a relationship across databases | MongoDB embeds | ClickHouse lineage |
| --- | --- | --- |
| ![The app.orders.userId to main.users.id relationship selected, with its explanation in the inspector](docs/images/cross-db-light.png) | ![The shop MongoDB sample, checkout diagram, with orders.items and orders.shipping as embedded documents](docs/images/mongo-embeds-light.png) | ![A materialized view joined to its source and target by dotted lineage lines](docs/images/clickhouse-lineage.png) |

![The orders.customer_id to customers.id relationship selected in the PostgreSQL sample](docs/images/relationship-light.png)

## Install

Download the latest `DBGram-*.zip` from [Releases](https://github.com/n1klion/dbgram/releases), unzip it and move `DBGram.app` to
`/Applications`.

The app is not notarized, so macOS blocks it the first time you open it. Right-click it and choose
**Open**, or allow it under **System Settings → Privacy & Security → Open Anyway**. You can also clear the
quarantine flag:

```sh
xattr -dr com.apple.quarantine /Applications/DBGram.app
```

Requires macOS 14 or later, on Apple Silicon or Intel.

### Updates

From 2.0 on, DBGram updates itself with [Sparkle](https://sparkle-project.org): it checks GitHub Releases once a
day, and **DBGram → Check for Updates…** checks right away. **DBGram → Settings** (⌘,) → **Updates** lets you turn automatic
checks and automatic download and install on or off. Updates are signed with an EdDSA key, so a download that
was not built by this project is refused.

If you have 1.x, install 2.0 by hand once, as above; it cannot update itself because 1.x has no updater.
Pre-releases (betas) are skipped unless you turn on **Include pre-releases** there.

## Try it

Open one of the sample schemas in [`samples/`](samples):

- [`shop-postgres.schm`](samples/shop-postgres.schm): an online shop in PostgreSQL with groups, diagrams, colors, notes, enums, a view and a materialized view.
- [`shop-mongo.schm`](samples/shop-mongo.schm): the same shop in MongoDB, with named and inline embeds, arrays of subdocuments, a capped collection, groups and diagrams.
- [`analytics.schm`](samples/analytics.schm): PostgreSQL, MongoDB and ClickHouse together, with cross-database references, a materialized view and a dictionary.
- [`samples/dbml/`](samples/dbml): old DBML files, inputs for `dbgram convert`.

```sh
open -a DBGram samples/analytics.schm
```

## Command line

The app binary doubles as a `dbgram` command, so scripts and AI agents can open and check schemas.
`scripts/build-app.sh --install` links it into `/usr/local/bin`; with a downloaded release, link it yourself:

```sh
ln -sf /Applications/DBGram.app/Contents/MacOS/DBGram /usr/local/bin/dbgram
```

```sh
dbgram open schema.schm                          # open in the app (reuses the window if it's already open)
dbgram open schema.schm --table orders           # ...and select and center a table (`shop.orders` works too)
dbgram open schema.schm --diagram Checkout       # show one diagram
dbgram open schema.schm --group catalog          # ...or one group (not together with --diagram)
dbgram open schema.schm --ref orders.customer_id # select a relationship by one of its columns
dbgram check schema.schm... [--json] [--strict]  # same output as `schematic check`; exit 1 on errors
dbgram render schema.schm out.png [--diagram NAME | --group NAME] [--style left-right|pipeline|compact] [--dark] [--scale 2]
dbgram guide [--path]                            # print the guide to writing .schm files (for agents)
dbgram convert in.dbml|in.dmm [-o out.schm]      # migrate a DBML or Moon Modeler file (see Migrating from 1.x)
dbgram help
```

`open` checks the table, diagram, group and relationship names before it opens anything. Short names work
when they are unambiguous (`orders` for `shop.orders`); on a typo or an ambiguous name it prints the valid
names, a "did you mean" suggestion, and exits with status 1. `render` checks names the same way.

`check` prints `file:line:col: severity[code]: message` for each diagnostic, or with `--json` a list of
`{file, diagnostics}`, exactly like `schematic check`. It exits with 1 on errors (with `--strict` also on
warnings), 2 when a file can't be read or the command line is wrong. `FILE` can be `-` for standard input.

The app live-reloads the file on save, so an agent can edit the `.schm`, run `dbgram check`, and the open
window updates by itself. `open` sends a `dbgram://open?path=…&table=…&diagram=…&group=…&ref=…` link to the
running app, and the same links work from `open "dbgram://…"`. `guide` reads `writing-schemas.md` from the
app bundle (from `docs/` when run with `swift run`).

`convert` writes the `.schm` to `-o`, or to standard output without it; `--db NAME` names the database, and the
table positions stored for the old file are kept (`--keep-layout`, with `-o`). Notes about what was not carried
over go to standard error, and the exit status is 1 when the result has errors.

## Controls

| Action | How |
| --- | --- |
| Pan | two-finger scroll, space + drag, or right-drag |
| Zoom | pinch, ⌘/ctrl + scroll, mouse wheel, ⌘= / ⌘- |
| Fit / 100% | ⌘0 or `F` / ⌘1 |
| Show or hide the inspector | ⌥⌘I |
| Find a table or column | ⌘F, then Enter |
| Focus a table | double-click it, or click it in the sidebar |
| Turn editing on or off | **Edit** in the toolbar, or ⌘E |
| Rename a table, collection or field | edit its name in the inspector (Return or leaving the field saves, Esc cancels), or right-click it ▸ *Rename…* |
| Name a field, table or collection | Latin letters, digits and `_`, not starting with a digit; at most 63 characters in PostgreSQL; not the name of another field of the same table or object, or of another table. The *New field*, *New table* and *Rename* windows say what is wrong as you type. In the inspector a name is checked when you press Return or leave it: a refused one is outlined in red and the reason shows at the bottom of the window until you change it. A name already in the file that breaks the rules is outlined in red too. Letters from another alphabet that look Latin are named in the message. Clearing a name brings the old one back |
| Lock field names to a style | **Settings** (⌘,) ▸ **Types** ▸ *Field names*: snake_case, camelCase or kebab-case for each kind of database; names already in the file stay |
| Change a field's type | pick it in the inspector (*Settings ▸ Types* chooses which types the menu shows). An object with fields can get another type too: it asks first, since its fields go with it |
| Make a field an array or required | the *ARR* and *REQ* boxes in the inspector |
| Change the order of fields | drag the ✥ handle in the inspector (an object moves with its fields, open or closed), or select the field and press ⌥↑ / ⌥↓ |
| Edit a note | the *Note* field of a table, or the bubble next to a field, in the inspector |
| Choose and order the types in the menus | **Settings** (⌘,) ▸ **Types** |
| All actions for a table, field or relationship | right-click it |
| Add a table or collection | *Table* in the edit bar (it goes to the middle of what is on screen, and the view scrolls to it when that place is taken), or right-click the background ▸ *Add Table…* (it goes where you clicked) |
| Add a field | fill in the *New field* line in the inspector, or right-click a table ▸ *Add Field to …* |
| Change a table's header color | the color square next to its name in the inspector, or right-click it ▸ *Header Color…*; the title turns white or dark, whichever reads better on that color |
| Add fields to a MongoDB object | give a field the type `Object`, then click *+* next to it in the inspector: a new line opens inside the object (Return adds the field, Esc or leaving it empty drops it) |
| Fold or unfold an object | click the arrow in front of it |
| Show objects beside their collection, as separate cards | View ▸ *Show Objects Inside Cards or Beside Them* |
| Add a relationship | *Relationship* in the edit bar, then click one field or table header and the other (a header stands for the key; Esc cancels), or right-click a field to start from it or to pick from a list |
| Change or delete a relationship | click its line, then *Change* or *Delete* in the edit bar |
| Copy and paste a field or tables | select a field (click its row) or one or more tables, ⌘C, then select where it goes and ⌘V, or use *Copy* / *Paste* in the right-click menu. A field takes its type, settings, note and relationship along, and an object everything inside it; it goes after the selected field, into the selected object, or at the end of the selected table. Tables keep their fields, indexes and settings and go next to the ones they were copied from, or where you right-clicked; they are in no group or diagram yet. A taken name gets `_copy`, `_copy2`, … (`Copy` with camelCase field names). In another database paths get the database in front, so they still point at the same tables; a field typed with an embed needs that embed there. The clipboard also holds the `.schm` text, for an editor or a chat |
| Delete the selected field, tables or relationship | ⌫ (click the field row first), the trash button of a table in the inspector, or *Delete* in the edit bar for a relationship; a table with fields or relationships asks first (⌘Z brings it back either way) |
| Inspect a relationship | click its line; double-click to zoom to both tables |
| Move a table | drag it (saved per file in `~/Library/Application Support/DBGram`) |
| Select several tables | drag a rectangle on the background (⇧ adds to the selection), ⌘-click or ⇧-click (canvas or sidebar), ⌘A |
| Move the selection | drag any selected table, or arrow keys (⇧ = 10 pt) |
| Undo / redo a move, an auto-arrange or an edit | ⌘Z / ⌘⇧Z |
| Show a diagram or group | the picker in the toolbar, or ⌘[ / ⌘] |
| Re-arrange everything | ⌘⇧L or the Arrange button (its arrow picks Left to Right, Pipeline or Compact) |
| Paste a schema from the clipboard | ⌘⇧V |
| Export PNG: whole diagram / visible area, with every object open | ⌘⇧E / ⌥⌘⇧E |
| Export collections as Mongoose schemas | the ⋯ menu ▸ *Export Mongoose Schemas…*: pick the collections (by group, all chosen at first) and Markdown for documentation (a heading and a `js` block each) or JavaScript. A collection with only an `_id` stands for one described elsewhere: it is drawn with its relationships but never written, and fields keep their `ref` to it. Right-click a collection ▸ *Copy as Mongoose Schema* copies one |
| Clear the selection | Esc |

## For AI agents

DBGram is built to be driven by agents: edit the `.schm`, run `dbgram check FILE --json`, fix the errors, then
`dbgram open FILE --table db.name` to show the result (the window reloads on save) and `dbgram render` for a PNG
to look at. `dbgram guide` prints the complete guide to writing schemas, with the rules, per-engine recipes and
every diagnostic code with its fix; the source is [docs/writing-schemas.md](docs/writing-schemas.md). Contributors
that are agents should also read [AGENTS.md](AGENTS.md).

## Migrating from 1.x

DBGram 1.x opened DBML files (the language of [dbdiagram.io](https://dbdiagram.io)). 2.0 opens `.schm` only, and
`dbgram convert` migrates old files:

```sh
dbgram convert schema.dbml -o schema.schm   # DBML
dbgram convert model.dmm -o model.schm      # Moon Modeler
```

Table positions you had arranged carry over. What could not be carried over (DBML `Records`, sticky notes, column
`check` / `collate` / `generated`, the `?` marker on refs) is listed on standard error; the guide has the full list.
DBGram is independent of dbdiagram.io and Holistics.

## Build from source

Tested with Xcode 26 (Swift 6).

```sh
scripts/build-app.sh              # -> build/DBGram.app
scripts/build-app.sh --install    # also copies it to /Applications and links the `dbgram` command
scripts/build-app.sh --universal  # Apple Silicon + Intel binary
```

Development:

```sh
swift run DBGram samples/shop-postgres.schm
swift test
scripts/screenshots.sh            # regenerates the images in docs/images
scripts/gen-stress-schm.py 2200 > /tmp/stress.schm   # a big multi-engine schema for performance tests
swift run DBGram check /tmp/stress.schm              # must print nothing
```

`scripts/gen-stress-schm.py N` writes a `.schm` with about N tables, collections and views across the three
engines, with refs, embeds, lineage, groups and diagrams. `scripts/gen-stress.py` does the same for DBML and feeds
the converter tests.

### Branches and releases

The project uses git flow:

- **`develop`**: work in progress. Every push runs the tests and builds the app; the zip is attached to
  the workflow run under **Artifacts**, so it can be tested before a release.
- **`main`**: released code only. It changes only by merging a release.

To release, go to **Actions → Start release → Run workflow** and pick `patch`, `minor` or `major`, or
type an exact version such as `1.0.0-beta.1`. The workflow:

1. creates `release/vX.Y.Z` from `develop` and opens a pull request into `main`;
2. tests and builds that branch, so you can try the app before merging. Fixes can still be pushed to
   the branch.

Merging the pull request runs `release-publish.yml`. It tags the merge commit `vX.Y.Z`, builds the app,
publishes a GitHub Release with the zip and generated notes, merges `main` back into `develop`, and
deletes the release branch.

Versions starting with `0.` and versions with a suffix (`v1.0.0-beta.1`) are published as
**pre-releases**. Pushing a tag by hand (`git tag v0.2.0 && git push origin v0.2.0`) also publishes
a release.

### Updates and signing

Releases are signed for Sparkle and published with an `appcast.xml`; see "Releases and updates" in
[AGENTS.md](AGENTS.md). Test the update path locally with `scripts/test-update.sh`.

### Project layout

- `Sources/SchmKit`: the Schematic language (lexer, parser, model, checks): a port of schematic-core. Pure Swift.
- `Sources/DBGramCore`: app logic without UI: diagram model, auto layout, layout storage, CLI argument parsing.
- `Sources/DBMLKit` and `Sources/SchmConvert`: DBML parser and `dbgram convert` (DBML and `.dmm` to `.schm`).
- `Sources/DBGram`: the app (AppKit canvas, SwiftUI window) and the CLI.
- `Sources/UpdateKit`: update channel and feed rules, unit-tested without Sparkle or UI.
- `samples/`: example schemas, also checked by the tests. `docs/`: the schema guide (bundled into the app) and images.
- `scripts/`: app bundling, Sparkle helpers, screenshots, stress generators.

## Contributing

Work is tracked in [GitHub issues](https://github.com/n1klion/dbgram/issues): every change starts from an
issue and lands through a pull request into `develop`. The rules (branch names, commits, how to build and test)
are in [AGENTS.md](AGENTS.md), for people and AI agents alike. The plan for 2.0 is in [PLAN.md](PLAN.md).

## License

DBGram is released under the [MIT License](LICENSE). Schematic is a separate project by the same author;
DBML and dbdiagram.io belong to Holistics.
