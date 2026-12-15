import XCTest

@testable import SchmKit

final class LowerTests: XCTestCase {
    // ---- helpers ------------------------------------------------------------------------------------------

    /// Lowering only: no name resolution and no per-engine checks (those are in ResolveTests and CheckTests).
    private func parse(_ src: String) -> Schema {
        let l = lower(src)
        var schema = l.schema
        var diags = l.diags
        finishDiagnostics(src, &diags)
        schema.diagnostics = diags
        return schema
    }

    private func clean(_ src: String, file: StaticString = #filePath, line: UInt = #line) -> Schema {
        let s = parse(src)
        XCTAssertTrue(s.diagnostics.isEmpty, "unexpected diagnostics:\n\(render(s))", file: file, line: line)
        return s
    }

    private func render(_ s: Schema) -> String {
        s.diagnostics.map(\.description).joined(separator: "\n")
    }

    private func codes(_ s: Schema) -> [String] { s.diagnostics.map(\.code) }

    private func table(_ s: Schema, _ id: String, file: StaticString = #filePath, line: UInt = #line) -> Table {
        guard let t = s.table(id) else {
            XCTFail("no table \(id)", file: file, line: line)
            return s.tables[0]
        }
        return t
    }

    private func col(_ t: Table, _ name: String, file: StaticString = #filePath, line: UInt = #line) -> Column {
        guard let i = t.column(name) else {
            XCTFail("no column \(name) in \(t.id)", file: file, line: line)
            return t.columns[0]
        }
        return t.columns[i]
    }

    /// Lowers without finishing, to look at the pending (unresolved) data.
    private func lower(_ src: String) -> Lowerer {
        let tree = parseSyntax(src)
        var l = Lowerer(src, tree.diagnostics)
        l.file(tree.stmts)
        return l
    }

