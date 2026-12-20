import SchmKit
import XCTest

@testable import DBGramCore

final class TypeMenuTests: XCTestCase {
    func testTheMostUsedTypesComeFirst() {
        let mongo = TypeMenu(engine: .mongoDb)
        XCTAssertEqual(Array(mongo.shown.prefix(6)), ["ObjectId", "String", "Number", "Boolean", "Date", "Object"])
        XCTAssertFalse(mongo.shown.contains("MinKey"))
        XCTAssertTrue(mongo.items.contains(.init(name: "MinKey", isShown: false)))
        for engine in [Engine.mongoDb, .postgres, .clickHouse] {
            let names = TypeMenu(engine: engine).items.map(\.name)
            XCTAssertEqual(Set(names).count, names.count)
            XCTAssertTrue(Set(typeNames(engine)).isSubset(of: names))
        }
    }

    func testEveryShownTypeIsValid() {
        for (engine, head) in [(Engine.mongoDb, "collection t { _id ObjectId [pk], x "), (.postgres, "table t { x "), (.clickHouse, "table t [engine: Memory] { x ")] {
            for type in TypeMenu(engine: engine).shown {
                XCTAssertEqual(SchmKit.parse("\(engine.rawValue) d { \(head)\(type) } }").diagnostics.map(\.message), [], type)
            }
        }
    }

    func testChoicesAreSavedPerEngine() throws {
        let name = "TypeMenuTests", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var menu = TypeMenus.menu(.mongoDb, in: defaults)
        menu.items.swapAt(0, 1)
        menu.items[2].isShown = false
        TypeMenus.save(menu, .mongoDb, in: defaults)
        XCTAssertEqual(Array(TypeMenus.menu(.mongoDb, in: defaults).shown.prefix(3)), ["String", "ObjectId", "Boolean"])
        XCTAssertEqual(TypeMenus.menu(.postgres, in: defaults), TypeMenu(engine: .postgres))

        // A type this version doesn't know stays, one it adds comes last and off.
        let old = TypeMenu(engine: .mongoDb, saved: try JSONDecoder().decode(TypeMenu.self, from: Data(#"{"items":[{"name":"Money","isShown":true}]}"#.utf8)))
        XCTAssertEqual(old.shown, ["Money"])
        XCTAssertEqual(old.items.count, TypeMenu(engine: .mongoDb).items.count + 1)
        TypeMenus.save(TypeMenu(engine: .mongoDb), .mongoDb, in: defaults)
        XCTAssertNil(defaults.persistentDomain(forName: name)?["TypeMenu.mongodb"])
    }

    func testPlacesAFieldCanMoveTo() throws {
        let src = "mongodb m { collection a { _id ObjectId [pk], x Int, o { p Int, q { r Int } }, y Int } }"
        let m = try XCTUnwrap(DiagramModel(file: SchmKit.parse(src), source: src, nested: true)), a = try XCTUnwrap(m.table(id: "m.a"))
        XCTAssertEqual(a.columns.map(\.name), ["_id", "x", "o", "p", "q", "r", "y"])
        func places(_ row: Int) -> [String] { m.fieldPlaces(for: row, in: a).map { "\($0.row) \($0.before ?? "-")" } }
        XCTAssertEqual(places(0), [])
        XCTAssertEqual(places(1), ["1 x", "2 o", "6 y", "7 -"])
        XCTAssertEqual(places(3), ["3 p", "4 q", "6 -"])
        XCTAssertEqual(places(5), ["5 r", "6 -"])
    }
}
