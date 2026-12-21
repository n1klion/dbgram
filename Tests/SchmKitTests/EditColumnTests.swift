import XCTest

@testable import SchmKit

final class EditColumnTests: XCTestCase {
    private func apply(_ edit: SchemaEdit, _ src: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        do {
            let r = try applyEdit(edit, to: src)
            XCTAssertEqual(renderDiags(parse(r.source)), "", file: file, line: line)
            XCTAssertEqual(r.renamedTables, [:], file: file, line: line)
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

    private func replacing(_ old: String, _ new: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        XCTAssertTrue(shop.contains(old), old, file: file, line: line)
        return shop.replacingOccurrences(of: old, with: new)
    }

    private let shop = """
        mongodb shop {
          collection orders [note: 'One checkout.'] {
            _id ObjectId [pk]
            // who buys
            user ObjectId [ref: > users._id] // key
            total Number [not null]
            status String [note: 'old', required]
            items object[] {
              sku String
              geo { x Int, y Int, z Int }
            }
            meta [not null] {}
          }
          collection users { _id ObjectId [pk], name String, age Int }
        }

        """

    // ---- required -----------------------------------------------------------------------------------------

    func testRequired() {
        func set(_ column: String, _ on: Bool, _ table: String = "shop.orders") -> String {
            apply(.setRequired(table: table, column: column, to: on), shop)
        }
        XCTAssertEqual(set("user", true), replacing("users._id]", "users._id, not null]"))
        XCTAssertEqual(set("total", false), replacing("Number [not null]", "Number"))
        XCTAssertEqual(set("status", false), replacing("'old', required]", "'old']"))
        XCTAssertEqual(set("items", true), replacing("items object[] {", "items object[] [not null] {"))
        XCTAssertEqual(set("geo", true, "shop.orders.items"), replacing("geo {", "geo [not null] {"))
        XCTAssertEqual(set("meta", false), replacing("meta [not null] {}", "meta {}"))
        XCTAssertEqual(set("name", true, "shop.users"), replacing("name String,", "name String [not null],"))
        XCTAssertEqual(set("total", true), shop)
        expectRefused(.setRequired(table: "shop.orders", column: "_id", to: true), in: shop, "_id")
        XCTAssertEqual(apply(.setRequired(table: "p.a", column: "x", to: true), "postgres p { table a { x int [null] } }"), "postgres p { table a { x int [not null] } }")
    }

    func testANewColumnCanBeRequired() {
        let last = "    meta [not null] {}\n"
        for (type, text) in [("String", "a String [not null]"), ("Object", "a [not null] {}"), ("Object[]", "a object[] [not null] {}")] {
            XCTAssertEqual(apply(.addColumn(table: "shop.orders", name: "a", type: type, required: true), shop), replacing(last, last + "    \(text)\n"))
        }
    }

    // ---- notes --------------------------------------------------------------------------------------------

    func testAddingAFieldWithANamedEmbed() {
        let src = "mongodb m {\n  collection a {\n    _id ObjectId [pk]\n  }\n  embed Address { city String }\n}\n"
        for type in ["Address", "Address[]"] {
            XCTAssertEqual(apply(.addColumn(table: "m.a", name: "home", type: type), src), src.replacingOccurrences(of: "[pk]\n", with: "[pk]\n    home \(type)\n"))
        }
    }

    func testNotes() {
        func set(_ column: String?, _ note: String?, _ table: String = "shop.orders") -> String {
            apply(.setNote(table: table, column: column, to: note), shop)
        }
        XCTAssertEqual(set(nil, "Paid"), replacing("'One checkout.'", "'Paid'"))
        XCTAssertEqual(set(nil, ""), replacing(" [note: 'One checkout.']", ""))
        XCTAssertEqual(set(nil, "People", "shop.users"), replacing("collection users {", "collection users [note: 'People'] {"))
        XCTAssertEqual(set("total", "in €"), replacing("Number [not null]", "Number [not null, note: 'in €']"))
        XCTAssertEqual(set("status", nil), replacing("[note: 'old', required]", "[required]"))
        XCTAssertEqual(set("items", "lines"), replacing("items object[] {", "items object[] [note: 'lines'] {"))
        XCTAssertEqual(set("status", "old"), shop)
        for note in ["it's", "a\\b", "two\nlines", "tab\there", "`x` \"y\""] {
            XCTAssertEqual(parse(set("total", note)).table("shop.orders")?.columns[2].note, note)
        }
        expectRefused(.setNote(table: "shop.orders.items", column: nil, to: "x"), in: shop, "field")
    }

    func testANoteLineInTheBodyIsChangedInPlace() {
        let src = "postgres p {\n  table a {\n    x int\n    note: 'old'\n  }\n}\n"
        XCTAssertEqual(apply(.setNote(table: "p.a", column: nil, to: "new"), src), src.replacingOccurrences(of: "old", with: "new"))
        XCTAssertEqual(apply(.setNote(table: "p.a", column: nil, to: nil), src), "postgres p {\n  table a {\n    x int\n  }\n}\n")
    }

    // ---- order --------------------------------------------------------------------------------------------

    func testMovingAColumnTakesItsCommentsAlong() {
        let user = "    // who buys\n    user ObjectId [ref: > users._id] // key\n", total = "    total Number [not null]\n"
        func move(_ column: String, _ before: String?, _ table: String = "shop.orders") -> String {
            apply(.moveColumn(table: table, column: column, before: before), shop)
        }
        XCTAssertEqual(move("user", "status"), replacing(user + total, total + user))
        XCTAssertEqual(move("total", "user"), replacing(user + total, total + user))
        let end = replacing(user, "").replacingOccurrences(of: "    meta [not null] {}\n", with: "    meta [not null] {}\n" + user)
        XCTAssertEqual(move("user", nil), end)
        XCTAssertEqual(move("user", "total"), shop)
        XCTAssertEqual(move("user", "user"), shop)
    }

    func testMovingDocuments() {
        let moved = apply(.moveColumn(table: "shop.orders", column: "meta", before: "items"), shop)
        XCTAssertEqual(parse(moved).table("shop.orders")?.columns.map(\.name), ["_id", "user", "total", "status", "meta", "items"])
        XCTAssertNotNil(parse(moved).table("shop.orders.items.geo"))
    }

    func testMovingColumnsOnOneLine() {
        XCTAssertEqual(apply(.moveColumn(table: "shop.orders.items.geo", column: "z", before: "x"), shop), replacing("x Int, y Int, z Int", "z Int, x Int, y Int"))
        XCTAssertEqual(apply(.moveColumn(table: "shop.users", column: "name", before: nil), shop), replacing("name String, age Int", "age Int, name String"))
    }

    func testTheIdStaysFirst() {
        expectRefused(.moveColumn(table: "shop.orders", column: "_id", before: nil), in: shop, "_id")
        expectRefused(.moveColumn(table: "shop.orders", column: "total", before: "_id"), in: shop, "first")
    }

    func testEveryColumnOfTheExamplesCanMove() throws {
        for name in ["shop-mongo.schm", "shop-postgres.schm", "analytics.schm"] {
            let src = try exampleSource(name)
            for t in parse(src).tables where t.columns.count > 1 {
                let fixed = t.kind == .collection ? 1 : 0
                guard t.columns.count > fixed + 1 else { continue }
                let last = t.columns.last!.name
                let moved = try applyEdit(.moveColumn(table: t.id, column: last, before: t.columns[fixed].name), to: src)
                XCTAssertEqual(parse(moved.source).table(t.id)?.columns[fixed].name, last, t.id)
                let back = try applyEdit(.moveColumn(table: t.id, column: last, before: nil), to: moved.source)
                XCTAssertEqual(back.source, src, t.id)
            }
        }
    }

    // ---- documents ----------------------------------------------------------------------------------------

    func testAnEmptyDocumentCanGetAnotherType() {
        XCTAssertEqual(apply(.changeType(table: "shop.orders", column: "meta", to: "String[]"), shop), replacing("meta [not null] {}", "meta String[] [not null]"))
    }

    func testADocumentWithFieldsLosesThemWithAnotherType() {
        let items = "items object[] {\n      sku String\n      geo { x Int, y Int, z Int }\n    }"
        XCTAssertEqual(apply(.changeType(table: "shop.orders", column: "items", to: "String[]"), shop), replacing(items, "items String[]"))
        let linked = replacing("sku String", "sku String\n      buyer ObjectId [ref: > users._id]")
        let changed = apply(.changeType(table: "shop.orders", column: "items", to: "String[]"), linked)
        XCTAssertFalse(changed.contains("buyer"), changed)
        XCTAssertEqual(parse(changed).refs.filter { $0.kind == .reference }.count, 1)
    }
}