    private func json(_ s: Schema) throws -> [String: Any] {
        let data = try JSONEncoder().encode(s)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // ---- project, databases -------------------------------------------------------------------------------

    func testProjectSettingsAndBody() throws {
        let s = clean("project shop [note: 'Hi', database_type: 'x'] {\n  owner: 'me'\n  flag: true\n}")
        let p = try XCTUnwrap(s.project)
        XCTAssertEqual(p.name, "shop")
        XCTAssertEqual(p.note, "Hi")
        XCTAssertEqual(p.options.map(\.key), ["database_type", "owner", "flag"])
        XCTAssertEqual(p.options[1].value, .str("me"))
        XCTAssertEqual(p.options[2].value, .bool(true))
    }

    func testProjectNoteInBodyAndMultiline() throws {
        let s = clean("project p {\n  note: '''\n    First.\n      Indented.\n    Last.\n  '''\n}")
        XCTAssertEqual(s.project?.note, "First.\n  Indented.\nLast.")
    }

    func testProjectErrors() {
        let s = parse("project a b\nproject 'x'\nproject p { foo }\nproject q")
        XCTAssertEqual(codes(s), ["syntax", "duplicate", "syntax", "duplicate", "unknown-statement", "duplicate"])
        XCTAssertEqual(s.project?.name, "a")
        XCTAssertEqual(s.diagnostics[0].message, "expected the project name")
    }

    func testDuplicateProjectPointsAtKeyword() {
        let src = "project a\nproject b"
        let s = parse(src)
        XCTAssertEqual(codes(s), ["duplicate"])
        XCTAssertEqual(s.diagnostics[0].span.text(src), "project")
        XCTAssertEqual(s.diagnostics[0].span.start, 10)
        XCTAssertEqual(s.diagnostics[0].message, "only one `project` is allowed")
    }

    func testEnginesAndAliases() {
        let s = clean(
            "postgres a {}\nPostgreSQL b {}\nmongodb c {}\nMongo d {}\nclickhouse e [note: 'ch'] {}")
        XCTAssertEqual(s.databases.map(\.name), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(s.databases.map(\.engine), [.postgres, .postgres, .mongoDb, .mongoDb, .clickHouse])
        XCTAssertEqual(s.databases[4].note, "ch")
        XCTAssertEqual(Engine.fromKeyword("CLICKHOUSE"), .clickHouse)
        XCTAssertNil(Engine.fromKeyword("mysql"))
        XCTAssertEqual(s.database("c")?.engine, .mongoDb)
    }

    func testDatabaseNoteOptionsAndProperty() {
        let s = clean("postgres main [note: 'a', region: eu] {\n  note: 'b'\n}")
        XCTAssertEqual(s.databases[0].note, "b")
        XCTAssertEqual(s.databases[0].options.count, 1)
        XCTAssertEqual(s.databases[0].options[0].value, .name("eu"))
    }

    func testDatabaseErrors() {
        let s = parse("postgres\npostgres 'x' {}\npostgres a b {}\npostgres c\nmongodb m { note: 'a', foo: 1 }")
        XCTAssertEqual(s.diagnostics.map(\.message), [
            "expected a database name, for example `postgres main { ... }`",
            "a database name is a single name",
            "unexpected text after the database name",
            "expected `{` with the database contents",
            "unknown property `foo` in a database",
        ])
        XCTAssertEqual(s.databases.map(\.name), ["a", "c", "m"])
    }

    // ---- unknown statements -------------------------------------------------------------------------------

    func testUnknownStatements() {
        let s = parse("table t { a int }\nfoo bar\npostgres db { collection c { a int }\n widget w }")
        // Rust also reports `not-supported` for the collection (check.rs, #10).
        XCTAssertEqual(codes(s), ["unknown-statement", "unknown-statement", "unknown-statement"])
        XCTAssertEqual(s.diagnostics[0].message, "`table` must be inside a database, for example `postgres main { ... }`")
        XCTAssertEqual(
            s.diagnostics[1].message,
            "unknown statement `foo`; expected `project`, `postgres`, `mongodb`, `clickhouse`, `ref`, `group` or `diagram`")
        XCTAssertEqual(
            s.diagnostics[2].message,
            "unknown statement `widget` in a postgres database; expected `table`, `view`, `materialized view`, `enum` or `ref`")
    }

    func testUnknownStatementMessagesPerEngine() {
        let s = parse("mongodb m { x }\nclickhouse c { y }")
        XCTAssertEqual(
            s.diagnostics.map(\.message),
            [
                "unknown statement `x` in a mongodb database; expected `collection`, `embed`, `view`, `enum` or `ref`",
                "unknown statement `y` in a clickhouse database; expected `table`, `view`, `materialized view`, `dictionary` or `ref`",
            ])
    }

    func testKeywordsAreCaseInsensitive() {
        let s = clean("Postgres db { TABLE t { a INT [PK, Not Null] } }")
        XCTAssertTrue(s.tables[0].columns[0].pk && s.tables[0].columns[0].notNull)
    }

    // ---- tables -------------------------------------------------------------------------------------------

    func testTableIdsAndPostgresSchemas() {
        let s = clean(
            "postgres db { table users { id int }\n table billing.invoices { id int }\n table public.t { id int }\n table \"order items\" { \"unit price\" numeric } }"
        )
        XCTAssertEqual(s.tables.map(\.id), ["db.users", "db.billing.invoices", "db.t", "db.order items"])
        XCTAssertEqual(s.tables[1].schema, "billing")
        XCTAssertEqual(s.tables[1].name, "invoices")
        XCTAssertEqual(s.tables[1].localName, "billing.invoices")
        XCTAssertNil(s.tables[2].schema)
        XCTAssertEqual(s.tables[3].columns[0].name, "unit price")
        XCTAssertEqual(s.table("db.billing.invoices")?.database, 0)
        XCTAssertEqual(s.tableIndex("db.t"), 2)
    }

    func testTableNameErrors() {
        let s = parse(
            "postgres a { table\n table a.b.c { x int }\n table 'x' { x int }\n table t extra stuff { x int } }\nmongodb m { collection x.y { a int } }"
        )
        XCTAssertEqual(s.diagnostics.map(\.message), [
            "expected a name after `table`",
            "expected a name or `schema.name`",
            "expected a name after `table`",
            "unexpected text after the name",
            "expected a single name (quote names with dots: \"a.b\")",
        ])
        XCTAssertEqual(s.tables.map(\.id), ["a.t"])
    }

    func testTableSettingsAndBodyProperties() {
        let s = clean(
            "postgres db { table t [color: #3E63DD, note: 'n', headercolor: #fff, odd: 1] { a int\n note: 'later' } }")
        let t = s.tables[0]
        XCTAssertEqual(t.color, "#fff")
        XCTAssertEqual(t.note, "later")
        XCTAssertEqual(t.options.map(\.key), ["odd"])
        XCTAssertEqual(t.span.text("postgres db { table t [color: #3E63DD, note: 'n', headercolor: #fff, odd: 1] { a int\n note: 'later' } }"), "table t [color: #3E63DD, note: 'n', headercolor: #fff, odd: 1] { a int\n note: 'later' }")
    }

    func testCollectionsAndNamedEmbeds() {
        let s = clean(
            "mongodb shop { embed Address { street String }\n collection customers { _id ObjectId [pk]\n address Address } }")
        XCTAssertEqual(s.tables.map(\.id), ["shop.Address", "shop.customers"])
        XCTAssertEqual(s.tables.map(\.kind), [.embed, .collection])
        XCTAssertNil(s.tables[0].owner)
    }

    func testInlineEmbedsNestedAndArrays() throws {
        let s = clean(
            "mongodb m { collection c {\n _id ObjectId [pk]\n shipping { geo { lat Double, lng Double } }\n history object[] { at Date }\n indexes { (shipping, _id) }\n } }"
        )
        XCTAssertEqual(s.tables.map(\.id), ["m.c", "m.c.shipping", "m.c.shipping.geo", "m.c.history"])
        XCTAssertEqual(s.tables[2].columns.count, 2)
        XCTAssertEqual(s.tables[1].name, "c.shipping")
        XCTAssertEqual(s.tables[2].name, "c.shipping.geo")
        XCTAssertEqual(s.tables[1].kind, .embed)
        XCTAssertEqual(s.tables[1].owner, Owner(table: 0, column: 1))
        XCTAssertEqual(s.tables[2].owner, Owner(table: 1, column: 0))
        XCTAssertEqual(s.tables[3].owner, Owner(table: 0, column: 2))
        // `embed` is set by lowering for inline documents.
        XCTAssertEqual(s.tables[0].columns[1].embed, 1)
        XCTAssertEqual(s.tables[1].columns[0].embed, 2)
        XCTAssertEqual(s.tables[0].columns[2].embed, 3)
        XCTAssertEqual(s.tables[0].columns[1].ty.name, "object")
        XCTAssertEqual(s.tables[0].columns[2].ty.text, "object[]")
        XCTAssertEqual(s.tables[0].columns[2].ty.arrayDims, 1)
        XCTAssertEqual(s.tables[0].indexes[0].columns.map(\.expr), ["shipping", "_id"])
        XCTAssertEqual(s.tables[3].span, s.tables[0].columns[2].span)
        XCTAssertEqual(s.tables[3].nameSpan, s.tables[0].columns[2].nameSpan)
    }

    func testInlineEmbedInPostgresSchemaUsesLocalName() {
        let s = parse("postgres db { table billing.t { meta { a int } } }")
        XCTAssertEqual(s.tables[1].id, "db.billing.t.meta")
        XCTAssertEqual(s.tables[1].name, "billing.t.meta")
        XCTAssertNil(s.tables[1].schema)
    }

    func testBodyOnANonObjectField() {
        let s = parse("mongodb m { collection c { meta String { a int } } }")
        XCTAssertEqual(codes(s), ["syntax"])
        XCTAssertEqual(s.diagnostics[0].message, "only fields of type `object` or `object[]` can have a body")
    }

    func testViewsAndMaterializedViews() throws {
        let s = clean(
            """
            clickhouse ch {
              table src [engine: Memory] { x UInt8 }
              table dst [engine: Memory] { x UInt8 }
              view v [from: src] {
                as: `SELECT 1`
              }
              materialized view mv [from: (src, ch.dst), to: dst] { as: 'SELECT x FROM src' }
            }
            """)
        XCTAssertEqual(s.tables.map(\.kind), [.table, .table, .view, .materializedView])
        XCTAssertEqual(s.tables[2].query, "SELECT 1")
        XCTAssertEqual(s.tables[3].query, "SELECT x FROM src")
        XCTAssertEqual(s.tables[3].option("from")?.value, .list([.name("src"), .name("ch.dst")]))
        XCTAssertEqual(s.tables[3].option("to")?.value, .name("dst"))
        XCTAssertEqual(s.tables[3].id, "ch.mv")
    }

    func testViewLineageIsCollected() throws {
        let l = lower(
            "clickhouse ch { table a { x UInt8 }\n materialized view mv [from: (a, ch.b), to: c] }\npostgres p { view v [from: a] }")
        XCTAssertEqual(l.lineage.count, 2)
        XCTAssertEqual(l.lineage[0].table, 1)
        XCTAssertEqual(l.lineage[0].sources.map(\.text), ["a", "ch.b"])
        XCTAssertEqual(l.lineage[0].target?.text, "c")
        XCTAssertEqual(l.lineage[1].table, 2)
        XCTAssertNil(l.lineage[1].target)
    }

    func testViewToNeedsOneTable() {
        let s = parse("clickhouse ch { materialized view mv [from: a, to: (b, c)] }")
        XCTAssertEqual(codes(s), ["invalid-value"])
        XCTAssertEqual(s.diagnostics[0].message, "`to` expects one table")
        let s2 = parse("clickhouse ch { view v [from: 'x', to: 1 2] }")
        XCTAssertEqual(s2.diagnostics.map(\.message), [
            "`from` expects a table name or `(a, b)`",
            "`to` expects a table name or `(a, b)`",
            "`to` expects one table",
        ])
    }

    func testFromAndToAreOrdinaryOptionsOnTables() {
        let s = clean("clickhouse ch { table t [from: a, to: b] { x UInt8 } }")
        XCTAssertEqual(s.tables[0].options.map(\.key), ["from", "to"])
    }

    func testDictionaryWithSettings() {
        let s = clean(
            "clickhouse ch { dictionary d [layout: `flat()`, lifetime: (min 0 max 1000), primary_key: id] { id UInt64\n name String } }")
        let t = s.tables[0]
        XCTAssertEqual(t.kind, .dictionary)
        XCTAssertEqual(t.options.map(\.key), ["layout", "lifetime", "primary_key"])
        XCTAssertEqual(t.option("layout")?.value, .expr("flat()"))
        XCTAssertEqual(t.option("primary_key")?.value, .name("id"))
        guard case .list(let items)? = t.option("lifetime")?.value else { return XCTFail() }
        XCTAssertEqual(items, [.raw("min 0 max 1000")])
    }

    func testClickhouseEngineSettings() {
        let s = clean(
            "clickhouse ch { table e [engine: ReplicatedMergeTree, order_by: `(user_id, ts)`, partition_by: toYYYYMM(ts), ttl: `ts + INTERVAL 1 DAY`, settings: 1] { ts DateTime } }"
        )
        let t = s.tables[0]
        XCTAssertEqual(t.option("engine")?.value, .name("ReplicatedMergeTree"))
        XCTAssertEqual(t.option("order_by")?.value, .expr("(user_id, ts)"))
        XCTAssertEqual(t.option("partition_by")?.value, .raw("toYYYYMM(ts)"))
    }

    func testOptionKeysAreNormalized() {
        let s = clean("clickhouse ch { table e [Order By: `x`, ENGINE: Memory] { x UInt8 } }")
        XCTAssertEqual(s.tables[0].options.map(\.key), ["order_by", "engine"])
        XCTAssertEqual(normKey("  Order   By "), "order_by")
    }

    func testTableBodyErrors() {
        let s = parse("postgres db { table t { foo: 1\n as: 'x' } }")
        XCTAssertEqual(codes(s), ["unknown-statement"])
        XCTAssertEqual(s.diagnostics[0].message, "unknown property `foo:`; a column is written `name type [settings]`")
        XCTAssertEqual(s.tables[0].query, "x")
    }

    // ---- columns ------------------------------------------------------------------------------------------

    func testColumnTypes() throws {
        let s = clean(
            """
            postgres db { table t {
              a varchar(255)
              b timestamp with time zone
              c double precision
              d int[][]
              e numeric(12, 2)
              f "my type"
            } }
            clickhouse ch { table e [engine: Memory] {
              x Array(LowCardinality(Nullable(String)))
              y Enum8('a' = 1, 'b' = -2)
              z Map(String, Array(UInt8))
              w DateTime64(3, 'UTC')
              v Tuple(a Int32, b String)
            } }
            """)
        let t = s.tables[0]
        XCTAssertEqual(t.columns[0].ty.name, "varchar")
        XCTAssertEqual(t.columns[0].ty.text, "varchar(255)")
        XCTAssertEqual(t.columns[0].ty.args, [.literal("255")])
        XCTAssertEqual(t.columns[1].ty.name, "timestamp with time zone")
        XCTAssertEqual(t.columns[1].ty.text, "timestamp with time zone")
        XCTAssertEqual(t.columns[2].ty.name, "double precision")
        XCTAssertEqual(t.columns[3].ty.name, "int")
        XCTAssertEqual(t.columns[3].ty.arrayDims, 2)
        XCTAssertEqual(t.columns[3].ty.text, "int[][]")
        XCTAssertEqual(t.columns[4].ty.text, "numeric(12, 2)")
        XCTAssertEqual(t.columns[5].ty.name, "\"my type\"")

        let e = s.tables[1]
        let x = e.columns[0].ty
        XCTAssertEqual(x.name, "Array")
        guard case .type(let lc) = x.args[0] else { return XCTFail() }
        XCTAssertEqual(lc.name, "LowCardinality")
        guard case .type(let nl) = lc.args[0] else { return XCTFail() }
        XCTAssertEqual(nl.name, "Nullable")
        XCTAssertEqual(nl.args, [.type(TypeExpr(text: "String", name: "String", args: [], arrayDims: 0, span: nl.args.typeSpan))])
        XCTAssertEqual(x.text, "Array(LowCardinality(Nullable(String)))")
        XCTAssertEqual(e.columns[1].ty.args, [.literal("'a' = 1"), .literal("'b' = -2")])
        XCTAssertEqual(e.columns[2].ty.text, "Map(String, Array(UInt8))")
        XCTAssertEqual(e.columns[3].ty.args, [.literal("3"), .literal("'UTC'")])
        XCTAssertEqual(e.columns[4].ty.args.count, 2)
    }

    func testTypeArgIsTypeOrLiteral() {
        let s = clean("clickhouse ch { table e [engine: Memory] { a Foo(int[], 1, 'x', Bar(2)) } }")
        let args = s.tables[0].columns[0].ty.args
        guard case .type(let t0) = args[0], case .type(let t3) = args[3] else { return XCTFail() }
        XCTAssertEqual(t0.text, "int[]")
        XCTAssertEqual(t0.arrayDims, 1)
        XCTAssertEqual(args[1], .literal("1"))
        XCTAssertEqual(args[2], .literal("'x'"))
        XCTAssertEqual(t3.args, [.literal("2")])
    }

    func testTypeSpanAndColumnSpans() {
        let src = "postgres db { table t { email varchar(255) [unique] } }"
        let s = clean(src)
        let c = s.tables[0].columns[0]
        XCTAssertEqual(c.span.text(src), "email varchar(255) [unique]")
        XCTAssertEqual(c.nameSpan.text(src), "email")
        XCTAssertEqual(c.ty.span.text(src), "varchar(255)")
    }

    func testColumnSettings() throws {
        let s = clean(
            """
            postgres db { table t {
              a int [pk, increment]
              b text [null, unique, default: 'x']
              c int [not null, default: -1]
              d bool [default: false]
              e timestamptz [default: `now()`]
              f text [required]
              g int [primary_key, auto_increment, note: 'a note']
              h int [autoincrement, unique: false, not null: false]
              i int [default, check: `i > 0`, codec: ZSTD]
              j text [default: null, default: (1, 2)]
            } }
            """)
        let t = s.tables[0]
        XCTAssertTrue(t.columns[0].pk && t.columns[0].increment && !t.columns[0].nullable)
        XCTAssertTrue(t.columns[1].unique && t.columns[1].nullable)
        XCTAssertEqual(t.columns[1].default, .str("x"))
        XCTAssertEqual(t.columns[2].default, .num("-1"))
        XCTAssertEqual(t.columns[3].default, .bool(false))
        XCTAssertEqual(t.columns[4].default, .expr("now()"))
        XCTAssertTrue(t.columns[5].notNull)
        XCTAssertTrue(t.columns[6].pk && t.columns[6].increment)
        XCTAssertEqual(t.columns[6].note, "a note")
        XCTAssertTrue(t.columns[7].increment)
        XCTAssertFalse(t.columns[7].unique)
        XCTAssertFalse(t.columns[7].notNull)
        XCTAssertEqual(t.columns[8].default, .flag)
        XCTAssertEqual(t.columns[8].options.map(\.key), ["check", "codec"])
        XCTAssertEqual(t.columns[8].options[0].value, .expr("i > 0"))
        XCTAssertEqual(t.columns[9].default, .list([.num("1"), .num("2")]))
    }

    func testNullSettingNegatesNotNull() {
        let s = clean("postgres db { table t { a int [not null, null]\n b int [null: false] } }")
        XCTAssertFalse(s.tables[0].columns[0].notNull)
        XCTAssertTrue(s.tables[0].columns[1].notNull)
    }

    func testColumnSettingsKeyIsCaseAndSpaceInsensitive() {
        let s = clean("postgres db { table t { a INT [PK, Not Null, AUTO INCREMENT] } }")
        XCTAssertTrue(s.tables[0].columns[0].pk)
        XCTAssertTrue(s.tables[0].columns[0].notNull)
        XCTAssertTrue(s.tables[0].columns[0].increment)
    }

    func testInlineRefsAreCollected() throws {
        let l = lower(
            "postgres db { table a { id int [pk] }\n table b { x int [ref: > a.id]\n y int [ref: - a.id]\n z int [ref: <> a.id]\n w int [ref: < a.id] } }")
        XCTAssertEqual(l.refs.count, 4)
        XCTAssertEqual(l.refs.map(\.op), [.gt, .minus, .ltGt, .lt])
        guard case .column(let t, let c) = l.refs[1].left else { return XCTFail() }
        XCTAssertEqual([t, c], [1, 1])
        XCTAssertEqual(l.refs[0].ctx, 0)
        XCTAssertEqual(l.refs[0].right.text, "a.id")
        XCTAssertNil(l.refs[0].name)
        // The ref setting is not kept as an option.
        XCTAssertTrue(l.schema.tables[1].columns[0].options.isEmpty)
    }

    func testInlineRefAcrossDatabasesKeepsPathAndContext() {
        let l = lower("postgres one { table users { id int [pk] } }\nmongodb m { collection c { u int [ref: > one.users.id] } }")
        XCTAssertEqual(l.refs.count, 1)
        XCTAssertEqual(l.refs[0].ctx, 1)
        XCTAssertEqual(l.refs[0].right.segs, [.name("one"), .name("users"), .name("id")])
    }

    func testInvalidInlineRef() {
        let s = parse("postgres db { table t { a int [ref: a.id]\n b int [ref]\n c int [ref: = a.id] } }")
        XCTAssertEqual(codes(s), ["invalid-value", "invalid-value", "invalid-value"])
        XCTAssertEqual(s.diagnostics[0].message, "expected `ref: > table.column` (or `<`, `-`, `<>`)")
    }

    func testSettingsWithoutBrackets() {
        let s = parse("postgres db { table t { email varchar not null\n id int pk } }")
        XCTAssertEqual(
            s.diagnostics.map { "\($0.code): \($0.message)" },
            ["syntax: settings go in brackets: `[not null]`", "syntax: settings go in brackets: `[pk]`"])
        // `timestamp with time zone` and `double precision` are still types.
        let ok = parse("postgres db { table t { a timestamp with time zone\n b double precision } }")
        XCTAssertTrue(ok.diagnostics.isEmpty)
    }

    func testTypeErrors() {
        let s = parse("postgres db { table t { a int: 1\n b int[] x[]\n c 'str'\n d 1 } }")
        XCTAssertEqual(s.diagnostics.map(\.message), [
            "unexpected `:`; settings go in `[...]`, like `[default: 1]`",
            "`[]` must come at the end of the type",
            "unexpected `'str'` in a type",
            "unexpected `1` in a type",
        ])
        // Columns with broken types are dropped.
        XCTAssertEqual(s.tables[0].columns.count, 0)
    }

    func testMissingType() {
        let s = parse("postgres db {\n  table t {\n    a\n  }\n}")
        XCTAssertEqual(s.diagnostics.count, 1)
        let d = s.diagnostics[0]
        XCTAssertEqual([d.code, "\(d.line)", "\(d.col)"], ["missing-type", "3", "5"])
        XCTAssertEqual(d.description, "3:5: error[missing-type]: column `a` has no type")
        XCTAssertEqual(s.tables[0].columns[0].ty.text, "")
        XCTAssertEqual(s.tables[0].columns[0].ty.name, "")
    }

    func testColumnNameErrors() {
        let s = parse("postgres db { table t { 'x' int\n (a, b) } }")
        XCTAssertEqual(s.diagnostics.map(\.message), [
            "expected a column name (quote unusual names: \"my col\")",
            "expected a column name (quote unusual names: \"my col\")",
        ])
    }

    func testInvalidValues() {
        let s = parse(
            "postgres db { table t [color: red, note] { a int [pk: 1, note: true, unique: yes] } }\nproject p [note: #fff]")
        XCTAssertEqual(codes(s), Array(repeating: "invalid-value", count: 6))
        XCTAssertEqual(s.diagnostics.map(\.message), [
            "`color` expects a color like `#3b82f6`",
            "`note` expects a string",
            "`pk` takes no value",
            "`note` expects a string",
            "`unique` takes no value",
            "`note` expects a string",
        ])
        // A bad flag value still sets the flag.
        XCTAssertTrue(s.tables[0].columns[0].pk && s.tables[0].columns[0].unique)
        XCTAssertNil(s.tables[0].note)
    }

    func testNoteValueForms() {
        let s = clean("postgres db { table t [note: 5] { a int [note: Name] }\n table u [note: `expr`] { a int } }")
        XCTAssertEqual(s.tables[0].note, "5")
        XCTAssertEqual(s.tables[0].columns[0].note, "Name")
        XCTAssertEqual(s.tables[1].note, "expr")
    }

    // ---- indexes ------------------------------------------------------------------------------------------

    func testIndexes() {
        let s = clean(
            """
            postgres db { table t {
              a int
              b int
              indexes {
                a [unique, name: 'ix_a']
                (a, b desc) [type: btree, where: `a > 0`, note: 'n']
                `lower(b::text)`
                (a, b) [pk]
              }
            } }
            """)
        let ix = s.tables[0].indexes
        XCTAssertEqual(ix.count, 4)
        XCTAssertTrue(ix[0].unique)
        XCTAssertEqual(ix[0].name, "ix_a")
        XCTAssertEqual(ix[1].columns[1].order, "desc")
        XCTAssertNil(ix[1].columns[0].order)
        XCTAssertEqual(ix[1].kind, "btree")
        XCTAssertEqual(ix[1].note, "n")
        XCTAssertEqual(ix[1].options[0].key, "where")
        XCTAssertEqual(ix[1].options[0].value, .expr("a > 0"))
        XCTAssertTrue(ix[2].columns[0].isExpression)
        XCTAssertEqual(ix[2].columns[0].expr, "lower(b::text)")
        XCTAssertTrue(ix[3].pk)
        XCTAssertEqual(s.tables[0].primaryKey(), [0, 1])
    }

    func testMongoIndexOrders() {
        let s = clean(
            "mongodb m { collection c { a String\n loc Point\n indexes { (a asc, loc 2dsphere)\n a TEXT\n a hashed } } }")
        let ix = s.tables[0].indexes
        XCTAssertEqual(ix[0].columns.map { $0.order }, ["asc", "2dsphere"])
        XCTAssertEqual(ix[1].columns[0].order, "text")
        XCTAssertEqual(ix[2].columns[0].order, "hashed")
    }

    func testIndexErrors() {
        let s = parse("postgres db { table t { a int\n indexes { [unique]\n 'x'\n (a, 1)\n a b c\n a [note] } } }")
        XCTAssertEqual(s.diagnostics.map(\.message), [
            "expected an index column",
            "expected a column name or an `expression`",
            "expected a column name or an `expression`",
            "expected `asc`, `desc`, `text`, `hashed` or `2dsphere`",
            "`note` expects a string",
        ])
        XCTAssertEqual(s.tables[0].indexes.count, 1)
    }

    func testIndexesBlockNeedsABodyElseItIsAColumn() {
        let s = clean("mongodb m { collection c { indexes String } }")
        XCTAssertEqual(s.tables[0].columns.map(\.name), ["indexes"])
    }

    // ---- enums --------------------------------------------------------------------------------------------

    func testEnums() {
        let s = clean(
            """
            postgres db {
              enum status [note: 'Order status'] {
                pending
                'in progress' [note: 'working']
                done [note: 'ok']
              }
              enum e2 { a, b }
              enum e3 { note: 'via body', x }
            }
            """)
        XCTAssertEqual(s.enums.map(\.id), ["db.status", "db.e2", "db.e3"])
        XCTAssertEqual(s.enums[0].note, "Order status")
        XCTAssertEqual(s.enums[0].values.map(\.name), ["pending", "in progress", "done"])
        XCTAssertEqual(s.enums[0].values[1].note, "working")
        XCTAssertEqual(s.enums[1].values.count, 2)
        XCTAssertEqual(s.enums[2].note, "via body")
        XCTAssertEqual(s.enums[2].values.map(\.name), ["x"])
        XCTAssertEqual(s.enums[0].database, 0)
    }

    func testEnumDiagnostics() {
        let s = parse("postgres db { enum [x] { a }\n enum e [foo: 1] { a [bar], 1, a b } }")
        XCTAssertEqual(s.diagnostics.map { "\($0.severity.rawValue)/\($0.code): \($0.message)" }, [
            "error/syntax: expected an enum name",
            "warning/unknown-setting: unknown enum setting `foo`",
            "warning/unknown-setting: unknown enum value setting `bar`",
            "error/syntax: expected an enum value",
            "error/syntax: expected an enum value",
        ])
        XCTAssertEqual(s.enums[0].values.map(\.name), ["a"])
    }

    // ---- refs ---------------------------------------------------------------------------------------------

    func testStandaloneRefsAreCollected() {
        let l = lower(
            """
            postgres db {
              table a { id int [pk]\n x int\n y int }
              table b { id int [pk]\n x int\n y int }
              ref fk_ab: a.x > b.id [delete: cascade, on update: no action, color: #888, note: 'n']
              ref: a.(x, y) > b.(x, y)
              ref {
                b.x - a.id
                b.y <> a.id
              }
              ref named { a.x > b.id }
            }
            ref: db.a.x > db.b.id [name: 'late']
            """)
        XCTAssertTrue(l.diags.isEmpty, "\(l.diags)")
        XCTAssertEqual(l.refs.count, 6)
        let r = l.refs[0]
        XCTAssertEqual(r.name, "fk_ab")
        XCTAssertEqual(r.onDelete, "cascade")
        XCTAssertEqual(r.onUpdate, "no action")
        XCTAssertEqual(r.color, "#888")
        XCTAssertEqual(r.note, "n")
        XCTAssertEqual(r.ctx, 0)
        XCTAssertEqual(r.op, .gt)
        guard case .path(let left) = r.left else { return XCTFail() }
        XCTAssertEqual(left.text, "a.x")
        XCTAssertEqual(l.refs[1].right.segs, [.name("b"), .columns([ColumnName(name: "x", span: l.refs[1].right.segs.columnSpans[0]), ColumnName(name: "y", span: l.refs[1].right.segs.columnSpans[1])])])
        XCTAssertEqual(l.refs[1].right.text, "b.(x, y)")
        XCTAssertEqual([l.refs[2].op, l.refs[3].op], [.minus, .ltGt])
        XCTAssertEqual(l.refs[4].name, "named")
        XCTAssertNil(l.refs[5].ctx)
        XCTAssertEqual(l.refs[5].name, "late")
    }

    func testRefErrors() {
        let s = parse(
            "postgres db { ref a.x > b.y\n ref: a.x = b.y\n ref: a.x > b.y { }\n ref n [color: #fff] { a.x > b.y [foo]\n junk }\n ref: a.x > b.y [color: red, bogus: 1] }")
        XCTAssertEqual(s.diagnostics.map { "\($0.severity.rawValue)/\($0.code): \($0.message)" }, [
            "error/syntax: expected `ref: a.x > b.y` or `ref name: a.x > b.y`",
            "error/syntax: expected `a.x > b.y` (or `<`, `-`, `<>`)",
            "error/syntax: a `ref:` line has no body",
            "error/syntax: put settings on each line of the `ref` block",
            "warning/unknown-setting: unknown relationship setting `foo`",
            "error/syntax: expected `a.x > b.y` (or `<`, `-`, `<>`)",
            "error/invalid-value: `color` expects a color like `#3b82f6`",
            "warning/unknown-setting: unknown relationship setting `bogus`",
        ])
    }

    func testPathRefTextQuotesOddNames() {
        let p = PathRef(segs: [.name("my db"), .name("t"), .star], span: Span(0, 0))
        XCTAssertEqual(p.text, "\"my db\".t.*")
    }

    // ---- groups and diagrams ------------------------------------------------------------------------------

    func testGroupsAndDiagrams() throws {
        let src =
            """
            postgres a { table x { id int }
              group inner [color: #112233] { x }
            }
            postgres b { table z { id int } }
            group all [color: #3E63DD, note: 'everything'] { * }
            group "My Group" { a.*, b.z }
            diagram d [note: 'dia'] { b.z, a.x, b.z
              note: 'body note' }
            diagram "Two Words" { }
            """
        let l = lower(src)
        XCTAssertTrue(l.diags.isEmpty, "\(l.diags)")
        let s = l.schema
        XCTAssertEqual(s.groups.map(\.name), ["inner", "all", "My Group"])
        XCTAssertEqual(s.groups[0].color, "#112233")
        XCTAssertEqual(s.groups[1].note, "everything")
        XCTAssertEqual(s.diagrams.map(\.name), ["d", "Two Words"])
        XCTAssertEqual(s.diagrams[0].note, "body note")
        XCTAssertEqual(l.members.count, 5)
        XCTAssertEqual(l.members[0].ctx, 0)
        XCTAssertNil(l.members[1].ctx)
        XCTAssertEqual(l.members[2].paths.map(\.text), ["a.*", "b.z"])
        XCTAssertEqual(l.members[1].paths.map(\.segs), [[.star]])
        guard case .diagram(let di) = l.members[3].target, case .group(let gi) = l.members[0].target else { return XCTFail() }
        XCTAssertEqual([di, gi], [0, 0])
        XCTAssertEqual(l.members[3].paths.map(\.text), ["b.z", "a.x", "b.z"])
        XCTAssertTrue(s.groups[0].tables.isEmpty)
    }

    func testGroupDiagnostics() {
        let s = parse(
            "group\ngroup g x { a.b [x], 'y' }\ndiagram d [color: #fff, foo] { }\ngroup h [note: 1, bar: 2] { note: 3 }")
        XCTAssertEqual(s.diagnostics.map { "\($0.severity.rawValue)/\($0.code): \($0.message)" }, [
            "error/syntax: expected a group name",
            "error/syntax: unexpected text after the group name",
            "error/syntax: expected a table name, `db.*` or `*`",
            "error/syntax: expected a table name, `db.*` or `*`",
            "warning/unknown-setting: unknown diagram setting `color`",
            "warning/unknown-setting: unknown diagram setting `foo`",
            "warning/unknown-setting: unknown group setting `bar`",
        ])
        XCTAssertEqual(s.groups.map(\.name), ["g", "h"])
        XCTAssertEqual(s.groups[1].note, "3")
    }

    // ---- unknown settings ---------------------------------------------------------------------------------

    func testUnknownSettingsAreKeptOnTablesColumnsIndexes() {
        let s = clean("postgres db { table t [foo: 1] { a strng [bar]\n indexes { a [baz: x] } } }")
        XCTAssertEqual(s.tables[0].options[0].key, "foo")
        XCTAssertEqual(s.tables[0].options[0].value, .num("1"))
        XCTAssertEqual(s.tables[0].columns[0].options[0].key, "bar")
        XCTAssertEqual(s.tables[0].columns[0].options[0].value, .flag)
        XCTAssertEqual(s.tables[0].indexes[0].options[0].value, .name("x"))
        // The `unknown-setting` warnings for these come from check.rs (#10); lowering keeps them as options.
    }

    // ---- values -------------------------------------------------------------------------------------------

    func testValueForms() {
        let l = lower("postgres d { table t [a, b: null, c: (1, `x`, y), d: 1 2, e: #fff, f: TRUE, g: 'q', h: a.b, i: \"x y\", j: -> ] { x int } }")
        let o = l.schema.tables[0].options
        XCTAssertEqual(o.map(\.key), ["a", "b", "c", "d", "e", "f", "g", "h", "i", "j"])
        XCTAssertEqual(o[0].value, .flag)
        XCTAssertEqual(o[1].value, .null)
        XCTAssertEqual(o[2].value, .list([.num("1"), .expr("x"), .name("y")]))
        XCTAssertEqual(o[3].value, .raw("1 2"))
        XCTAssertEqual(o[4].value, .color("#fff"))
        XCTAssertEqual(o[5].value, .bool(true))
        XCTAssertEqual(o[6].value, .str("q"))
        XCTAssertEqual(o[7].value, .name("a.b"))
        XCTAssertEqual(o[8].value, .name("\"x y\""))
    }

    func testValueText() {
        XCTAssertEqual(Value.flag.text, "true")
        XCTAssertEqual(Value.null.text, "null")
        XCTAssertEqual(Value.bool(false).text, "false")
        XCTAssertEqual(Value.str("a").text, "a")
        XCTAssertEqual(Value.list([.num("1"), .list([.name("x")])]).text, "(1, (x))")
    }

    // ---- model helpers ------------------------------------------------------------------------------------

    func testModelHelpers() {
        let s = clean("postgres db { table t { a int [pk]\n b int [pk]\n c int }\n table u { a int\n b int\n indexes { (b, `x`, a) [pk] } } }")
        XCTAssertEqual(table(s, "db.t").primaryKey(), [0, 1])
        XCTAssertEqual(table(s, "db.u").primaryKey(), [1, 0])
        XCTAssertEqual(s.columnId(table: 1, column: 1), "db.u.b")
        XCTAssertFalse(s.hasErrors)
        XCTAssertNil(s.table("nope"))
        XCTAssertNil(s.database("nope"))
        XCTAssertEqual(TableKind.materializedView.keyword, "materialized view")
        let ep = { (c: Cardinality) in Endpoint(table: 0, columns: [], cardinality: c) }
        let span = Span(0, 0)
        let manyOne = Ref(kind: .reference, name: nil, from: ep(.many), to: ep(.one), span: span)
        XCTAssertEqual(manyOne.child.cardinality, .many)
        XCTAssertEqual(manyOne.parent.cardinality, .one)
        let oneMany = Ref(kind: .reference, name: nil, from: ep(.one), to: ep(.many), span: span)
        XCTAssertEqual(oneMany.child.cardinality, .many)
        XCTAssertEqual(oneMany.parent.cardinality, .one)
        let oneOne = Ref(kind: .reference, name: nil, from: ep(.one), to: ep(.one), span: span)
        XCTAssertEqual(oneOne.child.cardinality, .one)
    }

    func testDiagnosticsAreSortedAndHaveLines() {
        let s = parse("postgres db {\n  table t { a }\n  foo\n}\nbar")
        XCTAssertEqual(s.diagnostics.map { "\($0.line):\($0.col)" }, ["2:13", "3:3", "5:1"])
    }

    func testSyntaxDiagnosticsAreKept() {
        let s = parse("postgres db { table a {\n id int [pk\n }\n table b {\n id int [pk]\n } }")
        XCTAssertTrue(s.hasErrors)
        XCTAssertEqual(s.tables.count, 2)
    }

    func testEmptyAndCommentOnlyInput() {
        let s = clean("// nothing\n")
        XCTAssertEqual(s, Schema())
        XCTAssertEqual(clean("").tables.count, 0)
    }

    // ---- unicode and spans --------------------------------------------------------------------------------

    func testSpansAreUtf8ByteOffsets() {
        let src = "postgres db { table \"caf\u{E9}\" { \u{43D}\u{430}\u{437}\u{432} int } }"
        let s = clean(src)
        XCTAssertEqual(s.tables[0].name, "caf\u{E9}")
        XCTAssertEqual(s.tables[0].nameSpan.text(src), "\"caf\u{E9}\"")
        XCTAssertEqual(s.tables[0].columns[0].name, "\u{43D}\u{430}\u{437}\u{432}")
    }

    // ---- performance --------------------------------------------------------------------------------------

    func testLargeSchemaLowersQuickly() {
        var src = "postgres big {\n"
        for t in 0..<2200 {
            src += "  table t\(t) {\n    id bigint [pk]\n"
            for c in 0..<10 { src += "    c\(c) varchar(255) [not null, default: 'x']\n" }
            src += "    indexes { (c0, c1) [unique] }\n  }\n"
        }
        src += "}\n"
        let start = Date()
        let s = parse(src)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(s.tables.count, 2200)
        XCTAssertEqual(s.tables[2199].columns.count, 11)
        XCTAssertLessThan(elapsed, 5)
    }

    // ---- JSON ---------------------------------------------------------------------------------------------

    func testModelJSONShape() throws {
        let src = """
            project p [note: 'n']
            postgres main {
              table billing.invoices [color: #fff] {
                id bigint [pk, default: `nextval('s')`]
                amount numeric(12, 2) [not null, check: `amount > 0`, default: 0]
                tags text[] [default]
                indexes { (id, `lower(id)` desc) [unique] }
              }
            }
            mongodb m { collection c { shipping { a int } } }
            """
        let s = parse(src)
        let j = try json(s)
        XCTAssertEqual(Set(j.keys), ["project", "databases", "tables", "refs", "enums", "groups", "diagrams", "diagnostics"])
        let project = try XCTUnwrap(j["project"] as? [String: Any])
        XCTAssertEqual(Set(project.keys), ["name", "note", "options", "span"])
        let dbs = try XCTUnwrap(j["databases"] as? [[String: Any]])
        XCTAssertEqual(dbs[0]["engine"] as? String, "postgres")
        XCTAssertEqual(dbs[1]["engine"] as? String, "mongodb")
        XCTAssertTrue(dbs[0]["note"] is NSNull)
        XCTAssertEqual(Set(dbs[0].keys), ["name", "engine", "note", "options", "span", "name_span"])
        let tables = try XCTUnwrap(j["tables"] as? [[String: Any]])
        let inv = tables[0]
        XCTAssertEqual(Set(inv.keys), ["id", "database", "kind", "schema", "name", "columns", "indexes", "color", "note", "query", "owner", "options", "span", "name_span"])
        XCTAssertEqual(inv["id"] as? String, "main.billing.invoices")
        XCTAssertEqual(inv["kind"] as? String, "table")
        XCTAssertEqual(inv["schema"] as? String, "billing")
        XCTAssertTrue(inv["owner"] is NSNull)
        XCTAssertTrue(inv["query"] is NSNull)
        // Inline embeds: owner is a two-element array.
        XCTAssertEqual(tables[2]["owner"] as? [Int], [1, 0])
        XCTAssertEqual(tables[2]["kind"] as? String, "embed")
        let cols = try XCTUnwrap(inv["columns"] as? [[String: Any]])
        XCTAssertEqual(Set(cols[0].keys), ["name", "ty", "pk", "not_null", "unique", "increment", "default", "note", "fk", "embed", "enum_type", "options", "span", "name_span"])
        XCTAssertEqual(cols[0]["default"] as? [String: String], ["kind": "expr", "value": "nextval('s')"])
        XCTAssertTrue(cols[0]["embed"] is NSNull)
        let ty = try XCTUnwrap(cols[1]["ty"] as? [String: Any])
        XCTAssertEqual(Set(ty.keys), ["text", "name", "args", "array_dims", "span"])
        XCTAssertEqual(ty["array_dims"] as? Int, 0)
        let args = try XCTUnwrap(ty["args"] as? [[String: String]])
        XCTAssertEqual(args, [["kind": "literal", "value": "12"], ["kind": "literal", "value": "2"]])
        let opts = try XCTUnwrap(cols[1]["options"] as? [[String: Any]])
        XCTAssertEqual(opts[0]["key"] as? String, "check")
        XCTAssertEqual(opts[0]["value"] as? [String: String], ["kind": "expr", "value": "amount > 0"])
        XCTAssertEqual(cols[1]["default"] as? [String: String], ["kind": "num", "value": "0"])
        // Unit variants carry no `value`.
        XCTAssertEqual(cols[2]["default"] as? [String: String], ["kind": "flag"])
        let ixs = try XCTUnwrap(inv["indexes"] as? [[String: Any]])
        XCTAssertEqual(Set(ixs[0].keys), ["columns", "pk", "unique", "name", "kind", "note", "options", "span"])
        let parts = try XCTUnwrap(ixs[0]["columns"] as? [[String: Any]])
        XCTAssertEqual(Set(parts[1].keys), ["expr", "is_expression", "order", "span"])
        XCTAssertEqual(parts[1]["order"] as? String, "desc")
        XCTAssertEqual(parts[1]["is_expression"] as? Bool, true)
        let span = try XCTUnwrap(inv["span"] as? [String: Int])
        XCTAssertEqual(Set(span.keys), ["start", "end"])
    }

    func testJSONEnumSpellings() throws {
        let kinds: [(TableKind, String)] = [
            (.table, "table"), (.collection, "collection"), (.embed, "embed"), (.view, "view"),
            (.materializedView, "materialized_view"), (.dictionary, "dictionary"),
        ]
        for (k, name) in kinds {
            XCTAssertEqual(String(decoding: try JSONEncoder().encode([k]), as: UTF8.self), "[\"\(name)\"]")
        }
        XCTAssertEqual(String(decoding: try JSONEncoder().encode([Engine.mongoDb, .clickHouse]), as: UTF8.self), "[\"mongodb\",\"clickhouse\"]")
        XCTAssertEqual(String(decoding: try JSONEncoder().encode([RefKind.reference, .embedding, .lineage]), as: UTF8.self), "[\"reference\",\"embedding\",\"lineage\"]")
        XCTAssertEqual(String(decoding: try JSONEncoder().encode([Cardinality.one, .many]), as: UTF8.self), "[\"one\",\"many\"]")
    }

    func testJSONRefAndOwnerAndValueShapes() throws {
        let ref = Ref(
            kind: .embedding, name: nil, from: Endpoint(table: 0, columns: [1], cardinality: .many),
            to: Endpoint(table: 2, columns: [], cardinality: .one), span: Span(1, 2))
        let data = try JSONEncoder().encode(ref)
        let j = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(
            Set(j.keys),
            ["kind", "name", "from", "to", "on_delete", "on_update", "color", "note", "cross_database", "optional", "span"])
        XCTAssertTrue(j["name"] is NSNull)
        XCTAssertEqual(j["cross_database"] as? Bool, false)
        let from = try XCTUnwrap(j["from"] as? [String: Any])
        XCTAssertEqual(Set(from.keys), ["table", "columns", "cardinality"])
        XCTAssertEqual(from["cardinality"] as? String, "many")

        let v = Value.list([.num("1"), .null, .bool(true), .raw("a b"), .color("#fff"), .name("n"), .str("s"), .expr("e"), .flag])
        let vd = try JSONEncoder().encode(v)
        let back = try JSONDecoder().decode(Value.self, from: vd)
        XCTAssertEqual(back, v)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: vd) as? [String: Any])
        XCTAssertEqual(obj["kind"] as? String, "list")
        XCTAssertEqual((obj["value"] as? [[String: Any]])?.count, 9)

        let enumJSON = try JSONEncoder().encode(Enum(id: "d.e", database: 0, name: "e", span: Span(0, 1)))
        let ej = try XCTUnwrap(JSONSerialization.jsonObject(with: enumJSON) as? [String: Any])
        XCTAssertEqual(Set(ej.keys), ["id", "database", "name", "values", "note", "span"])
        let g = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(Group(name: "g", span: Span(0, 1)))) as? [String: Any])
        XCTAssertEqual(Set(g.keys), ["name", "color", "note", "tables", "span"])
        let d = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(Diagram(name: "g", span: Span(0, 1)))) as? [String: Any])
        XCTAssertEqual(Set(d.keys), ["name", "note", "tables", "span"])
    }

    func testModelRoundTripsThroughJSON() throws {
        let s = parse("postgres main { table t { a int [pk, default: 1]\n b varchar(5)[] } }\nmongodb m { collection c { x { y int } } }\nfoo")
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(Schema.self, from: data)
        XCTAssertEqual(back, s)
    }

    func testDiagnosticJSON() throws {
        let s = parse("foo")
        let j = try json(s)
        let d = try XCTUnwrap((j["diagnostics"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(d.keys), ["severity", "code", "message", "span", "line", "col"])
        XCTAssertEqual(d["severity"] as? String, "error")
        XCTAssertEqual(d["code"] as? String, "unknown-statement")
        XCTAssertEqual(d["line"] as? Int, 1)
        XCTAssertEqual(d["col"] as? Int, 1)
    }

    // ---- format helpers -----------------------------------------------------------------------------------

    func testFormatStrings() {
        XCTAssertEqual(formatString("it's", 0), "'it\\'s'")
        XCTAssertEqual(formatString("a\nb", 0), "'''\n  a\n  b\n'''")
        XCTAssertEqual(formatString("a\n\nb", 1), "'''\n    a\n\n    b\n  '''")
        XCTAssertEqual(formatString("  a\n  b", 0), "'  a\\n  b'")
        XCTAssertEqual(formatString("x '''y''' z\nw", 0), "'''\n  x \\'''y\\''' z\n  w\n'''")
    }

    // ---- resolution and checks (#10) ------------------------------------------------------------------------

    func testResolvedRefsFromExamples() throws {
        let s = SchmKit.parse(
            """
            postgres db {
              enum status { a, b }
              table users { id int [pk] }
              table orders { id int [pk]\n u int [ref: > users.id]\n st status }
            }
            mongodb m { embed E { x int }\n collection c { _id int [pk]\n e E } }
            group g { db.* }
            diagram d { m.c }
            """)
        XCTAssertTrue(s.diagnostics.isEmpty, render(s))
        XCTAssertTrue(col(table(s, "db.orders"), "u").fk)
        XCTAssertEqual(col(table(s, "db.orders"), "st").enumType, 0)
        XCTAssertEqual(col(table(s, "m.c"), "e").embed, s.tableIndex("m.E"))
        XCTAssertEqual(s.refs.map(\.kind), [.reference, .embedding])
        XCTAssertEqual(s.groups[0].tables, [0, 1])
        XCTAssertEqual(s.diagrams[0].tables.count, 2)
        let lowered = lower("postgres db { table a { id int [pk] }\n table b { a int [ref: > a.id] } }")
        XCTAssertEqual(lowered.refs.count, 1)
        XCTAssertTrue(lowered.schema.refs.isEmpty)
    }

    func testCheckDiagnostics() throws {
        let s = SchmKit.parse(
            """
            postgres db { collection c { a int }\n table t [foo: 1] { a strng [bar]\n a int } }
            clickhouse ch { table e { a UInt8 } }
            """)
        XCTAssertEqual(
            s.diagnostics.map { "\($0.severity.rawValue)[\($0.code)]" },
            ["error[not-supported]", "warning[unknown-setting]", "warning[unknown-type]", "warning[unknown-setting]",
             "error[duplicate]", "warning[engine]"])
    }
}

private extension Array where Element == TypeArg {
    var typeSpan: Span {
        if case .type(let t)? = first { return t.span }
        return Span(0, 0)
    }
}

private extension Array where Element == Seg {
    var columnSpans: [Span] {
        for s in self { if case .columns(let c) = s { return c.map(\.span) } }
        return []
    }
}
