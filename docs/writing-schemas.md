# Writing schemas for DBGram

This guide is for AI agents (and people) who write and edit `.schm` files and want to see the result in DBGram.
`.schm` is the file format of [Schematic](https://github.com/n1klion/schematic): one text file describes
PostgreSQL, MongoDB and ClickHouse databases and the relationships between them, including relationships that
cross databases. DBGram is a native macOS viewer for these files; its `dbgram` command line checks, opens and
renders them. You get this guide from the app with `dbgram guide`.

The language is the same as Schematic's (see its [language reference](https://github.com/n1klion/schematic/blob/main/spec/language.md)).
DBGram contains a Swift port of Schematic's parser, so `dbgram check` gives the same diagnostics as
`schematic check`.

Every ` ```schm ` block in this file is parsed by DBGram's test suite and must produce no diagnostics, so the
examples are guaranteed to be valid. Blocks marked ` ```schm-invalid CODE ` are deliberately wrong and must
produce exactly the diagnostic `CODE`.

## The agent loop

1. **Edit** the `.schm` file.
2. **Check** it: `dbgram check schema.schm --json`. Fix every error.
3. **Show** the result to the user: `dbgram open schema.schm --table main.users`. The open window reloads on
   every save, so after the first `open` you only need to save the file.
4. **Look** at it yourself: `dbgram render schema.schm out.png`, then read the PNG.

```text
dbgram check schema.schm --json        # [{"file": ..., "diagnostics": [{line, col, severity, code, message}]}]
dbgram check schema.schm --strict      # warnings fail too
dbgram open schema.schm --table main.users        # select and center a table
dbgram open schema.schm --diagram Checkout        # show a diagram (or --group NAME)
dbgram open schema.schm --ref orders.customer_id  # select a relationship by one of its columns
dbgram render schema.schm out.png [--diagram NAME | --group NAME] [--style left-right|pipeline|compact] [--dark] [--scale 2]
```

- `check` prints `file:line:col: severity[code]: message` for each diagnostic, or with `--json` a list of
  `{file, diagnostics}` (lines and columns are 1-based). Exit status: `0` clean (or only warnings), `1` errors
  (with `--strict` also warnings), `2` the file can't be read or the command line is wrong. `FILE` can be `-` for
  standard input, so you can check text before saving it: `echo "$TEXT" | dbgram check - --json`.
- `open` and `render` check the names you give them first. On a typo or an ambiguous short name they print the
  valid names and a suggestion and exit with `1`. Short names work when they are unambiguous (`orders` for
  `shop.orders`).
- `render` always uses an automatic layout, not the positions the user dragged tables to. It prints the
  diagnostics too.
- A file with errors still opens: everything that could be read is drawn, and the app lists the problems.

## Rules that matter most

1. **Everything lives inside a database block.** A file has one or more `postgres <name> { }`,
   `mongodb <name> { }` or `clickhouse <name> { }` blocks. Tables outside a database are an error.
2. **One column per line:** `name type [settings]`. Settings always go in square brackets, separated by commas.
3. **Object ids are `database.name`.** You need them for relationships across databases, groups, diagrams and
   `dbgram open --table`: `main.users`, `main.users.id`, `app.orders`.
4. **Positions are never in the text.** Do not add coordinates. DBGram keeps the layout separately, per file and
   per diagram, and the user can drag tables around without touching the file.
5. **Nullable is the default.** Write `not null` (or `pk`) when a column is required. Whether a relationship is
   optional follows from its foreign key's nullability; there is no separate syntax for it.
6. **Never write what DBGram derives.** Embedding lines (field to embedded document) and lineage lines (view
   sources and targets) come from the structure; see [What DBGram derives and draws](#what-dbgram-derives-and-draws).
7. **Keep the user's style.** When editing, change only what is needed. Keep comments, order, naming and
   formatting; add new tables next to related ones.
8. **Check after every edit** and fix all errors before you tell the user the schema is done.

## Cheat sheet

```schm
project demo {
  note: 'What this schema is about'
}

postgres main {
  table users [color: #3b82f6, note: 'Registered users'] {
    id bigserial [pk]
    email varchar(255) [unique, not null]
    role user_role [not null, default: 'member']
    created_at timestamp with time zone [not null, default: `now()`]
    deleted_at timestamptz
  }

  enum user_role { admin, member }

  table posts {
    id bigserial [pk]
    author_id bigint [not null, ref: > users.id]
    title text [not null]
    indexes {
      (author_id, id desc)
    }
  }
}
```

| You want | Write |
|----------|-------|
| primary key | `[pk]` |
| required | `[not null]` (`[required]` also works) |
| unique | `[unique]` |
| auto increment | `[increment]` |
| default value | `[default: 'text']`, `[default: 0]`, `[default: true]`, `` [default: `now()`] `` |
| description | `[note: 'text']` on a column, or `note: 'text'` on its own line in a table |
| many-to-one reference | `` [ref: > other_table.id] `` |
| reference to the primary key | `[ref: > other_table]` |
| reference into another database | `[ref: > main.users.id]` |
| header color | `table t [color: #3b82f6] { ... }` |
| SQL or JS expression | backticks: `` `now()` `` |
| multi-line text | `'''...'''` (the indentation is removed) |
| a name with spaces or dots | double quotes: `"order items"` |
| a comment | `// ...` or `/* ... */` |

Keywords are case-insensitive, names are case-sensitive. Statements end at a newline, a `,` or a `;`; inside
`[...]` and `(...)` newlines are ignored, so long settings can span several lines.

## Relationships

| Operator | Meaning | Example |
|----------|---------|---------|
| `>` | many-to-one (the usual foreign key) | `author_id bigint [ref: > users.id]` |
| `<` | one-to-many | `ref: users.id < posts.author_id` |
| `-` | one-to-one | `user_id bigint [unique, ref: - users.id]` |
| `<>` | many-to-many | `ref: posts.id <> tags.id` |

Inline refs go on the foreign key column. Standalone refs can be named and take settings (`delete`, `update`,
`color`, `note`):

```schm
postgres main {
  table users {
    id bigserial [pk]
  }

  table sessions {
    token text [pk]
    user_id bigint [not null]
    device_id bigint
  }

  table devices {
    id bigserial [pk]
  }

  ref session_user: sessions.user_id > users.id [delete: cascade]
  ref: sessions.device_id > devices.id [delete: set null, update: no action]
}
```

Composite keys use `table.(a, b)`:

```schm
postgres main {
  table carts {
    id uuid [pk]
    region text [pk]
  }

  table cart_items {
    cart_id uuid [not null]
    cart_region text [not null]
    sku text [not null]
    indexes {
      (cart_id, cart_region, sku) [pk]
    }
  }

  ref: cart_items.(cart_id, cart_region) > carts.(id, region)
}
```

How names are found: a path starting with a database name is looked up in that database; otherwise in the
current database first, then in all databases. If two databases have a table with the same name, write the
database name.

## PostgreSQL

```schm
postgres main {
  table billing.invoices [partition_by: `RANGE (issued_at)`] {
    id bigserial [pk]
    customer_id bigint [not null, ref: > public.customers.id]
    status invoice_status [not null, default: 'open']
    amount numeric(12, 2) [not null, check: `amount >= 0`]
    lines jsonb [not null, default: `'[]'::jsonb`]
    tags text[]
    issued_at timestamptz [not null]
    indexes {
      customer_id
      `lower(lines->>'sku')` [name: 'invoices_sku', type: btree]
      issued_at [where: `amount > 0`]
    }
  }

  enum invoice_status {
    open
    paid
    void [note: 'Cancelled before payment']
  }

  table customers {
    id bigserial [pk]
    name text [not null]
    deleted boolean [not null, default: false]
  }

  view active_customers [from: customers] {
    id bigint
    name text
    as: '''
      SELECT id, name FROM customers WHERE NOT deleted
    '''
  }

  materialized view revenue_by_customer [from: (billing.invoices, customers)] {
    customer_id bigint
    total numeric
    as: '''
      SELECT customer_id, sum(amount) AS total
      FROM billing.invoices WHERE status = 'paid' GROUP BY customer_id
    '''
  }
}
```

- PostgreSQL schemas use a dotted name: `table billing.invoices`. `public.customers` and `customers` are the
  same table. The id is `main.billing.invoices`.
- Multi-word types need no quotes: `timestamp with time zone`, `double precision`, `character varying(20)`.
- Arrays are `type[]`. Enums are `enum name { a, b }`, used as the column type; values can have notes.
- `view` and `materialized view` may list `from:` sources (`from: users` or `from: (a, b)`); this draws
  lineage lines. They are drawn like tables.
- Table settings: `color`, `note`, `partition_by`, `inherits`, `unlogged`. Column settings: `pk`, `not null`,
  `unique`, `increment`, `default`, `note`, `check`, `ref`.
- Index settings: `pk`, `unique`, `name`, `type`, `note`, `where`; a column may be followed by `asc` or `desc`.

## MongoDB

```schm
mongodb app {
  collection orders [note: 'One checkout'] {
    _id ObjectId [pk]
    customerId ObjectId [not null, ref: > customers]
    status String [not null, note: 'pending | paid | shipped']
    items OrderItem[] [not null]
    shipping {
      city String [not null]
      zip String
      geo { lat Double, lng Double }
    }
    history object[] {
      at Date [not null]
      status String
    }
    indexes {
      (customerId, status)
      (shipping, _id)
    }
  }

  embed OrderItem {
    sku String [not null]
    qty Int [not null]
    price Decimal128 [not null]
  }

  collection customers {
    _id ObjectId [pk]
    email String [not null]
  }
}
```

- `collection` is a collection, `embed` is a reusable embedded document type.
- A field whose type is an `embed` name holds that document; `Name[]` holds an array of them (a **named embed**,
  shared by any number of fields).
- A field with a body (`shipping { ... }`) holds an **inline** document; `object[] { ... }` is an array of
  subdocuments. Inline documents can nest. Their ids are `app.orders.shipping`, `app.orders.shipping.geo`.
  Use an inline document when only one field uses it, a named `embed` when several do.
- `[ref: > customers]` points at the referenced collection's `_id` (its `pk`). References between collections
  are normal relationships; embedding is not a reference and is never written with `ref`.
- Common types: `ObjectId`, `String`, `Number`, `Int`, `Long`, `Double`, `Decimal128`, `Boolean`, `Date`, `Mixed`.
  Type names are case-insensitive.
- Collection settings: `capped`, `size`, `max`, `validation`, `timeseries`, `expire_after`. Index settings
  also include `sparse` and `ttl`. A `view` takes `from` and `pipeline`.

```schm
mongodb logs {
  collection sessions [capped: true, size: 1048576, max: 5000, note: 'Latest sessions only'] {
    _id ObjectId [pk]
    userId ObjectId [not null]
    startedAt Date [not null]
    indexes {
      startedAt [ttl: 86400]
    }
  }
}
```

## ClickHouse

```schm
clickhouse events [cluster: 'main'] {
  table page_views [engine: ReplicatedMergeTree, order_by: `(user_id, ts)`, partition_by: `toYYYYMM(ts)`, ttl: `ts + INTERVAL 90 DAY`] {
    ts DateTime64(3, 'UTC') [not null]
    user_id UInt64
    url LowCardinality(String)
    referrer Nullable(String)
    props Map(String, String) [codec: `ZSTD(3)`]
    kind Enum8('view' = 1, 'click' = 2)
    indexes {
      url [type: bloom_filter, granularity: 4]
    }
  }

  table daily [engine: SummingMergeTree, order_by: `(day, url)`] {
    day Date
    url LowCardinality(String)
    views UInt64
  }

  materialized view daily_mv [from: page_views, to: daily] {
    as: '''
      SELECT toDate(ts) AS day, url, count() AS views
      FROM page_views GROUP BY day, url
    '''
  }

  dictionary users_dict [source: `POSTGRESQL(host 'pg' db 'main' table 'users')`, layout: hashed, lifetime: 300] {
    id UInt64 [pk]
    email String
  }
}
```

- Every table needs `engine`, and `*MergeTree` engines need `order_by` (use `` order_by: `tuple()` `` for none).
- Table settings: `engine`, `order_by`, `partition_by`, `primary_key`, `sample_by`, `ttl`, `settings`, `cluster`.
  The `cluster` can also go on the database block.
- Wrap expressions in backticks: `` order_by: `(user_id, ts)` ``.
- ClickHouse type names are case-sensitive: `String`, not `string`. Nullability is part of the type:
  `Nullable(String)`.
- There is no `enum` statement; use `Enum8(...)` / `Enum16(...)`.
- Column options: `codec`, `materialized`, `alias`, `ttl`, `default`, `note`.
- A `materialized view` with `from:` and `to:` draws `source → view → target`. Several sources: `from: (a, b)`.
- A `dictionary` has `source`, `layout`, `lifetime` and `range` settings and is drawn as a table.
- ClickHouse has no foreign keys, but you can still write `ref`s for documentation: they are drawn as relationships.

## Several databases in one file

```schm
postgres main {
  table users {
    id bigserial [pk]
  }
}

mongodb app {
  collection orders {
    _id ObjectId [pk]
    userId Long [not null, ref: > main.users.id]
  }
}

clickhouse events {
  table clicks [engine: MergeTree, order_by: `ts`] {
    ts DateTime
    user_id UInt64 [ref: > main.users.id]
    order_id String [ref: > app.orders]
  }
}

group users [color: #3b82f6] {
  main.users
  app.orders
}

diagram "Events" { events.*, main.users }
```

- A relationship between two databases is a **cross-database** reference. Write it like any other and put the
  database name in the target path (`main.users.id`). The column types do not have to match: an `ObjectId` in
  MongoDB can point at a `uuid` in PostgreSQL.
- Prefer inline refs on the column that holds the foreign key; use a standalone `ref` for composite keys, names
  and settings, or when neither table owns the relationship.
- Database names are unique in a file, and they are the first part of every id.

## Groups and diagrams

```schm
postgres shop {
  table customers {
    id uuid [pk]
  }
  table orders {
    id uuid [pk]
    customer_id uuid [ref: > customers.id]
  }
  table products {
    id uuid [pk]
  }
}

group people [color: #3E63DD, note: 'Who buys'] {
  customers
}

group sales [color: #D6409F] {
  orders, products
}

diagram "Checkout" {
  shop.customers, shop.orders
  note: 'What happens at checkout'
}

diagram "Everything in shop" { shop.* }
```

- A **group** is a colored cluster: a table may be in several groups. Use groups to say "these belong
  together". A group `color` also colors the tables of the group that have no color of their own.
- A **diagram** is a named view: it shows only its tables, with their relationships, and has its own layout.
  `db.*` means every table of a database and `*` everything. Embedded documents follow their collections into
  groups and diagrams automatically; do not list them.
- Every file also has an implicit main diagram with all tables.

How DBGram shows them:

- The toolbar picker (visible once the file has a diagram or a group) lists **All Tables**, then the diagrams,
  then the groups as **Group: name**, each with its table count. ⌘[ and ⌘] step through them, and
  `dbgram open --diagram NAME` / `--group NAME` jump to one.
- In the main diagram and in diagrams, groups are drawn as dashed colored frames around their tables. A table
  that is in several groups is placed with the first group in the file.
- Every diagram has its **own layout**, stored per file (`~/Library/Application Support/DBGram`). A group view
  shares the layout of the main diagram, so a table moved there moves in the full diagram too.

## Notes and colors

- `note: 'text'` works on tables, collections, columns, enums and enum values, indexes, groups, diagrams, relationships
  and the project. Write multi-line notes with `'''...'''`. DBGram shows them on hover and in the inspector.
- Colors are `#rgb`, `#rrggbb` or `#rrggbbaa` and are used for `color:` on tables, groups and relationships.
  A table header uses its own `color`, else the color of its (first) group, else a color for its engine. An embedded document uses
  its own `color`, else the color of the first collection that owns it (in file order), else its group's.
- Give a few key tables a `color` and group the rest; do not color everything.

## What DBGram derives and draws

You never write these; they follow from what you wrote:

| What | Comes from | Drawn as |
|------|------------|----------|
| Foreign key | the left column of `>`, the right column of `<` | the relationship line between the two columns |
| Cardinality | the operator | a bar for "one", a crow's foot for "many" at each end |
| Optional relationship | the foreign key is nullable (no `not null`, no `pk`) | a small hollow circle at that end |
| Cross-database relationship | the two tables are in different databases | a dashed line in its own color |
| Embedding | a field typed with an `embed`, or with a body | an inline document as indented rows under its field; a named `embed` as a dashed box beside its parent, joined by a dashed line from the field, with a crow's foot at the embed for arrays (`Name[]`), a bar for a single document |
| Lineage | `from:` and `to:` on views, materialized views | a dotted purple line with an arrowhead where the data arrives |
| Required / array markers | `not null` / `[]` on MongoDB fields | small markers on the field row (MongoDB only) |
| Enums | `enum` statements | not drawn on the canvas: listed in the sidebar and shown in the inspector; a column typed with one shows the values in its tooltip |

So: do not add `ref`s for embedding or for views, and do not add join columns only to make a line appear.
Make the foreign key nullable when the relationship is optional, instead of looking for a setting.

## Common mistakes

```text
table users { ... }                        // error: tables must be inside a database block
postgres main { table users { email } }    // error[missing-type]: every column needs a type
email varchar not null                     // error: settings go in brackets → email varchar [not null]
user_id int [ref: users.id]                // error: the operator is required → [ref: > users.id]
a timestamptz [default: now()]             // accepted, but prefer backticks for expressions: [default: `now()`]
collection c { meta String { a Int } }     // error: only `object`/`object[]` fields (or no type) take a body
clickhouse ch { enum e { a } }             // error[not-supported]: use Enum8('a' = 1)
x string                                   // in ClickHouse: warning[unknown-type], it's `String`
orders { x: 120, y: 80 }                   // positions never go in the text; the layout is stored apart
```

Other things that go wrong:

- Writing a `ref` from an embedded document's field to its parent. Embedding is derived from the structure.
- Listing embedded documents in a `group` or `diagram`. They follow their collection.
- Using a short name that two databases share (`group g { users }`): write `main.users`.
- Renaming a table without updating the refs, groups and diagrams that mention it. Search for the old id.
- Reformatting the whole file or reordering tables. The user's diff should show only your change.
- Using `string` for a PostgreSQL column: use `text` or `varchar(n)`. MongoDB type names are case-insensitive,
  ClickHouse's are not.

## Diagnostics and how to fix them

A diagnostic looks like `7:30: error[unresolved]: table `main.users` has no column `idd`; did you mean `id`?`.
Lines and columns are 1-based. Errors mean the schema is wrong; warnings mean something is unusual but the
schema still works. Fix all errors; only fix warnings when they are real mistakes. One broken line never hides
the rest of the file: everything else is still read and drawn.

| Code | Severity | Usual cause | Fix |
|------|----------|-------------|-----|
| `syntax` | error | Missing bracket, setting outside `[...]`, stray character | Look at the line; the rest of the file is still read |
| `unknown-statement` | error | Typo in a keyword, a table outside a database | Use a keyword from the message |
| `not-supported` | error | A construct the engine doesn't have | Use the engine's construct |
| `duplicate` | error | A name is defined twice | Rename or merge |
| `unresolved` | error | A path to a table or column that doesn't exist | Use the suggestion, or add the database prefix |
| `ambiguous` | error | Two databases have a table with this name | Write `db.table` |
| `ref-mismatch` | error | Composite ref with different column counts | Same number of columns on both sides |
| `missing-type` | error | A column without a type | Add the type |
| `invalid-value` | error | Wrong kind of value | Use the form from the message |
| `unknown-type` | warning | A type the engine doesn't know, or a misspelled one | Fix the spelling; extension types can stay |
| `unknown-setting` | warning | A setting that isn't known here | Fix the spelling; it is kept either way |
| `engine` | warning | ClickHouse table without `engine`, MergeTree without `order_by` | Add them |

Each code with a wrong example, its message and the fix. The messages below are exactly what `dbgram check`
prints for the example.

### syntax

```schm-invalid syntax
postgres main {
  table users {
    id bigserial pk
  }
}
```

Message: `3:18: error[syntax]: settings go in brackets: `[pk]``

Fix: put settings in brackets, `id bigserial [pk]`. Other causes: an unclosed `[`, `{` or string. The message
names the construct; fix the line it points at and run `check` again, because later errors are often side effects.

```schm
postgres main {
  table users {
    id bigserial [pk]
  }
}
```

### unknown-statement

```schm-invalid unknown-statement
table users {
  id bigserial [pk]
}
```

Message: `1:1: error[unknown-statement]: `table` must be inside a database, for example `postgres main { ... }``

Fix: wrap it in a database block. A misspelled keyword (`tabel`) gives the same code and the message lists the
keywords this database accepts.

```schm
postgres main {
  table users {
    id bigserial [pk]
  }
}
```

### not-supported

```schm-invalid not-supported
clickhouse events {
  enum kind { a, b }
}
```

Message: `2:3: error[not-supported]: `enum` is not available in a clickhouse database; use the `Enum8('a' = 1, ...)` type`

Fix: use what the engine has. `collection` and `embed` are MongoDB only, `table` is PostgreSQL and ClickHouse,
`dictionary` is ClickHouse only, `enum` is PostgreSQL and MongoDB.

```schm
clickhouse events {
  table clicks [engine: MergeTree, order_by: `ts`] {
    ts DateTime
    kind Enum8('a' = 1, 'b' = 2)
  }
}
```

### duplicate

```schm-invalid duplicate
postgres main {
  table users {
    id bigserial [pk]
  }
  table users {
    id bigserial [pk]
  }
}
```

Message: `5:9: error[duplicate]: table `main.users` is defined twice`

Fix: rename one of them, or merge the two definitions. Databases, tables, columns, enums, groups and diagrams
must have unique names.

```schm
postgres main {
  table users {
    id bigserial [pk]
  }
  table user_profiles {
    id bigserial [pk]
  }
}
```

### unresolved

```schm-invalid unresolved
postgres main {
  table users {
    id bigserial [pk]
  }
  table posts {
    id bigserial [pk]
    author_id bigint [ref: > users.idd]
  }
}
```

Message: `7:30: error[unresolved]: table `main.users` has no column `idd`; did you mean `id`?`

Fix: use the suggestion. If the table lives in another database, add the database name (`main.users.id`); if
it doesn't exist yet, create it.

```schm
postgres main {
  table users {
    id bigserial [pk]
  }
  table posts {
    id bigserial [pk]
    author_id bigint [ref: > users.id]
  }
}
```

### ambiguous

```schm-invalid ambiguous
postgres a {
  table users {
    id bigserial [pk]
  }
}

postgres b {
  table users {
    id bigserial [pk]
  }
}

group people { users }
```

Message: `13:16: error[ambiguous]: `users` matches several tables: `a.users`, `b.users`; write the database name`

Fix: write `db.table`.

```schm
postgres a {
  table users {
    id bigserial [pk]
  }
}

postgres b {
  table users {
    id bigserial [pk]
  }
}

group people { a.users }
```

### ref-mismatch

```schm-invalid ref-mismatch
postgres main {
  table carts {
    id uuid [pk]
    region text [pk]
  }
  table items {
    cart_id uuid
    cart_region text
  }
  ref: items.(cart_id, cart_region) > carts.id
}
```

Message: `10:3: error[ref-mismatch]: the left side has 2 column(s) and the right side 1`

Fix: list the same number of columns on both sides: `carts.(id, region)`.

```schm
postgres main {
  table carts {
    id uuid [pk]
    region text [pk]
  }
  table items {
    cart_id uuid
    cart_region text
  }
  ref: items.(cart_id, cart_region) > carts.(id, region)
}
```

### missing-type

```schm-invalid missing-type
postgres main {
  table users {
    id
    email text
  }
}
```

Message: `3:5: error[missing-type]: column `id` has no type`

Fix: add the type. (A MongoDB field with a body needs no type: `shipping { ... }`.)

```schm
postgres main {
  table users {
    id bigserial
    email text
  }
}
```

### invalid-value

```schm-invalid invalid-value
postgres main {
  table users [color: red] {
    id bigserial [pk]
  }
}
```

Message: `2:16: error[invalid-value]: `color` expects a color like `#3b82f6``

Fix: use the form from the message. The same code is used for a `ref` without an operator, where the message is
``expected `ref: > table.column` (or `<`, `-`, `<>`)``.

```schm
postgres main {
  table users [color: #ff0000] {
    id bigserial [pk]
  }
}
```

### unknown-type

```schm-invalid unknown-type
postgres main {
  table users {
    id bigserial [pk]
    email texte
  }
}
```

Message: `4:11: warning[unknown-type]: unknown postgres type `texte``

Fix: fix the spelling. Types from extensions (PostGIS, `citext`, ...) are real types DBGram doesn't know; they
can stay and keep the warning.

```schm
postgres main {
  table users {
    id bigserial [pk]
    email text
  }
}
```

### unknown-setting

```schm-invalid unknown-setting
postgres main {
  table users [colour: #3b82f6] {
    id bigserial [pk]
  }
}
```

Message: `2:16: warning[unknown-setting]: unknown setting `colour` for a postgres table`

Fix: fix the spelling. The setting is kept either way.

```schm
postgres main {
  table users [color: #3b82f6] {
    id bigserial [pk]
  }
}
```

### engine

```schm-invalid engine
clickhouse ch {
  table events {
    ts DateTime
  }
  table logs [engine: MergeTree] {
    ts DateTime
  }
}
```

Message: `2:9: warning[engine]: clickhouse table `ch.events` has no `engine``

The second table gets `5:15: warning[engine]: a MergeTree table needs `order_by` (use `order_by: tuple()` for no sorting)`.
Fix: add the engine and `order_by`.

```schm
clickhouse ch {
  table events [engine: MergeTree, order_by: `ts`] {
    ts DateTime
  }
  table logs [engine: MergeTree, order_by: `tuple()`] {
    ts DateTime
  }
}
```

## Migrating from DBML and Moon Modeler

DBGram 1.x read DBML. From 2.0 on it opens `.schm` only; `dbgram convert` turns old files into `.schm`:

```text
dbgram convert schema.dbml -o schema.schm        # DBML (DBGram 1.x, dbdiagram.io)
dbgram convert model.dmm -o model.schm           # Moon Modeler (MongoDB models)
dbgram convert schema.dbml                       # without -o the result goes to stdout
dbgram convert schema.dbml -o out.schm --db shop # name of the database block
```

- A DBML file becomes one PostgreSQL database. Its name is `--db`, else the DBML `Project` name, else `main`.
  A `.dmm` model becomes a MongoDB database; its sub-diagrams become `diagram`s.
- With `-o`, the table positions stored for the old file are carried over to the new file's layout
  (`--keep-layout`, the default; `--no-keep-layout` skips it). An existing layout is kept unless you pass `--force`.
- Everything that could not be carried over is listed on standard error. The exit status is `1` when the result
  has errors, so run `dbgram check` on it anyway.
- An embeddable used by exactly one field becomes an inline document; one used by several fields becomes a named
  `embed`. Simple single-column refs are written inline, composite, named and `on delete` refs as standalone `ref`s.
- **Lost in conversion:** DBML `Records`, sticky notes, column `check`, `collate` and `generated` settings, and the
  `?` optional marker on refs (it is reduced to the foreign key's nullability); in `.dmm` files the sample data,
  hidden tables and per-diagram colors beyond the first.

After converting, open the result, look at it, and tidy up by hand: add `engine` details, groups and notes that
the old format could not express.

## Editing checklist

1. Find the object by its id (`main.users`) and change only its block.
2. Add new tables next to related ones, in the same database block.
3. Add `not null` to required columns and `pk` to the primary key; make foreign keys `ref: >` to the target's id.
4. Add a `note` when the purpose of a table or column isn't obvious from its name.
5. Run `dbgram check FILE --json` and fix every error (and every warning that is a real mistake).
6. Run `dbgram open FILE --table db.name` on what you changed, so the user sees it, and
   `dbgram render FILE out.png` to look at it yourself.
7. Look at your diff: only the requested changes should be there.
