import XCTest

@testable import SchmKit

final class ResolveTests: XCTestCase {
    // ---- examples (crates/core/tests/model.rs) ------------------------------------------------------------

    func testExamplesParseWithoutDiagnostics() throws {
        for name in ["shop-postgres.schm", "shop-mongo.schm", "analytics.schm"] {
            let s = parse(try exampleSource(name))
            XCTAssertTrue(s.diagnostics.isEmpty, "\(name):\n\(renderDiags(s))")
            XCTAssertFalse(s.tables.isEmpty)
        }
    }

    func testShopPostgresExample() throws {
        let s = cleanParse(try exampleSource("shop-postgres.schm"))
        XCTAssertEqual(s.project?.name, "shop")
        XCTAssertEqual(s.tables.count, 14)
        XCTAssertEqual(s.refs.count, 17)
        let orders = tableOf(s, "shop.orders")
        XCTAssertTrue(colOf(orders, "customer_id").fk)
        XCTAssertEqual(colOf(orders, "status").enumType, 0)
        // Nullable foreign key -> optional relationship.
        XCTAssertTrue(refBetween(s, "shop.orders", "shop.customers").optional)
        XCTAssertFalse(refBetween(s, "shop.orders", "shop.addresses").optional)
        // Self-reference.
        XCTAssertTrue(refBetween(s, "shop.categories", "shop.categories").optional)
        // One-to-one.
        let ship = refBetween(s, "shop.shipments", "shop.orders")
        XCTAssertEqual(ship.from.cardinality, .one)
        XCTAssertEqual(ship.to.cardinality, .one)
        // Composite primary key from an index.
        XCTAssertEqual(tableOf(s, "shop.cart_items").primaryKey().count, 2)
        XCTAssertEqual(s.groups.count, 3)
        XCTAssertEqual(s.groups[1].tables.count, 5)
        XCTAssertEqual(s.groups[0].color, "#3E63DD")
        XCTAssertEqual(s.enums[0].values.count, 5)
        XCTAssertEqual(s.enums[0].values[4].note, "Refund issued if already paid")
    }

    func testShopMongoExample() throws {
        let s = cleanParse(try exampleSource("shop-mongo.schm"))
        // 6 collections, 1 named embed, 3 inline embeds.
        XCTAssertEqual(s.tables.count, 10)
        let price = tableOf(s, "shop.products.price")
        XCTAssertEqual(price.kind, .embed)
        XCTAssertEqual(price.name, "products.price")
        XCTAssertEqual(price.owner, Owner(table: try XCTUnwrap(s.tableIndex("shop.products")), column: 4))
        XCTAssertEqual(tableOf(s, "shop.orders.items").columns.count, 3)
        // `ref: > products` points at the primary key.
        let r = refBetween(s, "shop.orders.items", "shop.products")
        XCTAssertEqual(s.tables[r.to.table].columns[r.to.columns[0]].name, "_id")
        // Embedding relationships: arrays are "many".
        let addr = refBetween(s, "shop.customers", "shop.Address")
        XCTAssertEqual(addr.kind, .embedding)
        XCTAssertEqual(addr.to.cardinality, .many)
        let ship = refBetween(s, "shop.orders", "shop.orders.shipping")
        XCTAssertEqual(ship.to.cardinality, .one)
        XCTAssertTrue(ship.optional)
        XCTAssertEqual(colOf(tableOf(s, "shop.customers"), "addresses").embed, s.tableIndex("shop.Address"))
        // Diagrams pull in the embedded documents of their tables.
        let checkout = s.diagrams[1]
        XCTAssertEqual(checkout.name, "Checkout")
        let ids = checkout.tables.map { s.tables[$0].id }
        XCTAssertTrue(ids.contains("shop.Address"))
        XCTAssertTrue(ids.contains("shop.orders.items"))
        XCTAssertTrue(ids.contains("shop.products.price"))
    }

