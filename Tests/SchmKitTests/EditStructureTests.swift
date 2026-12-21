import XCTest

@testable import SchmKit

final class EditStructureTests: XCTestCase {
    private func apply(_ edit: SchemaEdit, _ src: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        do {
            let r = try applyEdit(edit, to: src)
            XCTAssertEqual(renderDiags(parse(r.source)), "", file: file, line: line)
            return r.source
        } catch {
            XCTFail("\(error)", file: file, line: line)
            return ""
        }
    }

    private func expectRefused(_ edit: SchemaEdit, in src: String, _ part: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try applyEdit(edit, to: src), file: file, line: line) { error in
            let message = (error as? EditError)?.message ?? ""
            XCTAssertTrue(message.contains(part), "`\(message)` does not mention `\(part)`", file: file, line: line)
        }
    }

    private func one(_ table: String, _ column: String) -> RefSpec.End { RefSpec.End(table: table, columns: [column]) }

    private let shop = """
        postgres main {
          // people who buy
          table users {
            id bigint [pk] // key
            email text [not null]
            boss_id bigint [ref: > users.id, note: 'the boss']
            indexes {
              (email, id)
              boss_id
            }
          }

          table orders {
            id bigint [pk]
            user_id bigint [ref: > users.id]
          }

          ref placed {
            orders.id > users.id
          }
        }

        group g { main.users, main.orders }
        diagram d {
          main.users,
          main.orders
        }

        """

    private let app = """
        mongodb app {
          collection orders {
            _id ObjectId [pk]
            shipping {
              _id ObjectId
              city String
            }
            address Address
          }
          embed Address { city String, zip String }
          collection cities { _id ObjectId [pk], name String [ref: > orders.shipping.city] }
        }

        """

    // ---- _id ----------------------------------------------------------------------------------------------

    func testTheIdOfACollectionIsFixed() {
        expectRefused(.renameColumn(table: "app.orders", column: "_id", to: "id"), in: app, "_id")
        expectRefused(.changeType(table: "app.orders", column: "_id", to: "String"), in: app, "_id")
        expectRefused(.removeColumn(table: "app.orders", column: "_id"), in: app, "_id")
        expectRefused(.renameColumn(table: "app.orders", column: "address", to: "_id"), in: app, "_id")
        XCTAssertNoThrow(try applyEdit(.removeColumn(table: "app.orders.shipping", column: "_id"), to: app))
    }

    /// Drawn either way, the key is the "one" side.
    func testConnectingColumns() {
        let s = parse(shop)
        let end = { (t: String, c: String) in RefSpec.End(table: t, columns: [c]) }
        let user = end("main.users", "id"), boss = end("main.users", "boss_id"), order = end("main.orders", "user_id"), key = end("main.orders", "id")
        XCTAssertEqual(s.refSpec(connecting: order, with: user), RefSpec(from: order, op: .gt, to: user))
        XCTAssertEqual(s.refSpec(connecting: user, with: order), RefSpec(from: order, op: .gt, to: user))
        XCTAssertEqual(s.refSpec(connecting: key, with: user), RefSpec(from: key, op: .minus, to: user))
        XCTAssertEqual(s.refSpec(connecting: boss, with: order), RefSpec(from: boss, op: .gt, to: order))
    }

    // ---- documents in fields --------------------------------------------------------------------------------

    private let people = """
        mongodb m {
          collection people {
            _id ObjectId [pk]
            meta Object
            tags object[] [not null, note: 'n'] // kept
            name String [ref: > people._id]
          }
        }

        """

    func testAFieldOfTypeObjectIsADocument() throws {
        for (type, text) in [("Object", "home {}"), (" object ", "home {}"), ("Object[]", "home object[] {}")] {
            let r = try applyEdit(.addColumn(table: "m.people", name: "home", type: type), to: people)
            let line = "    name String [ref: > people._id]\n"
            XCTAssertEqual(r.source, people.replacingOccurrences(of: line, with: line + "    \(text)\n"))
            XCTAssertEqual(r.newTable, "m.people.home")
            XCTAssertEqual(r.renamedTables, [:])
            let filled = apply(.addColumn(table: "m.people.home", name: "city", type: "String"), r.source)
            XCTAssertEqual(filled, people.replacingOccurrences(of: line, with: line + "    \(text.dropLast(1))\n      city String\n    }\n"))
            let nested = apply(.addColumn(table: "m.people.home", name: "geo", type: "Object"), filled)
            XCTAssertEqual(tableOf(parse(nested), "m.people.home").columns.map(\.name), ["city", "geo"])
            XCTAssertNotNil(parse(nested).table("m.people.home.geo"))
        }
    }

    func testChangingATypeToObjectMakesADocument() throws {
        func change(_ column: String, _ type: String) throws -> EditResult {
            try applyEdit(.changeType(table: "m.people", column: column, to: type), to: people)
        }
        let meta = try change("meta", "Object")
        XCTAssertEqual(meta.source, people.replacingOccurrences(of: "meta Object", with: "meta {}"))
        XCTAssertEqual(meta.newTable, "m.people.meta")
        XCTAssertEqual(meta.renamedTables, [:])
        XCTAssertEqual(try change("meta", "Object[]").source, people.replacingOccurrences(of: "meta Object", with: "meta object[] {}"))
        XCTAssertEqual(try change("tags", "object[]").source, people.replacingOccurrences(of: "note: 'n']", with: "note: 'n'] {}"))
        XCTAssertEqual(try change("name", "Object").source, people.replacingOccurrences(of: "name String [ref: > people._id]", with: "name [ref: > people._id] {}"))
    }

    func testObjectIsOnlyADocumentInMongoDB() throws {
        let src = "clickhouse c { table t { x Object } }"
        XCTAssertNil(try? applyEdit(.addColumn(table: "c.t", name: "y", type: "Object"), to: src).newTable)
        let shipping = apply(.changeType(table: "app.orders", column: "shipping", to: "String"), app)
        XCTAssertFalse(shipping.contains("shipping {"), shipping)
        XCTAssertFalse(shipping.contains("orders.shipping.city"), shipping)
        XCTAssertEqual(apply(.changeType(table: "app.orders", column: "address", to: "Object"), app), app.replacingOccurrences(of: "address Address", with: "address {}"))
        expectRefused(.addColumn(table: "m.people", name: "name", type: "Object"), in: people, "already")
    }

    func testADocumentBecomesAnArrayAndBack() throws {
        let many = apply(.changeType(table: "app.orders", column: "shipping", to: "Object[]"), app)
        XCTAssertEqual(many, app.replacingOccurrences(of: "shipping {", with: "shipping object[] {"))
        XCTAssertEqual(apply(.changeType(table: "app.orders", column: "shipping", to: "Object"), many), app)
        XCTAssertEqual(try applyEdit(.changeType(table: "app.orders", column: "shipping", to: "Object"), to: app).edits, [])
    }

    func testElementTypes() {
        for (text, engine, name) in [("String[]", Engine.mongoDb, "String"), ("varchar(50)[]", .postgres, "varchar(50)"), ("Array(Nullable(Int8))", .clickHouse, "Nullable(Int8)")] {
            XCTAssertEqual(ElementType(text, engine: engine), ElementType(name: name, isArray: true))
            XCTAssertEqual(ElementType(name: name, isArray: true).text(engine: engine), text)
            XCTAssertEqual(ElementType(name: name, isArray: false).text(engine: engine), name)
        }
        XCTAssertEqual(apply(.changeType(table: "m.people", column: "name", to: "String[]"), people), people.replacingOccurrences(of: "name String", with: "name String[]"))
    }

    func testAMissingIdIsAddedFirst() {
        XCTAssertEqual(
            apply(.addColumn(table: "m.a", name: "_id", type: "ObjectId"), "mongodb m {\n  collection a {\n    x String\n  }\n}\n"),
            "mongodb m {\n  collection a {\n    _id ObjectId [pk]\n    x String\n  }\n}\n")
        XCTAssertEqual(
            apply(.addColumn(table: "m.a", name: "_id", type: "ObjectId"), "mongodb m {\n  collection a { x String }\n}\n"),
            "mongodb m {\n  collection a { _id ObjectId [pk], x String }\n}\n")
    }

    // ---- tables -------------------------------------------------------------------------------------------

    func testAddTable() throws {
        let r = try applyEdit(.addTable(database: "main", name: "tags"), to: shop)
        XCTAssertEqual(r.newTable, "main.tags")
        XCTAssertEqual(r.source, shop.replacingOccurrences(
            of: "    orders.id > users.id\n  }\n", with: "    orders.id > users.id\n  }\n\n  table tags {\n    id bigint [pk]\n  }\n"))
        XCTAssertTrue(apply(.addTable(database: "app", name: "tags"), app).contains("\n\n  collection tags {\n    _id ObjectId [pk]\n  }\n}"))
        XCTAssertEqual(
            apply(.addTable(database: "c", name: "my_events"), "clickhouse c {}"),
            "clickhouse c {\n  table my_events [engine: MergeTree, order_by: `id`] {\n    id UInt64\n  }\n}")
        XCTAssertEqual(
            apply(.addTable(database: "p", name: "billing.invoices"), "postgres p { table a { x int } }"),
            "postgres p { table a { x int }\n\n  table billing.invoices {\n    id bigint [pk]\n  }\n}")
    }

    func testAddTableRefusesBadNames() {
        expectRefused(.addTable(database: "main", name: "users"), in: shop, "already")
        expectRefused(.addTable(database: "main", name: " "), in: shop, "empty")
        expectRefused(.addTable(database: "main", name: "a.b.c"), in: shop, "`.`")
        expectRefused(.addTable(database: "nope", name: "x"), in: shop, "nope")
    }

    func testTableNamesAreLatinLettersDigitsAndUnderscores() {
        for name in ["користувачі", "my table", "my-table", "1st", "a$b"] {
            let reason = name == "1st" ? "digit" : "Latin"
            expectRefused(.addTable(database: "main", name: name), in: shop, reason)
            expectRefused(.addTable(database: "app", name: name), in: app, reason)
            expectRefused(.renameTable(id: "main.orders", to: name), in: shop, reason)
            expectRefused(.renameTable(id: "app.orders", to: name), in: app, reason)
        }
        expectRefused(.addTable(database: "main", name: "billing.платежі"), in: shop, "Latin")
        expectRefused(.addTable(database: "main", name: String(repeating: "t", count: 64)), in: shop, "63")
        XCTAssertTrue(apply(.addTable(database: "main", name: "billing.order_items"), shop).contains("table billing.order_items"))
        XCTAssertTrue(apply(.addTable(database: "app", name: "orderItems"), app).contains("collection orderItems"))
        XCTAssertNil(tableNameProblem("billing.order_items", engine: .postgres))
        XCTAssertNotNil(tableNameProblem("billing.order items", engine: .postgres))
        XCTAssertNotNil(tableNameProblem("a.b", engine: .mongoDb))
    }

    /// A short path that pointed at another database keeps its meaning.
    func testAddTableQualifiesPathsItWouldTake() {
        let src = "postgres a {\n  table t { x int [ref: > users.id] }\n}\npostgres b {\n  table users { id int [pk] }\n}\n"
        XCTAssertTrue(apply(.addTable(database: "a", name: "users"), src).contains("[ref: > b.users.id]"))
    }

    func testRemoveTableTakesItsReferencesAlong() {
        XCTAssertEqual(apply(.removeTables(["main.orders"]), shop), """
            postgres main {
              // people who buy
              table users {
                id bigint [pk] // key
                email text [not null]
                boss_id bigint [ref: > users.id, note: 'the boss']
                indexes {
                  (email, id)
                  boss_id
                }
              }
            }

            group g { main.users }
            diagram d {
              main.users
            }

            """)
        XCTAssertEqual(apply(.removeTables(["main.users"]), shop), """
            postgres main {
              // people who buy

              table orders {
                id bigint [pk]
                user_id bigint
              }
            }

            group g { main.orders }
            diagram d {
              main.orders
            }

            """)
    }

    func testRemoveSeveralTables() {
        let s = parse(apply(.removeTables(["main.users", "main.orders"]), shop))
        XCTAssertEqual(s.tables.count, 0)
        XCTAssertEqual(s.refs.count, 0)
        XCTAssertEqual(s.groups.map(\.name), ["g"])
    }

    /// The app moves saved positions by these ids: a table that only moved up in the file isn't renamed.
    func testAddAndRemoveRenameNothing() throws {
        let edits: [(SchemaEdit, String)] = [
            (.removeTables(["main.users"]), shop), (.removeTables(["app.orders"]), app), (.removeTables(["app.orders.shipping"]), app),
            (.removeColumn(table: "app.orders", column: "shipping"), app), (.addTable(database: "main", name: "tags"), shop),
            (.addTable(database: "a", name: "t"), "postgres a { table b { x int } }\npostgres c { table d { x int } }"),
        ]
        for (edit, src) in edits { XCTAssertEqual(try applyEdit(edit, to: src).renamedTables, [:], "\(edit)") }
    }

    func testRemoveCollectionWithItsInlineDocuments() {
        let after = parse(apply(.removeTables(["app.orders"]), app))
        XCTAssertEqual(after.tables.map(\.id), ["app.Address", "app.cities"])
        XCTAssertEqual(after.refs.count, 0)
        XCTAssertFalse(apply(.removeTables(["app.orders.shipping"]), app).contains("shipping"))
    }

    func testTablesInUseAreNotRemoved() throws {
        expectRefused(.removeTables(["app.Address"]), in: app, "app.orders.address")
        let src = try exampleSource("analytics.schm")
        expectRefused(.removeTables(["events.daily_views"]), in: src, "daily_views_mv")
        XCTAssertNil(parse(apply(.removeTables(["events.daily_views", "events.daily_views_mv"]), src)).table("events.daily_views"))
    }

    func testSetColor() {
        let src = "postgres p {\n  table a { x int }\n  table b [note: 'n', color: #111111] { x int }\n  table c [headercolor: #abc, note: 'n']\n}\n"
        func set(_ table: String, _ color: String?) -> String { apply(.setColor(table: table, to: color), src) }
        XCTAssertEqual(set("p.a", "#3b82f6"), src.replacingOccurrences(of: "table a", with: "table a [color: #3b82f6]"))
        XCTAssertEqual(set("p.b", "#3b82f6"), src.replacingOccurrences(of: "#111111", with: "#3b82f6"))
        XCTAssertEqual(set("p.c", "#3b82f6"), src.replacingOccurrences(of: "#abc", with: "#3b82f6"))
        XCTAssertEqual(set("p.b", nil), src.replacingOccurrences(of: ", color: #111111", with: ""))
        XCTAssertEqual(set("p.c", nil), src.replacingOccurrences(of: "headercolor: #abc, ", with: ""))
        XCTAssertEqual(set("p.a", nil), src)
        XCTAssertEqual(apply(.setColor(table: "p.a", to: nil), set("p.a", "#3b82f6")), src)
        XCTAssertEqual(tableOf(parse(set("p.a", "#3b82f6")), "p.a").color, "#3b82f6")
        for bad in ["", "red", "#12", "#3b82f6] x"] { XCTAssertThrowsError(try applyEdit(.setColor(table: "p.a", to: bad), to: src), bad) }
        expectRefused(.setColor(table: "app.orders.shipping", to: "#3b82f6"), in: app, "collection")
    }

    // ---- columns ------------------------------------------------------------------------------------------

    func testAddColumn() {
        XCTAssertEqual(
            apply(.addColumn(table: "main.orders", name: "note", type: "varchar(50)"), shop),
            shop.replacingOccurrences(of: "    user_id bigint [ref: > users.id]\n", with: "    user_id bigint [ref: > users.id]\n    \"note\" varchar(50)\n"))
        XCTAssertEqual(
            apply(.addColumn(table: "main.users", name: "age", type: "int"), shop),
            shop.replacingOccurrences(of: "note: 'the boss']\n", with: "note: 'the boss']\n    age int\n"))
        XCTAssertTrue(apply(.addColumn(table: "app.Address", name: "street", type: "String"), app).contains("{ city String, zip String, street String }"))
        XCTAssertTrue(apply(.addColumn(table: "app.orders.shipping", name: "zip", type: "String"), app).contains("      city String\n      zip String\n    }\n"))
        XCTAssertEqual(apply(.addColumn(table: "p.a", name: "x", type: "int"), "postgres p {\n  table a {}\n}\n"), "postgres p {\n  table a {\n    x int\n  }\n}\n")
        XCTAssertEqual(apply(.addColumn(table: "p.a", name: "x", type: "int"), "postgres p {\n  table a\n}\n"), "postgres p {\n  table a {\n    x int\n  }\n}\n")
        XCTAssertEqual(apply(.addColumn(table: "p.a", name: "y", type: "int"), "postgres p {\r\n\ttable a {\r\n\t\tx int // c\r\n\t}\r\n}\r\n"), "postgres p {\r\n\ttable a {\r\n\t\tx int // c\r\n\t\ty int\r\n\t}\r\n}\r\n")
    }

    func testAddColumnRefusesBadInput() {
        expectRefused(.addColumn(table: "main.users", name: "email", type: "text"), in: shop, "already")
        expectRefused(.addColumn(table: "main.users", name: "", type: "text"), in: shop, "empty")
        expectRefused(.addColumn(table: "main.users", name: "x", type: ""), in: shop, "empty")
        expectRefused(.addColumn(table: "main.users", name: "x", type: "txet"), in: shop, "unknown")
        for type in ["int [pk]", "int\ny int", "int, y int", "int }", "int // c"] {
            XCTAssertThrowsError(try applyEdit(.addColumn(table: "main.users", name: "x", type: type), to: shop), type)
        }
    }

    func testRemoveColumnTakesRefsAndIndexesAlong() {
        XCTAssertEqual(
            apply(.removeColumn(table: "main.users", column: "email"), shop),
            shop.replacingOccurrences(of: "    email text [not null]\n", with: "").replacingOccurrences(of: "      (email, id)\n", with: ""))
        let s = parse(apply(.removeColumn(table: "main.users", column: "id"), shop))
        XCTAssertEqual(s.refs.count, 0)
        XCTAssertEqual(tableOf(s, "main.users").indexes.count, 1)
        XCTAssertEqual(colOf(tableOf(s, "main.users"), "boss_id").note, "the boss")
        XCTAssertTrue(apply(.removeColumn(table: "app.Address", column: "zip"), app).contains("{ city String }"))
        XCTAssertTrue(apply(.removeColumn(table: "app.Address", column: "city"), app).contains("{ zip String }"))
    }

    func testRemovingEveryIndexRemovesTheBlock() {
        let src = "postgres p {\n  table a {\n    x int\n    y int\n    indexes { x }\n  }\n}\n"
        XCTAssertEqual(apply(.removeColumn(table: "p.a", column: "x"), src), "postgres p {\n  table a {\n    y int\n  }\n}\n")
    }

    /// `> users` means the primary key, so it goes with it.
    func testRemovePrimaryKeyRemovesRefsToTheBareTable() {
        let src = "postgres p {\n  table a { id int [pk], x int }\n  table b { a_id int [ref: > a] }\n}\n"
        XCTAssertEqual(parse(apply(.removeColumn(table: "p.a", column: "id"), src)).refs.count, 0)
    }

    // ---- relationships ------------------------------------------------------------------------------------

    func testAddRef() {
        XCTAssertEqual(
            apply(.addRef(RefSpec(from: one("main.orders", "id"), op: .minus, to: one("main.users", "boss_id"))), shop),
            shop.replacingOccurrences(of: "  table orders {\n    id bigint [pk]", with: "  table orders {\n    id bigint [pk, ref: - users.boss_id]"))
        XCTAssertTrue(
            apply(.addRef(RefSpec(from: one("app.orders.shipping", "city"), op: .gt, to: one("app.cities", "_id"))), app)
                .contains("city String [ref: > cities._id]"))
        let two = "postgres a {\n  table t { x int }\n}\nmongodb b {\n  collection \"u-v\" { _id ObjectId [pk] }\n}\n"
        XCTAssertTrue(
            apply(.addRef(RefSpec(from: one("a.t", "x"), op: .ltGt, to: one("b.u-v", "_id"))), two).contains("x int [ref: <> b.\"u-v\"._id]"))
    }

    func testAddRefRefusesBadEnds() {
        let spec = RefSpec(from: one("main.orders", "user_id"), op: .gt, to: one("main.users", "id"))
        expectRefused(.addRef(spec), in: shop, "already")
        expectRefused(.addRef(RefSpec(from: spec.to, op: .lt, to: spec.from)), in: shop, "already")
        expectRefused(.addRef(RefSpec(from: spec.from, op: .gt, to: one("main.users", "nope"))), in: shop, "nope")
        expectRefused(.addRef(RefSpec(from: spec.from, op: .gt, to: one("main.nope", "id"))), in: shop, "main.nope")
        expectRefused(.addRef(RefSpec(from: spec.from, op: .gt, to: spec.from)), in: shop, "itself")
    }

    private func refIndex(_ src: String, _ from: String, _ to: String) -> Int {
        let s = parse(src)
        func name(_ e: Endpoint) -> String { e.columns.first.map { s.columnId(table: e.table, column: $0) } ?? s.tables[e.table].id }
        return s.refs.firstIndex { name($0.from) == from && name($0.to) == to } ?? -1
    }

    func testChangeInlineRef() {
        let i = refIndex(shop, "main.orders.user_id", "main.users.id")
        let from = one("main.orders", "user_id")
        XCTAssertEqual(
            apply(.changeRef(i, to: RefSpec(from: from, op: .minus, to: one("main.users", "boss_id"))), shop),
            shop.replacingOccurrences(of: "user_id bigint [ref: > users.id]", with: "user_id bigint [ref: - users.boss_id]"))
        XCTAssertEqual(
            apply(.changeRef(i, to: RefSpec(from: one("main.users", "email"), op: .gt, to: one("main.users", "id"))), shop),
            shop.replacingOccurrences(of: "user_id bigint [ref: > users.id]", with: "user_id bigint")
                .replacingOccurrences(of: "email text [not null]", with: "email text [not null, ref: > users.id]"))
        XCTAssertEqual(try applyEdit(.changeRef(i, to: RefSpec(from: from, op: .gt, to: one("main.users", "id"))), to: shop).edits, [])
    }

    func testChangeRefStatementKeepsItsSettings() {
        let src = "postgres p {\n  table a { id int [pk], x int }\n  table b { y int, z int }\n}\nref r: p.b.y > p.a.id [delete: cascade] // why\n"
        let i = refIndex(src, "p.b.y", "p.a.id")
        XCTAssertEqual(
            apply(.changeRef(i, to: RefSpec(from: one("p.b", "z"), op: .ltGt, to: one("p.a", "x"))), src),
            src.replacingOccurrences(of: "p.b.y > p.a.id", with: "p.b.z <> p.a.x"))
    }

    func testCompositeRefCanChangeItsKind() {
        let src = "postgres p {\n  table a { x int, y int }\n  table b { x int, y int }\n  ref: b.(x, y) > a.(x, y)\n}\n"
        let spec = RefSpec(from: .init(table: "p.b", columns: ["x", "y"]), op: .minus, to: .init(table: "p.a", columns: ["x", "y"]))
        XCTAssertEqual(apply(.changeRef(0, to: spec), src), src.replacingOccurrences(of: ") > a", with: ") - a"))
    }

    func testRemoveRef() {
        XCTAssertEqual(
            apply(.removeRef(refIndex(shop, "main.users.boss_id", "main.users.id")), shop),
            shop.replacingOccurrences(of: "[ref: > users.id, note", with: "[note"))
        XCTAssertEqual(
            apply(.removeRef(refIndex(shop, "main.orders.id", "main.users.id")), shop),
            shop.replacingOccurrences(of: "\n  ref placed {\n    orders.id > users.id\n  }\n", with: ""))
    }

    func testOnlyReferencesCanBeChanged() {
        let i = refIndex(app, "app.orders.address", "app.Address")
        expectRefused(.removeRef(i), in: app, "field")
        expectRefused(.removeRef(99), in: app, "no relationship")
    }

    // ---- everything ---------------------------------------------------------------------------------------

    /// Removing any table, column or relationship of the examples leaves a clean file with everything else in place.
    func testEverythingInTheExamplesCanBeRemoved() throws {
        for name in ["shop-postgres.schm", "shop-mongo.schm", "analytics.schm"] {
            let src = try exampleSource(name)
            let before = cleanParse(src)
            var removed = 0
            for t in before.tables {
                if let r = try? applyEdit(.removeTables([t.id]), to: src) {
                    removed += 1
                    let after = cleanParse(r.source)
                    XCTAssertEqual(after.tables.map(\.id), before.tables.map(\.id).filter { $0 != t.id && !$0.hasPrefix(t.id + ".") }, t.id)
                }
                for c in t.columns where !before.isFixed(c, in: t) {
                    let after = cleanParse(try applyEdit(.removeColumn(table: t.id, column: c.name), to: src).source)
                    XCTAssertEqual(tableOf(after, t.id).columns.map(\.name), t.columns.map(\.name).filter { $0 != c.name }, "\(t.id).\(c.name)")
                }
                let added = try applyEdit(.addColumn(table: t.id, name: "new_x", type: before.typeChoices(forTable: t.id).last!), to: src).source
                XCTAssertEqual(tableOf(cleanParse(added), t.id).columns.map(\.name), t.columns.map(\.name) + ["new_x"], t.id)
                XCTAssertEqual(try applyEdit(.removeColumn(table: t.id, column: "new_x"), to: added).source, src, t.id)
            }
            XCTAssertGreaterThan(removed, before.tables.count / 2, name)
            for i in before.refs.indices where before.refs[i].kind == .reference {
                XCTAssertEqual(cleanParse(try applyEdit(.removeRef(i), to: src).source).refs.count, before.refs.count - 1)
            }
        }
    }
}
