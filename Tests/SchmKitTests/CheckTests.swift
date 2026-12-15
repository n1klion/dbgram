import XCTest

@testable import SchmKit

final class CheckTests: XCTestCase {
    private func msgs(_ s: Schema) -> [String] { s.diagnostics.map(\.message) }

    // ---- ports from crates/core/tests/model.rs ------------------------------------------------------------

    func testDiagnosticsHaveLinesAndColumns() {
        let s = parse("postgres db {\n  table t {\n    a\n  }\n}")
        XCTAssertEqual(s.diagnostics.count, 1)
        let d = s.diagnostics[0]
        XCTAssertEqual(d.code, "missing-type")
        XCTAssertEqual(d.line, 3)
        XCTAssertEqual(d.col, 5)
        XCTAssertEqual(d.description, "3:5: error[missing-type]: column `a` has no type")
    }

    func testBrokenLinesKeepTheRest() {
        let s = parse(
            """
            postgres db {
              table a {
                id int [pk
              }
              table b {
                id int [pk]
                a_id int [ref: > a.id]
              }
            }
            """)
        XCTAssertTrue(s.hasErrors)
        XCTAssertEqual(s.tables.count, 2)
        XCTAssertEqual(tableOf(s, "db.b").columns.count, 2)
    }

    func testUnknownStatements() {
        let s = parse("table t { a int }\nfoo bar\npostgres db { collection c { a int }\n widget w }")
        XCTAssertEqual(codesOf(s), ["unknown-statement", "unknown-statement", "not-supported", "unknown-statement"])
        XCTAssertTrue(s.diagnostics[0].message.contains("must be inside a database"))
    }

    func testQuotedNamesAndMultilineNotes() {
        let s = cleanParse(
            """
            postgres db {
              table "order items" {
                "unit price" numeric
                note: '''
                  First line.
                  Second line.
                '''
              }
            }
            """)
        XCTAssertEqual(s.tables[0].id, "db.order items")
        XCTAssertEqual(s.tables[0].columns[0].name, "unit price")
        XCTAssertEqual(s.tables[0].note, "First line.\nSecond line.")
    }

    func testIndexOnMissingColumn() {
        let s = parse("postgres db { table t { a int\n indexes { (a, zz) } } }")
        XCTAssertEqual(codesOf(s), ["unresolved"])
        XCTAssertEqual(msgs(s), ["table `db.t` has no column `zz`"])
    }

    func testEmbeddedDocumentsOutsideMongo() {
        let s = parse("postgres db { table t { meta { a int } } }")
        XCTAssertEqual(codesOf(s), ["not-supported"])
        XCTAssertEqual(msgs(s), ["embedded documents are only available in mongodb, not in postgres"])
    }

    func testBodyOnANonObjectField() {
        let s = parse("mongodb m { collection c { meta String { a int } } }")
        XCTAssertEqual(codesOf(s), ["syntax"])
    }

    func testDuplicates() {
        let s = parse(
            """
            postgres db { table t { a int\n a text }\n table t { x int }\n enum e { x, x } }
            postgres db { }
            group g { db.t }\n group g { db.t }
            """)
        XCTAssertEqual(codesOf(s), ["duplicate", "duplicate", "duplicate", "duplicate", "duplicate"])
        XCTAssertEqual(
            msgs(s),
            [
                "column `a` is defined twice in `db.t`",
                "table `db.t` is defined twice",
                "value `x` is listed twice in `db.e`",
                "database `db` is defined twice",
                "group `g` is defined twice",
            ])
    }

    func testDuplicateEnumsAndDiagrams() {
        let s = parse(
            "postgres db { enum e { a }\n enum e { b } }\ndiagram d { }\ndiagram d { }")
        XCTAssertEqual(msgs(s), ["enum `db.e` is defined twice", "diagram `d` is defined twice"])
    }

    func testUnknownTypesAndSettingsAreWarnings() {
        let s = parse(
            """
            postgres db { table t [foo: 1] { a strng [bar] } }
            clickhouse ch { table e [engine: Memory] { a Nullable(Strin)\n b LowCardinality(String) } }
            mongodb m { collection c { a ObjectID\n b string\n c Whatever } }
            """)
        XCTAssertEqual(
            s.diagnostics.map { "\($0.severity.rawValue)/\($0.code)" },
            [
                "warning/unknown-setting", "warning/unknown-type", "warning/unknown-setting", "warning/unknown-type",
                "warning/unknown-type",
            ])
        XCTAssertFalse(s.hasErrors)
        XCTAssertEqual(s.tables[0].options[0].key, "foo")
        XCTAssertEqual(
            msgs(s),
            [
                "unknown setting `foo` for a postgres table", "unknown postgres type `strng`",
                "unknown column setting `bar` for postgres", "unknown clickhouse type `Strin`",
                "unknown mongodb type `Whatever`",
            ])
    }