    func testAnalyticsExample() throws {
        let s = cleanParse(try exampleSource("analytics.schm"))
        XCTAssertEqual(s.databases.count, 3)
        XCTAssertEqual(s.databases[2].engine, .clickHouse)
        XCTAssertTrue(try XCTUnwrap(s.project?.note).hasPrefix("Product analytics.\nEvents"))
        let inv = tableOf(s, "main.billing.invoices")
        XCTAssertEqual(inv.schema, "billing")
        XCTAssertEqual(colOf(inv, "amount").ty.text, "numeric(12, 2)")
        XCTAssertEqual(colOf(inv, "amount").options[0].key, "check")
        XCTAssertTrue(refBetween(s, "app.orders", "main.users").crossDatabase)
        XCTAssertFalse(refBetween(s, "main.billing.invoices", "main.users").crossDatabase)
        let named = try XCTUnwrap(s.refs.first { $0.name == "order_invoice" })
        XCTAssertTrue(named.crossDatabase && named.optional)
        XCTAssertEqual(named.note, "Set once the order is paid")
        // Lineage: page_views -> daily_views_mv -> daily_views.
        _ = refBetween(s, "events.page_views", "events.daily_views_mv")
        XCTAssertEqual(refBetween(s, "events.daily_views_mv", "events.daily_views").kind, .lineage)
        XCTAssertEqual(s.diagrams[0].tables.count, 4)
        XCTAssertEqual(s.columnId(table: try XCTUnwrap(s.tableIndex("main.users")), column: 1), "main.users.email")
    }

    // ---- standalone, inline, named and block refs ---------------------------------------------------------

    func testStandaloneRefsAndSettings() {
        let s = cleanParse(
            """
            postgres db {
              table a { id int [pk]\n x int\n y int }
              table b { id int [pk]\n x int\n y int }
              ref fk_ab: a.x > b.id [delete: cascade, on update: no action, color: #888]
              ref: a.(x, y) > b.(x, y)
              ref {
                b.x - a.id
                b.y <> a.id
              }
            }
            """)
        XCTAssertEqual(s.refs.count, 4)
        let r = s.refs[0]
        XCTAssertEqual(r.name, "fk_ab")
        XCTAssertEqual(r.onDelete, "cascade")
        XCTAssertEqual(r.onUpdate, "no action")
        XCTAssertEqual(r.color, "#888")
        XCTAssertEqual(s.refs[1].from.columns.count, 2)
        // `<>` marks no foreign key.
        let b = tableOf(s, "db.b")
        XCTAssertTrue(colOf(b, "x").fk)
        XCTAssertFalse(colOf(b, "y").fk)
    }

    func testEveryOperatorCardinalityAndForeignKeySide() {
        let s = cleanParse(
            """
            postgres db {
              table a { id int [pk]\n g int [not null]\n l int [not null]\n m int [not null]\n n int [not null] }
              table b { id int [pk]\n x int [not null] }
              ref: a.g > b.id
              ref: a.l < b.x
              ref: a.m - b.id
              ref: a.n <> b.id
            }
            """)
        let card = s.refs.map { ($0.from.cardinality, $0.to.cardinality) }
        XCTAssertTrue(card[0] == (.many, .one))
        XCTAssertTrue(card[1] == (.one, .many))
        XCTAssertTrue(card[2] == (.one, .one))
        XCTAssertTrue(card[3] == (.many, .many))
        let a = tableOf(s, "db.a"), b = tableOf(s, "db.b")
        XCTAssertTrue(colOf(a, "g").fk)  // `>`: left is the child
        XCTAssertTrue(colOf(b, "x").fk)  // `<`: right is the child
        XCTAssertFalse(colOf(a, "l").fk)
        XCTAssertTrue(colOf(a, "m").fk)  // `-`: left side
        XCTAssertFalse(colOf(a, "n").fk)  // `<>`: none
        XCTAssertFalse(colOf(b, "id").fk)
    }

    func testOneToManyMarksTheRightSide() {
        let s = cleanParse("postgres db { table a { id int [pk] }\n table b { a_id int [not null] }\n ref: a.id < b.a_id }")
        XCTAssertTrue(colOf(tableOf(s, "db.b"), "a_id").fk)
        XCTAssertFalse(colOf(tableOf(s, "db.a"), "id").fk)
        XCTAssertFalse(s.refs[0].optional)
    }

