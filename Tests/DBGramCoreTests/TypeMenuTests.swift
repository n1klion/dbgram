import SchmKit
import XCTest

@testable import DBGramCore

final class TypeMenuTests: XCTestCase {
    func testTheMostUsedTypesComeFirst() {
        let mongo = TypeMenu(engine: .mongoDb)
        XCTAssertEqual(Array(mongo.shown.prefix(6)), ["ObjectId", "String", "Number", "Boolean", "Date", "Object"])
        XCTAssertFalse(mongo.shown.contains("MinKey"))
        XCTAssertTrue(mongo.items.contains(.init(name: "MinKey", isShown: false)))
        XCTAssertFalse(mongo.shown.contains("Decimal128"))
        XCTAssertTrue(mongo.items.contains(.init(name: "Decimal128", isShown: false)))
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

    func testNameStylesAreSavedPerEngine() throws {
        let name = "NameStyleTests", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(NameStyles.style(.mongoDb, in: defaults), .any)
        NameStyles.save(.camelCase, .mongoDb, in: defaults)
        NameStyles.save(.snakeCase, .postgres, in: defaults)
        XCTAssertEqual(NameStyles.all(in: defaults), [.mongoDb: .camelCase, .postgres: .snakeCase, .clickHouse: .any])
        XCTAssertNotNil(NameStyles.problem("created_at", engine: .mongoDb, in: defaults))
        XCTAssertNil(NameStyles.problem("created_at", engine: .postgres, in: defaults))
        NameStyles.save(.any, .mongoDb, in: defaults)
        XCTAssertNil(defaults.object(forKey: "NameStyle.mongodb"))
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
}