    func testClickhouseEngineChecks() {
        let s = parse(
            """
            clickhouse ch {
              table a { x UInt8 }
              table b [engine: MergeTree] { x UInt8 }
              table c [engine: MergeTree, order_by: tuple()] { x UInt8 }
              table d [engine: Log] { x UInt8 }
            }
            """)
        XCTAssertEqual(codesOf(s), ["engine", "engine"])
        XCTAssertEqual(
            msgs(s),
            [
                "clickhouse table `ch.a` has no `engine`",
                "a MergeTree table needs `order_by` (use `order_by: tuple()` for no sorting)",
            ])
        XCTAssertEqual(s.tables[2].option("order_by")?.value, .raw("tuple()"))
    }

    func testClickhouseHasNoEnumStatement() {
        let s = parse("clickhouse ch { enum e { a } }")
        XCTAssertEqual(codesOf(s), ["not-supported"])
        XCTAssertEqual(msgs(s), ["`enum` is not available in a clickhouse database; use the `Enum8('a' = 1, ...)` type"])
    }

    func testKeywordsAreCaseInsensitive() {
        let s = cleanParse("Postgres db { TABLE t { a INT [PK, Not Null] } }")
        XCTAssertTrue(s.tables[0].columns[0].pk && s.tables[0].columns[0].notNull)
    }

    func testSettingsWithoutBrackets() {
        let s = parse("postgres db { table t { email varchar not null\n id int pk } }")
        XCTAssertEqual(
            s.diagnostics.map { "\($0.code): \($0.message)" },
            ["syntax: settings go in brackets: `[not null]`", "syntax: settings go in brackets: `[pk]`"])
        // `timestamp with time zone` and `double precision` are still types.
        let t = parse("postgres db { table t { a timestamp with time zone\n b double precision } }")
        XCTAssertTrue(t.diagnostics.isEmpty)
    }

    func testModelSerializesToJSON() throws {
        let s = cleanParse(try exampleSource("analytics.schm"))
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        XCTAssertEqual(((json["databases"] as? [[String: Any]])?[0])?["engine"] as? String, "postgres")
        XCTAssertEqual(((json["tables"] as? [[String: Any]])?[0])?["kind"] as? String, "table")
        XCTAssertEqual(((json["refs"] as? [[String: Any]])?[0])?["kind"] as? String, "reference")
    }

    // ---- every code of spec/language.md section 8 --------------------------------------------------------

    func testCodeSyntax() {
        let s = parse("postgres db { table t { a int [pk } }")
        XCTAssertTrue(codesOf(s).contains("syntax"))
        XCTAssertEqual(s.diagnostics.first { $0.code == "syntax" }?.severity, .error)
    }

    func testCodeUnknownStatement() {
        let s = parse("postgres db { widget w }")
        XCTAssertEqual(codesOf(s), ["unknown-statement"])
        XCTAssertEqual(s.diagnostics[0].severity, .error)
    }

    func testCodeNotSupportedPerEngine() {
        let s = parse(
            """
            postgres p { collection c { a int }\n dictionary d { } }
            mongodb m { table t { a int }\n materialized view mv [from: t] }
            clickhouse ch { embed e { a UInt8 }\n collection c { a UInt8 } }
            """)
        let ns = s.diagnostics.filter { $0.code == "not-supported" }
        XCTAssertFalse(ns.isEmpty)
        XCTAssertTrue(ns.allSatisfy { $0.severity == .error })
        XCTAssertTrue(
            ns.contains { $0.message == "`collection` is not available in a postgres database" }, msgs(s).joined(separator: "\n"))
    }

    func testKindAllowedMatrix() {
        let ok = cleanParse(
            """
            postgres p { table t { id int [pk] }\n view v [from: t]\n materialized view mv [from: t] }
            mongodb m { collection c { _id ObjectId }\n embed e { a Int }\n view w [from: c] }
            clickhouse ch { table t [engine: Memory] { a UInt8 }\n view v [from: t]\n materialized view mv [from: t, to: t, engine: Memory]\n dictionary d [source: x] }
            """)
        XCTAssertEqual(ok.tables.count, 10)
    }