    func testInlineRefsWithEveryOperator() {
        let s = cleanParse(
            """
            postgres db {
              table a { id int [pk] }
              table b {
                p int [not null, ref: > a.id]
                q int [not null, ref: < a.id]
                r int [not null, ref: - a.id]
                s int [ref: <> a.id]
              }
            }
            """)
        XCTAssertEqual(s.refs.count, 4)
        XCTAssertEqual(s.refs.map(\.kind), [.reference, .reference, .reference, .reference])
        XCTAssertTrue(s.refs[0].from.cardinality == .many && s.refs[0].to.cardinality == .one)
        XCTAssertTrue(s.refs[1].from.cardinality == .one && s.refs[1].to.cardinality == .many)
        XCTAssertTrue(s.refs[2].from.cardinality == .one && s.refs[2].to.cardinality == .one)
        XCTAssertTrue(s.refs[3].from.cardinality == .many && s.refs[3].to.cardinality == .many)
        XCTAssertEqual(s.refs[0].from.table, 1)
        XCTAssertEqual(s.refs[0].from.columns, [0])
        XCTAssertEqual(s.refs[0].to.columns, [0])
        let b = tableOf(s, "db.b")
        XCTAssertTrue(colOf(b, "p").fk)
        XCTAssertFalse(colOf(b, "q").fk)  // `<` puts the foreign key on the right side (a.id)
        XCTAssertTrue(tableOf(s, "db.a").columns[0].fk)
        XCTAssertTrue(colOf(b, "r").fk)
        XCTAssertFalse(colOf(b, "s").fk)
    }

    func testNamedRefAndBlockRefSettings() {
        let s = cleanParse(
            """
            postgres db {
              table a { id int [pk] }
              table b { a_id int }
              ref link {
                b.a_id > a.id [delete: set null, update: restrict, color: #0f0, note: 'hi']
                b.a_id > a.id [name: 'other']
              }
            }
            """)
        XCTAssertEqual(s.refs.count, 2)
        XCTAssertEqual(s.refs[0].name, "link")
        XCTAssertEqual(s.refs[0].onDelete, "set null")
        XCTAssertEqual(s.refs[0].onUpdate, "restrict")
        XCTAssertEqual(s.refs[0].color, "#0f0")
        XCTAssertEqual(s.refs[0].note, "hi")
        XCTAssertEqual(s.refs[1].name, "other")
    }

    func testRefInsideDatabaseUsesItsDatabaseAsContext() {
        let s = cleanParse(
            """
            postgres one { table users { id int [pk] }\n table t { u int } ref: t.u > users.id }
            postgres two { table users { id int [pk] }\n table t { u int } ref: t.u > users.id }
            """)
        XCTAssertEqual(s.refs.map { s.tables[$0.to.table].id }, ["one.users", "two.users"])
        XCTAssertEqual(s.refs.map { s.tables[$0.from.table].id }, ["one.t", "two.t"])
    }

    func testTopLevelRefNeedsQualifiedOrUniqueNames() {
        let s = parse(
            """
            postgres one { table users { id int [pk] }\n table t { u int } }
            postgres two { table users { id int [pk] } }
            ref: one.t.u > one.users.id
            ref: one.t.u > users.id
            """)
        XCTAssertEqual(codesOf(s), ["ambiguous"])
        XCTAssertEqual(s.refs.count, 1)
    }

    // ---- path lookup order --------------------------------------------------------------------------------

    func testPathsResolveRelativeQualifiedAndGlobal() {
        let s = cleanParse(
            """
            postgres one { table users { id int [pk] } }
            postgres two {
              table users { id int [pk] }
              table posts { a int [ref: > users.id]\n b int [ref: > one.users.id] }
            }
            mongodb three { collection logs { u int [ref: > posts.a] } }
            """)
        XCTAssertEqual(refBetween(s, "two.posts", "two.users").from.columns, [0])
        _ = refBetween(s, "two.posts", "one.users")
        _ = refBetween(s, "three.logs", "two.posts")
    }

