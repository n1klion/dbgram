import XCTest

@testable import SchmKit

final class EditTests: XCTestCase {
    /// Applies an edit and compares the result with `src` after the given replacements (line number, old, new),
    /// so anything else that changed fails the test.
    @discardableResult
    private func expect(
        _ edit: SchemaEdit, in src: String, changes: [(line: Int, old: String, new: String)],
        file: StaticString = #filePath, line: UInt = #line
    ) -> EditResult? {
        var lines = src.components(separatedBy: "\n")
        for c in changes {
            let changed = lines[c.line - 1].replacingOccurrences(of: c.old, with: c.new)
            XCTAssertNotEqual(changed, lines[c.line - 1], "line \(c.line) has no `\(c.old)`", file: file, line: line)
            lines[c.line - 1] = changed
        }
        do {
            let r = try applyEdit(edit, to: src)
            XCTAssertEqual(r.source, lines.joined(separator: "\n"), file: file, line: line)
            XCTAssertEqual(renderDiags(parse(r.source)), renderDiags(parse(src)), file: file, line: line)
            return r
        } catch {
            XCTFail("\(error)", file: file, line: line)
            return nil
        }
    }

    private func expectRefused(_ edit: SchemaEdit, in src: String, _ part: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try applyEdit(edit, to: src), file: file, line: line) { error in
            let message = (error as? EditError)?.message ?? ""
            XCTAssertTrue(message.contains(part), "`\(message)` does not mention `\(part)`", file: file, line: line)
        }
    }

    private let shop = """
        // users is the main table
        postgres main {
          table users {   // keep   this
            id bigserial [pk]
            email text
            boss_id bigint [ref: > users.id, note: 'users.id']
            indexes {
              (email, id desc) [name: 'email']
            }
          }
          table billing.invoices {
            id bigserial [pk]
            user_id bigint [ref: > public.users]
          }
          view v [from: (users, billing.invoices)] {
            as: 'select id from users'
          }
          ref: billing.invoices.(user_id, id) > users.(id, boss_id)
        }
        ref r: main.billing.invoices.user_id > main.users.id
        group g { users, main.billing.invoices }
        diagram "users" { main.users, main.* }

        """

    // ---- tables -------------------------------------------------------------------------------------------

    func testRenameTableUpdatesEveryReferenceAndNothingElse() {
        let r = expect(.renameTable(id: "main.users", to: "people"), in: shop, changes: [
            (3, "users", "people"), (6, "> users.id", "> people.id"), (13, "users", "people"), (15, "users", "people"),
            (18, "users", "people"), (20, "main.users", "main.people"), (21, "users", "people"), (22, "main.users", "main.people"),
        ])
        XCTAssertEqual(r?.renamedTables, ["main.users": "main.people"])
        XCTAssertEqual(r?.edits.count, 8)
    }

    func testRenameTableKeepsItsSchema() {
        let r = expect(.renameTable(id: "main.billing.invoices", to: "bills"), in: shop, changes: [
            (11, "invoices", "bills"), (15, "invoices", "bills"), (18, "invoices", "bills"), (20, "invoices", "bills"), (21, "invoices", "bills"),
        ])
        XCTAssertEqual(r?.renamedTables, ["main.billing.invoices": "main.billing.bills"])
    }

    func testRenameQuotesOnlyWhenNeeded() {
        let src = "postgres m {\n  table \"order items\" { id int [pk] }\n  table b { a int [ref: > \"order items\".id] }\n}\n"
        expect(.renameTable(id: "m.order items", to: "lines"), in: src, changes: [(2, "\"order items\"", "lines"), (3, "\"order items\"", "lines")])
        for name in ["my b", "2024", "заявки"] { expectRefused(.renameTable(id: "m.b", to: name), in: src, name == "2024" ? "digit" : "Latin") }
    }

    func testPathsQuotedDifferentlyFromTheNameFollowARename() {
        let src = "mongodb m {\n  collection \"a.b\" { _id ObjectId [pk] }\n  collection c { x ObjectId [ref: > a.b] }\n  group g { m.\"a.b\" }\n}\n"
        expect(.renameTable(id: "m.a.b", to: "d"), in: src, changes: [(2, "\"a.b\"", "d"), (3, "a.b", "d"), (4, "\"a.b\"", "d")])
    }

    func testRenameCollectionUpdatesPathsThroughItsInlineDocuments() {
        let src = """
            mongodb app {
              collection orders {
                _id ObjectId [pk]
                shipping {
                  geo { lat Double }
                }
              }
              collection x { a Double [ref: > orders.shipping.geo.lat] }
              diagram d { orders.shipping, app.orders }
            }
            """
        let r = expect(.renameTable(id: "app.orders", to: "sales"), in: src, changes: [(2, "orders", "sales"), (8, "orders", "sales"), (9, "orders", "sales")])
        XCTAssertEqual(r?.renamedTables, [
            "app.orders": "app.sales", "app.orders.shipping": "app.sales.shipping", "app.orders.shipping.geo": "app.sales.shipping.geo",
        ])
    }

    func testRenameEmbedUpdatesFieldTypes() {
        let src = "mongodb app {\n  collection c {\n    a Address[] [not null]\n    b app.Address\n    c String\n  }\n  embed Address { city String }\n}\n"
        expect(.renameTable(id: "app.Address", to: "Place"), in: src, changes: [(3, "Address", "Place"), (4, "Address", "Place"), (7, "Address", "Place")])
        expectRefused(.renameTable(id: "app.Address", to: "my place"), in: src, "letters, digits")
        expectRefused(.renameTable(id: "app.Address", to: "string"), in: src, "type")
    }

    func testRenameInlineEmbedRenamesItsField() {
        let src = "mongodb app {\n  collection c {\n    ship { city String }\n  }\n}\n"
        let r = expect(.renameTable(id: "app.c.ship", to: "address"), in: src, changes: [(3, "ship", "address")])
        XCTAssertEqual(r?.renamedTables, ["app.c.ship": "app.c.address"])
    }

    /// A short name that would point at another table after the rename gets its database.
    func testRenameQualifiesPathsThatWouldChangeMeaning() {
        let src = """
            postgres a {
              table users { id int [pk] }
              table posts { order_id int [ref: > orders.id] }
            }
            postgres b {
              table orders { id int [pk] }
              table people { id int [pk] }
            }
            group g { users }
            """
        expect(.renameTable(id: "a.users", to: "orders"), in: src, changes: [(2, "users", "orders"), (3, "> orders", "> b.orders"), (9, "users", "a.orders")])
        expect(.renameTable(id: "b.people", to: "users"), in: src, changes: [(7, "people", "users"), (9, "users", "a.users")])
    }

    func testLineageTargetFollowsARename() throws {
        let src = try exampleSource("analytics.schm")
        let r = try applyEdit(.renameTable(id: "events.daily_views", to: "views_by_day"), to: src)
        let s = cleanParse(r.source)
        XCTAssertEqual(refBetween(s, "events.daily_views_mv", "events.views_by_day").kind, .lineage)
        XCTAssertEqual(r.edits.count, 2)
    }

    // ---- columns ------------------------------------------------------------------------------------------

    func testRenameColumnUpdatesRefsAndIndexes() {
        expect(.renameColumn(table: "main.users", column: "id", to: "uid"), in: shop, changes: [
            (4, "id bigserial", "uid bigserial"), (6, "> users.id", "> users.uid"), (8, "id desc", "uid desc"), (18, "(id, boss_id)", "(uid, boss_id)"),
            (20, "users.id", "users.uid"),
        ])
        expect(.renameColumn(table: "main.users", column: "email", to: "mail"), in: shop, changes: [(5, "email", "mail"), (8, "(email", "(mail")])
        expect(.renameColumn(table: "main.billing.invoices", column: "user_id", to: "owner"), in: shop, changes: [(13, "user_id", "owner"), (18, "user_id", "owner"), (20, "user_id", "owner")])
    }

    func testRenameFieldWithInlineDocument() {
        let src = "mongodb app {\n  collection c {\n    ship { zip String }\n  }\n  collection d { z String [ref: > c.ship.zip] }\n}\n"
        let r = expect(.renameColumn(table: "app.c", column: "ship", to: "address"), in: src, changes: [(3, "ship", "address"), (5, "ship", "address")])
        XCTAssertEqual(r?.renamedTables, ["app.c.ship": "app.c.address"])
    }

    func testColumnNamesThatStartAStatementAreQuoted() {
        let src = "postgres m {\n  table t { a int }\n}\n"
        for name in ["note", "indexes", "as", "ref"] {
            expect(.renameColumn(table: "m.t", column: "a", to: name), in: src, changes: [(2, "a int", "\"\(name)\" int")])
        }
    }

    // ---- types --------------------------------------------------------------------------------------------

    func testChangeTypePerEngine() throws {
        let src = try exampleSource("analytics.schm")
        func change(_ table: String, _ column: String, _ type: String) throws -> TypeExpr {
            let r = try applyEdit(.changeType(table: table, column: column, to: type), to: src)
            XCTAssertEqual(r.edits.count, 1)
            XCTAssertEqual(r.renamedTables, [:])
            return colOf(tableOf(cleanParse(r.source), table), column).ty
        }
        XCTAssertEqual(try change("main.users", "email", " character varying(20) ").text, "character varying(20)")
        XCTAssertEqual(try change("main.users", "created_at", "date").name, "date")
        XCTAssertEqual(try change("main.users", "id", "user_status").name, "user_status")
        XCTAssertEqual(try change("app.orders", "invoiceId", "OrderItem[]").arrayDims, 1)
        XCTAssertEqual(try change("app.orders", "items", "String").name, "String")
        XCTAssertEqual(try change("events.page_views", "url", "Array(Nullable(String))").text, "Array(Nullable(String))")
        for (table, column, type) in [
            ("main.users", "email", "ObjectId"), ("main.users", "email", "String"), ("app.orders", "invoiceId", "bigserial"),
            ("events.page_views", "url", "string"), ("events.page_views", "url", "Nullable(Strin)"),
        ] {
            expectRefused(.changeType(table: table, column: column, to: type), in: src, "unknown")
        }
    }

    func testChangeTypeReplacesOnlyTheType() {
        expect(.changeType(table: "main.users", column: "boss_id", to: "uuid"), in: shop, changes: [(6, "bigint", "uuid")])
    }

    func testChangeTypeAcceptsNothingButAType() {
        for text in ["", "  ", "int [pk]", "int\nx int", "int, x int", "int // c", "int }", "int {", "int; x int", "int not null", "int: 3", "varchar(", "'a'"] {
            XCTAssertThrowsError(try applyEdit(.changeType(table: "main.users", column: "email", to: text), to: shop), text)
        }
    }

    func testAnInlineDocumentGivesUpItsFieldsForAnotherType() {
        let src = "mongodb app {\n  collection c {\n    ship { city String }\n    old object[] { a Int }\n  }\n}\n"
        expect(.changeType(table: "app.c", column: "ship", to: "String"), in: src, changes: [(3, "ship { city String }", "ship String")])
        expect(.changeType(table: "app.c", column: "old", to: "String[]"), in: src, changes: [(4, "old object[] { a Int }", "old String[]")])
    }

    func testMissingTypeIsAdded() throws {
        let src = "postgres m {\n  table t { a [pk] }\n}\n"
        XCTAssertEqual(try applyEdit(.changeType(table: "m.t", column: "a", to: "int"), to: src).source, "postgres m {\n  table t { a int [pk] }\n}\n")
    }

    func testTypeChoicesAreValidForTheirEngine() throws {
        let src = try exampleSource("analytics.schm")
        let s = parse(src)
        let pg = s.typeChoices(forTable: "main.users")
        let mongo = s.typeChoices(forTable: "app.orders")
        let ch = s.typeChoices(forTable: "events.page_views")
        XCTAssertTrue(pg.contains("user_status") && pg.contains("timestamptz") && !pg.contains("ObjectId"))
        XCTAssertTrue(mongo.contains("OrderItem") && mongo.contains("ObjectId") && !mongo.contains("bigserial"))
        XCTAssertTrue(ch.contains("UInt64") && !ch.contains("user_status") && !ch.contains("jsonb"))
        for (table, column, choices) in [("main.users", "email", pg), ("app.orders", "invoiceId", mongo), ("events.page_views", "url", ch)] {
            XCTAssertEqual(Set(choices).count, choices.count)
            for type in choices { XCTAssertNoThrow(try applyEdit(.changeType(table: table, column: column, to: type), to: src), type) }
        }
        XCTAssertEqual(s.typeChoices(forTable: "nope"), [])
    }

    // ---- validation ---------------------------------------------------------------------------------------

    func testBadNamesAreRefused() {
        for name in ["", "   ", "a\nb", "a\"b", "a\\b"] {
            XCTAssertThrowsError(try applyEdit(.renameTable(id: "main.users", to: name), to: shop), name)
            XCTAssertThrowsError(try applyEdit(.renameColumn(table: "main.users", column: "id", to: name), to: shop), name)
        }
        expectRefused(.renameTable(id: "main.users", to: "billing.users"), in: shop, "`.`")
        expectRefused(.renameTable(id: "main.users", to: "v"), in: shop, "already")
        expectRefused(.renameColumn(table: "main.users", column: "id", to: "email"), in: shop, "already")
        expectRefused(.renameTable(id: "main.nope", to: "x"), in: shop, "main.nope")
        expectRefused(.renameColumn(table: "main.users", column: "nope", to: "x"), in: shop, "nope")
    }

    func testFieldNamesAreLatinLettersDigitsAndUnderscores() {
        let mongo = "mongodb app {\n  collection c {\n    _id ObjectId [pk]\n    a String\n    ship { zip String }\n  }\n}\n"
        let clickHouse = "clickhouse ev {\n  table t [engine: MergeTree, order_by: `a`] { a UInt64 }\n}\n"
        let sources = [("main.users", "id", shop), ("app.c", "a", mongo), ("app.c.ship", "zip", mongo), ("ev.t", "a", clickHouse)]
        for (table, column, src) in sources {
            for name in ["назва", "first name", "first-name", "a.b", "a$b", "1st", "ü", "a😀"] {
                let reason = name == "1st" ? "digit" : "Latin"
                expectRefused(.renameColumn(table: table, column: column, to: name), in: src, reason)
                expectRefused(.addColumn(table: table, name: name, type: src == shop ? "int" : src == mongo ? "String" : "UInt64"), in: src, reason)
            }
            for name in ["created_at", "createdAt", "_private", "v2", "__v", "A"] {
                XCTAssertNoThrow(try applyEdit(.renameColumn(table: table, column: column, to: name), to: src), "\(table) \(name)")
            }
        }
    }

    func testANameProblemSaysWhichCharactersAreWrong() {
        XCTAssertEqual(fieldNameProblem("\u{0435}y\u{0456}\u{0435}2", engine: .mongoDb),
                       "`\u{0435}`, `\u{0456}` aren't Latin letters: switch the keyboard to English.")
        XCTAssertEqual(fieldNameProblem("ів", engine: .mongoDb, style: .snakeCase), "`і`, `в` aren't Latin letters: switch the keyboard to English.")
        XCTAssertEqual(fieldNameProblem("a\u{0441}", engine: .mongoDb), "`\u{0441}` isn't a Latin letter: switch the keyboard to English.")
        XCTAssertEqual(fieldNameProblem("my name.x", engine: .mongoDb), "A name can only have Latin letters, digits and `_`, not a space, `.`.")
        XCTAssertEqual(fieldNameProblem("2024", engine: .mongoDb), "A name can't start with a digit.")
    }

    func testAFieldWithABadNameCanBeRenamedToAGoodOne() {
        let src = "mongodb m {\n  collection users {\n    _id ObjectId [pk]\n    language_options {\n      test Date\n      ів String\n    }\n  }\n}"
        expect(.renameColumn(table: "m.users.language_options", column: "ів", to: "language"), in: src, changes: [(6, "ів", "language")])
        expect(.renameColumn(table: "m.users.language_options", column: "ів", to: "language"), in: src.replacingOccurrences(of: "ів String", with: "\"ів\" String"),
               changes: [(6, "\"ів\"", "language")])
    }

    func testCyrillicLettersThatLookLatinAreRefused() {
        for name in ["\u{0441}ity", "\u{0456}d", "c\u{043E}de", "d\u{0430}ta"] {
            for style in NameStyle.allCases { XCTAssertNotNil(fieldNameProblem(name, engine: .mongoDb, style: style), name) }
            XCTAssertNotNil(tableNameProblem(name, engine: .postgres), name)
        }
        XCTAssertNil(fieldNameProblem("city", engine: .mongoDb))
    }

    func testPostgresFieldNamesFitItsLimit() {
        XCTAssertNoThrow(try applyEdit(.renameColumn(table: "main.users", column: "id", to: String(repeating: "a", count: 63)), to: shop))
        expectRefused(.renameColumn(table: "main.users", column: "id", to: String(repeating: "a", count: 64)), in: shop, "63")
    }

    func testFieldNameProblemPerEngine() {
        XCTAssertNil(fieldNameProblem("user_id", engine: .mongoDb))
        XCTAssertNotNil(fieldNameProblem("user id", engine: .mongoDb))
        XCTAssertNotNil(fieldNameProblem("", engine: .postgres))
        XCTAssertNil(fieldNameProblem(String(repeating: "a", count: 64), engine: .clickHouse))
        XCTAssertNotNil(fieldNameProblem(String(repeating: "a", count: 64), engine: .postgres))
    }

    func testFieldNameStyles() {
        let cases: [(NameStyle, good: [String], bad: [String])] = [
            (.snakeCase, ["created_at", "user_id2", "_private", "__v", "a"], ["createdAt", "Created_at", "created__at", "created_", "created-at"]),
            (.camelCase, ["createdAt", "userId2", "_private", "a"], ["created_at", "CreatedAt", "created-at"]),
            (.kebabCase, ["created-at", "user-id2", "a"], ["created_at", "createdAt", "created--at", "-a", "a-"]),
        ]
        for (style, good, bad) in cases {
            for name in good { XCTAssertNil(fieldNameProblem(name, engine: .mongoDb, style: style), "\(style) \(name)") }
            for name in bad { XCTAssertNotNil(fieldNameProblem(name, engine: .mongoDb, style: style), "\(style) \(name)") }
            XCTAssertNotNil(fieldNameProblem("назва", engine: .mongoDb, style: style))
        }
        XCTAssertNotNil(fieldNameProblem(String(repeating: "a", count: 64), engine: .postgres, style: .camelCase))
    }

    func testEditsFollowTheStyleOfTheirEngine() throws {
        let mongo = "mongodb app {\n  collection c {\n    _id ObjectId [pk]\n    a String\n  }\n}\n"
        let styles: [Engine: NameStyle] = [.mongoDb: .snakeCase, .postgres: .kebabCase]
        XCTAssertThrowsError(try applyEdit(.renameColumn(table: "app.c", column: "a", to: "createdAt"), to: mongo, nameStyles: styles))
        XCTAssertThrowsError(try applyEdit(.addColumn(table: "app.c", name: "createdAt", type: "String"), to: mongo, nameStyles: styles))
        XCTAssertNoThrow(try applyEdit(.renameColumn(table: "app.c", column: "a", to: "created_at"), to: mongo, nameStyles: styles))
        XCTAssertNoThrow(try applyEdit(.renameColumn(table: "app.c", column: "a", to: "createdAt"), to: mongo))
        let r = try applyEdit(.renameColumn(table: "main.users", column: "email", to: "e-mail"), to: shop, nameStyles: styles)
        XCTAssertTrue(r.source.contains("\"e-mail\" text"))
        XCTAssertEqual(renderDiags(parse(r.source)), renderDiags(parse(shop)))
    }

    func testSameNameChangesNothing() throws {
        XCTAssertEqual(try applyEdit(.renameTable(id: "main.users", to: " users "), to: shop), EditResult(source: shop, edits: [], renamedTables: [:]))
        XCTAssertEqual(try applyEdit(.renameColumn(table: "main.users", column: "id", to: "id"), to: shop).edits, [])
        XCTAssertEqual(try applyEdit(.changeType(table: "main.users", column: "email", to: "text"), to: shop).edits, [])
    }

    func testFilesWithSyntaxErrorsAreNotEdited() {
        let src = "postgres m {\n  table t { a int pk }\n  table u { a int }\n}\n"
        XCTAssertTrue(parse(src).hasSyntaxErrors)
        XCTAssertFalse(parse(shop).hasSyntaxErrors)
        expectRefused(.renameTable(id: "m.u", to: "x"), in: src, "syntax")
    }

    func testOtherProblemsInTheFileDoNotBlockEditing() {
        let src = "postgres m {\n  table t { a foo }\n  table u { a int [ref: > nope.id] }\n}\n"
        expect(.renameTable(id: "m.t", to: "x"), in: src, changes: [(2, "table t", "table x")])
    }

    func testDuplicatesAreNotRenamed() {
        let src = "postgres m {\n  table t { a int\n a int }\n  table u { b int }\n  table u { b int }\n}\n"
        expectRefused(.renameTable(id: "m.u", to: "x"), in: src, "twice")
        expectRefused(.renameColumn(table: "m.t", column: "a", to: "x"), in: src, "twice")
    }

    // ---- text ---------------------------------------------------------------------------------------------

    func testCRLFAndNonAsciiTextAreKept() throws {
        let src = "// Користувачі 🙂\r\npostgres m {\r\n  table t { назва text\r\n b int }\r\n  ref: t.b > t.назва\r\n}"
        let r = try applyEdit(.renameColumn(table: "m.t", column: "назва", to: "title"), to: src)
        XCTAssertEqual(Array(r.source.utf8), Array("// Користувачі 🙂\r\npostgres m {\r\n  table t { title text\r\n b int }\r\n  ref: t.b > t.title\r\n}".utf8))
    }

    /// Every table and column of the examples can be renamed and renamed back without a trace.
    func testEveryNameOfTheExamplesRoundTrips() throws {
        for name in ["shop-postgres.schm", "shop-mongo.schm", "analytics.schm"] {
            let src = try exampleSource(name)
            let before = cleanParse(src)
            for t in before.tables {
                let r = try applyEdit(.renameTable(id: t.id, to: "renamed_x"), to: src)
                let after = cleanParse(r.source)
                XCTAssertEqual(after.refs.map(\.from), before.refs.map(\.from), t.id)
                XCTAssertEqual(after.groups.map(\.tables), before.groups.map(\.tables), t.id)
                XCTAssertEqual(after.diagrams.map(\.tables), before.diagrams.map(\.tables), t.id)
                let last = t.owner.map { before.tables[$0.table].columns[$0.column].name } ?? t.name
                XCTAssertEqual(try applyEdit(.renameTable(id: try XCTUnwrap(r.renamedTables[t.id]), to: last), to: r.source).source, src, t.id)
                for c in t.columns where !before.isFixed(c, in: t) {
                    let r = try applyEdit(.renameColumn(table: t.id, column: c.name, to: "renamed_x"), to: src)
                    XCTAssertEqual(cleanParse(r.source).refs.map(\.to), before.refs.map(\.to), "\(t.id).\(c.name)")
                    XCTAssertEqual(try applyEdit(.renameColumn(table: t.id, column: "renamed_x", to: c.name), to: r.source).source, src, "\(t.id).\(c.name)")
                }
            }
        }
    }
}