    func testCodeDuplicate() {
        let s = parse("postgres db { table t { a int }\n table t { a int } }")
        XCTAssertEqual(codesOf(s), ["duplicate"])
        XCTAssertEqual(s.diagnostics[0].severity, .error)
    }

    func testCodeUnresolved() {
        let s = parse("postgres db { table t { a int [ref: > nope.id] } }")
        XCTAssertEqual(codesOf(s), ["unresolved"])
        XCTAssertEqual(s.diagnostics[0].severity, .error)
    }

    func testCodeAmbiguous() {
        let s = parse(
            "postgres a { table t { id int [pk] } }\npostgres b { table t { id int [pk] } }\ngroup g { t }")
        XCTAssertEqual(codesOf(s), ["ambiguous"])
        XCTAssertEqual(s.diagnostics[0].severity, .error)
    }

    func testCodeRefMismatch() {
        let s = parse("postgres db { table a { x int\n y int }\n ref: a.(x, y) > a.x }")
        XCTAssertEqual(codesOf(s), ["ref-mismatch"])
        XCTAssertEqual(s.diagnostics[0].severity, .error)
    }

    func testCodeMissingType() {
        let s = parse("postgres db { table t {\n a\n } }")
        XCTAssertEqual(codesOf(s), ["missing-type"])
        XCTAssertEqual(s.diagnostics[0].severity, .error)
    }

    func testCodeUnknownType() {
        let s = parse("postgres db { table t { a strng } }")
        XCTAssertEqual(codesOf(s), ["unknown-type"])
        XCTAssertEqual(s.diagnostics[0].severity, .warning)
        XCTAssertFalse(s.hasErrors)
    }

    func testCodeUnknownSetting() {
        let s = parse("postgres db { table t [zzz: 1] { a int } }")
        XCTAssertEqual(codesOf(s), ["unknown-setting"])
        XCTAssertEqual(s.diagnostics[0].severity, .warning)
    }

    func testCodeInvalidValue() {
        let s = parse("postgres db { table t [color: 'red'] { a int } }")
        XCTAssertEqual(codesOf(s), ["invalid-value"])
        XCTAssertEqual(s.diagnostics[0].severity, .error)
    }

    func testInvalidIndexOrder() {
        let s = parse("mongodb m { collection c { a int\n indexes { (a bogus) } } }")
        XCTAssertEqual(codesOf(s), ["invalid-value"])
        XCTAssertEqual(msgs(s), ["unknown index order `bogus`"])
        let ok = cleanParse(
            "mongodb m { collection c { a Int\n b Int\n indexes { (a asc, b desc) \n (a text)\n (a hashed)\n (a 2dsphere)\n (b 2d) } } }")
        XCTAssertEqual(ok.tables[0].indexes.count, 5)
    }

    func testCodeEngine() {
        let s = parse("clickhouse ch { table t { a UInt8 } }")
        XCTAssertEqual(codesOf(s), ["engine"])
        XCTAssertEqual(s.diagnostics[0].severity, .warning)
        // `primary_key` also satisfies the MergeTree check, and views need no engine.
        let ok = cleanParse(
            "clickhouse ch { table t [engine: ReplacingMergeTree, primary_key: a] { a UInt8 }\n view v [from: t] }")
        XCTAssertTrue(ok.diagnostics.isEmpty)
    }

    // ---- settings and types per engine --------------------------------------------------------------------

    func testKnownSettingsPerEngineAreAccepted() {
        _ = cleanParse(
            """
            postgres p {
              table t [partition_by: a, inherits: x, unlogged: true] { a int [check: `a > 0`]\n indexes { a [where: `a > 0`, include: b, using: gin] } }
            }
            mongodb m {
              collection c [capped: true, size: 1, max: 2, validation: x, timeseries: y, expire_after: 3] { a Int\n indexes { a [sparse, ttl: 1, expire_after: 2, partial: x] } }
            }
            clickhouse ch {
              table t [engine: MergeTree, order_by: a, partition_by: a, sample_by: a, ttl: a, settings: x, cluster: c] { a UInt8 [codec: ZSTD, ttl: x, materialized: 1, alias: 2, ephemeral: 3]\n indexes { a [granularity: 3] } }
            }
            """)
    }