    func testDatabaseNameWinsOverTableInCurrentDatabase() {
        // `one.users` is a table in database `two` (schema `one`), but also database `one`'s `users`.
        let s = cleanParse(
            """
            postgres one { table users { id int [pk] } }
            postgres two {
              table one.users { id int [pk] }
              table t { a int [ref: > one.users.id] }
            }
            """)
        XCTAssertEqual(tableOf(s, "two.one.users").columns.count, 1)
        XCTAssertEqual(s.refs.count, 1)
        XCTAssertEqual(s.tables[s.refs[0].to.table].id, "one.users")
    }

    func testCurrentDatabaseWinsOverOtherDatabases() {
        let s = cleanParse(
            """
            postgres one { table users { id int [pk] } }
            postgres two { table users { id int [pk] }\n table t { a int [ref: > users.id] } }
            """)
        XCTAssertEqual(s.tables[s.refs[0].to.table].id, "two.users")
    }

    func testAllDatabasesWhenUniqueAndAmbiguousOtherwise() {
        let s = parse(
            """
            postgres one { table users { id int [pk] }\n table only_here { id int [pk] } }
            postgres two { table users { id int [pk] } }
            mongodb m { collection c { a int [ref: > only_here.id]\n b int [ref: > users.id] } }
            """)
        XCTAssertEqual(codesOf(s), ["ambiguous"])
        XCTAssertEqual(s.diagnostics[0].message, "`users` matches several tables: `one.users`, `two.users`; write the database name")
        XCTAssertEqual(s.refs.count, 1)
        XCTAssertEqual(s.tables[s.refs[0].to.table].id, "one.only_here")
    }

    func testAmbiguousAndUnresolvedPaths() {
        let s = parse(
            """
            postgres one { table users { id int [pk] } }
            postgres two { table users { id int [pk] } }
            mongodb m { collection c { a int [ref: > users.id]\n b int [ref: > one.usrs.id]\n c int [ref: > one.users.idd] } }
            """)
        XCTAssertEqual(codesOf(s), ["ambiguous", "unresolved", "unresolved"])
        XCTAssertTrue(s.diagnostics[1].message.contains("did you mean `one.users`"), s.diagnostics[1].message)
        XCTAssertTrue(s.diagnostics[2].message.contains("did you mean `id`"), s.diagnostics[2].message)
        XCTAssertTrue(s.refs.isEmpty)
        XCTAssertEqual(s.tables.count, 3)
    }

    func testNoTableMessageWithoutSuggestion() {
        let s = parse("postgres db { table t { a int [ref: > zzzzzz.id] } }")
        XCTAssertEqual(codesOf(s), ["unresolved"])
        XCTAssertEqual(s.diagnostics[0].message, "no table `zzzzzz`")
    }

    func testRefToATableWithoutPrimaryKey() {
        let s = parse("postgres db { table a { x int }\n table b { y int [ref: > a] } }")
        XCTAssertEqual(codesOf(s), ["unresolved"])
        XCTAssertEqual(
            s.diagnostics[0].message, "table `db.a` has no primary key; write the column: `db.a.column`")
    }

    func testTableWithoutColumnMeansPrimaryKey() {
        let s = cleanParse(
            """
            postgres db {
              table a { id int [pk] }
              table c { x int\n y int\n indexes { (x, y) [pk] } }
              table b { a_id int [ref: > a] }
              table d { x int\n y int }
              ref: d.(x, y) > c
            }
            """)
        XCTAssertEqual(s.refs[0].to.columns, [0])
        XCTAssertEqual(s.refs[1].to.columns, [0, 1])
    }

    func testPrimaryKeyOfCompositeIndexMismatch() {
        let s = parse(
            """
            postgres db {
              table c { x int\n y int\n indexes { (x, y) [pk] } }
              table b { c_x int [ref: > c] }
            }
            """)
        XCTAssertEqual(codesOf(s), ["ref-mismatch"])
    }