    func testUnknownIndexSettingAndColumnSettingPerEngine() {
        let s = parse(
            """
            postgres p { table t { a int [codec: x]\n indexes { a [granularity: 1] } } }
            mongodb m { collection c { a Int [check: x]\n indexes { a [using: gin] } } }
            clickhouse ch { table t [engine: Memory] { a UInt8 [check: x]\n indexes { a [sparse] } } }
            """)
        XCTAssertEqual(
            msgs(s),
            [
                "unknown column setting `codec` for postgres", "unknown index setting `granularity` for postgres",
                "unknown column setting `check` for mongodb", "unknown index setting `using` for mongodb",
                "unknown column setting `check` for clickhouse", "unknown index setting `sparse` for clickhouse",
            ])
    }

    func testViewAndDictionarySettings() {
        let s = parse(
            """
            postgres p { table t { id int [pk] }\n view v [to: t] }
            mongodb m { collection c { a Int }\n view w [from: c, pipeline: x, to: c] }
            clickhouse ch { table t [engine: Memory] { a UInt8 }\n view v [from: t, engine: Memory]\n dictionary d [source: x, layout: y, lifetime: 1, range: 2, cluster: z, order_by: a] }
            """)
        XCTAssertEqual(
            msgs(s),
            [
                "unknown setting `to` for a postgres view", "unknown setting `to` for a mongodb view",
                "unknown setting `engine` for a clickhouse view", "unknown setting `order_by` for a clickhouse dictionary",
            ])
    }

    func testPostgresTypesAreCaseInsensitive() {
        let s = cleanParse(
            "postgres db { table t { a BigInt\n b Timestamp With Time Zone\n c VARCHAR(5)[]\n d jsonb\n e numeric(10, 2) } }")
        XCTAssertEqual(s.tables[0].columns.count, 5)
    }

    func testMongoTypesAreCaseInsensitive() {
        let s = cleanParse("mongodb m { collection c { a ObjectId\n b STRING\n c Decimal128\n d Date } }")
        XCTAssertEqual(s.tables[0].columns.count, 4)
    }

    func testClickhouseTypesAreCaseSensitiveWithAliases() {
        let s = parse(
            "clickhouse ch { table t [engine: Memory] { a UInt8\n b uint8\n c INT\n d Text\n e DateTime64(3, 'UTC')\n f Enum8('a' = 1) } }")
        XCTAssertEqual(msgs(s), ["unknown clickhouse type `uint8`"])
    }

    func testClickhouseNestedTypeArguments() {
        let s = parse(
            """
            clickhouse ch { table t [engine: Memory] {
              a Array(Nullable(Strng))
              b Map(String, Array(Bad))
              c Tuple(Int8, Worse)
              d FixedString(Wat)
              e Nullable(String)
            } }
            """)
        XCTAssertEqual(
            msgs(s),
            [
                "unknown clickhouse type `Strng`", "unknown clickhouse type `Bad`", "unknown clickhouse type `Worse`",
            ])
    }

    func testEnumAndEmbedTypesAreKnown() {
        let s = cleanParse(
            """
            postgres a { enum status { x }\n table t { s status\n u a.status\n v status[] } }
            postgres b { table t { s a.status } }
            mongodb m { embed Money { v Int }\n collection c { p Money\n q m.Money } }
            """)
        XCTAssertEqual(tableOf(s, "a.t").columns.map(\.enumType), [0, 0, 0])
        XCTAssertEqual(tableOf(s, "b.t").columns[0].enumType, 0)
        XCTAssertEqual(tableOf(s, "m.c").columns.map(\.embed), [2, 2])
    }

    func testTypeDefinedByIdInAnotherDatabaseIsKnownEvenWhenNotLinked() {
        // `a.status` from a Postgres column in another database: linked as an enum through `db.Name`.
        let s = cleanParse("postgres a { enum status { x } }\npostgres b { table t { s a.status } }")
        XCTAssertEqual(s.tables[0].columns[0].enumType, 0)
        // Dotted type names that are not defined anywhere stay unknown.
        let u = parse("postgres b { table t { s zz.status } }")
        XCTAssertEqual(codesOf(u), ["unknown-type"])
    }

    func testDiagnosticsAreSortedByPosition() {
        let s = parse(
            """
            clickhouse ch { table t { a Bad } }
            postgres db { table x { a strng }\n table x { b int } }
            group g { nope }
            """)
        let positions = s.diagnostics.map { $0.span.start }
        XCTAssertEqual(positions, positions.sorted())
        XCTAssertEqual(Set(codesOf(s)), ["engine", "unknown-type", "duplicate", "unresolved"])
    }
}