    func testCompositeColumnsAndRefMismatch() {
        let s = parse("postgres db { table a { x int\n y int }\n table b { id int [pk] }\n ref: a.(x, y) > b.id }")
        XCTAssertEqual(codesOf(s), ["ref-mismatch"])
        XCTAssertEqual(s.diagnostics[0].message, "the left side has 2 column(s) and the right side 1")
        XCTAssertTrue(s.refs.isEmpty)
    }

    func testCompositeColumnsOnBothSides() {
        let s = cleanParse(
            """
            postgres db {
              table a { x int [not null]\n y int }
              table b { x int\n y int }
              ref: a.(x, y) > b.(x, y)
            }
            """)
        XCTAssertEqual(s.refs[0].from.columns, [0, 1])
        XCTAssertTrue(s.refs[0].optional)  // one nullable column makes it optional
        XCTAssertTrue(colOf(tableOf(s, "db.a"), "x").fk && colOf(tableOf(s, "db.a"), "y").fk)
    }

    func testUnknownColumnInColumnList() {
        let s = parse("postgres db { table a { x int }\n table b { id int [pk] }\n ref: a.(x, zz) > b.(id, id) }")
        XCTAssertEqual(codesOf(s), ["unresolved"])
        XCTAssertEqual(s.diagnostics[0].message, "table `db.a` has no column `zz`; did you mean `x`?")
    }

    func testStarIsNotAllowedInRefs() {
        let s = parse("postgres db { table a { x int }\n ref: a.* > a.x }")
        XCTAssertTrue(codesOf(s).contains("unresolved") || codesOf(s).contains("syntax"), renderDiags(s))
    }

    func testBothSidesFailingReportsBoth() {
        let s = parse("postgres db { table a { x int }\n ref: nope.x > nada.y }")
        XCTAssertEqual(codesOf(s), ["unresolved", "unresolved"])
    }

    func testPublicSchemaIsTheDefault() {
        let s = cleanParse(
            "postgres db { table public.users { id int [pk] }\n table t { u int [ref: > public.users.id] }\n table v { u int [ref: > db.public.users.id] } }")
        XCTAssertEqual(s.tables[0].id, "db.users")
        XCTAssertEqual(s.refs.count, 2)
    }

    func testPublicPrefixIsPostgresOnly() {
        let s = parse("mongodb m { collection users { id int [pk] }\n collection t { u int [ref: > public.users.id] } }")
        XCTAssertEqual(codesOf(s), ["unresolved"])
    }

    func testSchemaQualifiedTables() {
        let s = cleanParse(
            "postgres db { table billing.invoices { id int [pk] }\n table t { i int [ref: > billing.invoices.id] } }")
        XCTAssertEqual(s.tables[s.refs[0].to.table].id, "db.billing.invoices")
    }

    func testColumnVersusTablePreference() {
        // `a.b` is a column `b` of table `a`, not a table `a.b`, when both could be meant.
        let s = cleanParse(
            """
            postgres db {
              table a { b int [pk] }
              table c { x int [ref: > a.b] }
            }
            """)
        XCTAssertEqual(s.refs[0].to.columns, [0])
    }

    // ---- cross-database and optional ----------------------------------------------------------------------

    func testCrossDatabaseRefs() {
        let s = cleanParse(
            """
            postgres main { table users { id int [pk] } }
            mongodb app { collection orders { u int [ref: > main.users.id]\n w int [not null, ref: > app.orders.u] } }
            """)
        XCTAssertTrue(s.refs[0].crossDatabase)
        XCTAssertFalse(s.refs[1].crossDatabase)
    }

    func testOptionalRefs() {
        let s = cleanParse(
            """
            postgres db {
              table a { id int [pk] }
              table b {
                n int [ref: > a.id]
                nn int [not null, ref: > a.id]
                p int [pk, ref: > a.id]
                m int [ref: <> a.id]
              }
            }
            """)
        XCTAssertEqual(s.refs.map(\.optional), [true, false, false, false])  // `<>` has no foreign key, so never optional
    }

    // ---- embedding and lineage ----------------------------------------------------------------------------

    func testMongoNestedInlineDocuments() {
        let s = cleanParse(
            """
            mongodb m { collection c {
              _id ObjectId [pk]
              shipping { geo { lat Double, lng Double } }
              history object[] { at Date }
              indexes { (shipping, _id) }
            } }
            """)
        XCTAssertEqual(s.tables.map(\.id), ["m.c", "m.c.shipping", "m.c.shipping.geo", "m.c.history"])
        XCTAssertEqual(s.tables[2].columns.count, 2)
        XCTAssertEqual(s.refs.filter { $0.kind == .embedding }.count, 3)
        XCTAssertEqual(refBetween(s, "m.c", "m.c.history").to.cardinality, .many)
    }

    func testEmbeddingRefsAreAppendedAfterReferences() {
        let s = cleanParse(
            """
            mongodb m {
              embed Money { amount Decimal128 }
              collection users { _id ObjectId [pk] }
              collection c { _id ObjectId [pk]\n u ObjectId [ref: > users]\n price Money\n prices Money[] [not null] }
            }
            """)
        XCTAssertEqual(s.refs.map(\.kind), [.reference, .embedding, .embedding])
        XCTAssertTrue(s.refs[1].optional)
        XCTAssertEqual(s.refs[1].to.cardinality, .one)
        XCTAssertEqual(s.refs[1].to.columns, [])
        XCTAssertEqual(s.refs[2].to.cardinality, .many)
        XCTAssertFalse(s.refs[2].optional)
        XCTAssertFalse(s.refs[1].crossDatabase)
    }

    func testEmbedByFullIdFromAnotherDatabase() {
        let s = cleanParse(
            """
            mongodb a { embed Money { amount Decimal128 } }
            mongodb b { collection c { price a.Money } }
            """)
        XCTAssertEqual(s.tables[1].columns[0].embed, 0)
        XCTAssertEqual(s.refs.count, 1)
        // Embedding does not count as crossing databases.
        XCTAssertFalse(s.refs[0].crossDatabase)
    }

    func testEmbedTypeOutsideMongoIsNotLinked() {
        let s = parse("postgres db { table t { a Moneyy } }")
        XCTAssertNil(s.tables[0].columns[0].embed)
        XCTAssertEqual(codesOf(s), ["unknown-type"])
    }

    func testEnumTypes() {
        let s = cleanParse(
            """
            postgres one { enum status { a, b }\n table t { s status\n u two.kind\n w one.status } }
            postgres two { enum kind { x } }
            """)
        let t = tableOf(s, "one.t")
        XCTAssertEqual(colOf(t, "s").enumType, 0)
        XCTAssertEqual(colOf(t, "u").enumType, 1)
        XCTAssertEqual(colOf(t, "w").enumType, 0)
    }

    func testEnumTypeNotLinkedWithArgumentsOrSpaces() {
        let s = parse("postgres db { enum e { a }\n table t { x e(5)\n y double precision } }")
        XCTAssertNil(tableOf(s, "db.t").columns[0].enumType)
        XCTAssertNil(tableOf(s, "db.t").columns[1].enumType)
    }

    func testMaterializedViewLineageWithSeveralSources() {
        let s = cleanParse(
            """
            clickhouse ch {
              table a [engine: Memory] { x UInt8 }
              table b [engine: Memory] { x UInt8 }
              table c [engine: Memory] { x UInt8 }
              materialized view mv [from: (a, b), to: c]
            }
            """)
        let lineage = s.refs.filter { $0.kind == .lineage }
        XCTAssertEqual(lineage.count, 3)
        XCTAssertEqual(lineage.map { "\(s.tables[$0.from.table].name)>\(s.tables[$0.to.table].name)" }, ["a>mv", "b>mv", "mv>c"])
        XCTAssertTrue(lineage.allSatisfy { $0.from.columns.isEmpty && $0.to.columns.isEmpty && !$0.optional })
    }

    func testLineageAcrossDatabasesAndUnresolvedSource() {
        let s = parse(
            """
            postgres pg { table src { id int [pk] } }
            clickhouse ch { view v [from: pg.src]\n view w [from: missing] }
            """)
        XCTAssertEqual(codesOf(s), ["unresolved"])
        XCTAssertEqual(s.refs.count, 1)
        XCTAssertTrue(s.refs[0].crossDatabase)
        XCTAssertEqual(s.refs[0].kind, .lineage)
    }

    // ---- groups and diagrams ------------------------------------------------------------------------------

    func testGroupMembersWildcards() {
        let s = cleanParse(
            """
            postgres a { table x { id int }\n table y { id int } }
            postgres b { table z { id int } }
            group all { * }
            group just_a { a.* }
            diagram d { b.z, a.x, b.z }
            """)
        XCTAssertEqual(s.groups[0].tables.count, 3)
        XCTAssertEqual(s.groups[1].tables, [0, 1])
        XCTAssertEqual(s.diagrams[0].tables, [2, 0])
    }

    func testGroupWithUnknownMember() {
        let s = parse("postgres a { table x { id int } }\ngroup g { a.y, nope.* }")
        XCTAssertEqual(codesOf(s), ["unresolved", "unresolved"])
        XCTAssertEqual(s.diagnostics[1].message, "no database `nope`")
    }

    func testGroupInsideDatabaseUsesItAsContext() {
        let s = cleanParse(
            """
            postgres a { table x { id int }\n group g { x } }
            postgres b { table x { id int }\n group h { x } }
            """)
        XCTAssertEqual(s.groups[0].tables, [0])
        XCTAssertEqual(s.groups[1].tables, [1])
    }

    func testGroupMembersAreOrderedAndDeduped() {
        let s = cleanParse(
            """
            postgres a { table x { id int }\n table y { id int } }
            group g { a.y, *, a.x }
            """)
        XCTAssertEqual(s.groups[0].tables, [1, 0])
    }

    func testEmbedsFollowTheirParentsIntoGroups() {
        let s = cleanParse(
            """
            mongodb m {
              embed Money { amount Decimal128\n inner Inner }
              embed Inner { x Int\n again Money }
              collection c { _id ObjectId [pk]\n price Money }
              collection c2 { _id ObjectId [pk]\n back Money }
            }
            group g { m.c }
            diagram d { m.c2, m.c }
            """)
        XCTAssertEqual(s.groups[0].tables.map { s.tables[$0].id }, ["m.c", "m.Money", "m.Inner"])
        XCTAssertEqual(s.diagrams[0].tables.map { s.tables[$0].id }, ["m.c2", "m.c", "m.Money", "m.Inner"])
    }

    func testGroupMemberPathWithColumnsIsRejected() {
        let s = parse("postgres a { table x { id int } }\ngroup g { a.(x, y) }")
        XCTAssertFalse(codesOf(s).isEmpty)
    }

    // ---- helpers ------------------------------------------------------------------------------------------

    func testEditDistanceAndSuggest() {
        XCTAssertEqual(distance("users", "user"), 1)
        XCTAssertEqual(distance("customer_id", "custmer_id"), 1)
        XCTAssertEqual(distance("", "ab"), 2)
        XCTAssertEqual(distance("abc", "abcdef"), 3)
        XCTAssertEqual(suggest("Users", ["users", "orders"]), "users")
        XCTAssertNil(suggest("xyz", ["users"]))
        XCTAssertEqual(suggest("usrs", ["users", "usrs2"]), "users")
    }

    func testLargeSchemaResolvesQuickly() {
        var src = "postgres db {\n"
        let n = 2200
        for i in 0..<n {
            src += "  table t\(i) { id int [pk]\n p int [ref: > t\((i + 1) % n).id] }\n"
        }
        src += "}\ngroup g { * }\n"
        let t0 = Date()
        let s = parse(src)
        XCTAssertTrue(s.diagnostics.isEmpty)
        XCTAssertEqual(s.refs.count, n)
        XCTAssertEqual(s.groups[0].tables.count, n)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 10)
    }
}
