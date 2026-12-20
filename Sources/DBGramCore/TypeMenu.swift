import Foundation
import SchmKit

/// The types offered for a field, per engine: their order, and which of them are shown.
public struct TypeMenu: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Identifiable, Sendable {
        public var name: String
        public var isShown: Bool
        public var id: String { name }

        public init(name: String, isShown: Bool) {
            self.name = name
            self.isShown = isShown
        }
    }

    public var items: [Item]

    public var shown: [String] { items.filter(\.isShown).map(\.name) }

    /// The common types are shown, the most used first; every other type of the engine is there to be turned on.
    public init(engine: Engine) {
        let common = Self.common(engine)
        items = common.map { Item(name: $0, isShown: true) }
            + typeNames(engine).filter { !common.contains($0) }.map { Item(name: $0, isShown: false) }
    }

    /// A saved menu, with the types that this version of the app knows and that one didn't.
    public init(engine: Engine, saved: TypeMenu) {
        var seen = Set<String>()
        let known = TypeMenu(engine: engine).items
        items = saved.items.filter { seen.insert($0.name).inserted }
        items += known.filter { !seen.contains($0.name) }.map { Item(name: $0.name, isShown: false) }
    }

    private static func common(_ engine: Engine) -> [String] {
        switch engine {
        case .mongoDb:
            ["ObjectId", "String", "Number", "Boolean", "Date", "Object", "Int", "Long", "Double", "Decimal128", "Mixed"]
        case .postgres:
            ["text", "varchar", "integer", "bigint", "boolean", "timestamptz", "uuid", "numeric", "date", "jsonb", "timestamp", "bigserial"]
        case .clickHouse:
            ["String", "UInt64", "Int64", "DateTime", "Date", "Bool", "Float64", "LowCardinality(String)", "UInt32", "Int32", "UInt8", "UUID"]
        }
    }
}

/// The menus as chosen in Settings.
public enum TypeMenus {
    private static func key(_ engine: Engine) -> String { "TypeMenu.\(engine.rawValue)" }

    public static func menu(_ engine: Engine, in defaults: UserDefaults = .standard) -> TypeMenu {
        guard let data = defaults.data(forKey: key(engine)), let saved = try? JSONDecoder().decode(TypeMenu.self, from: data) else {
            return TypeMenu(engine: engine)
        }
        return TypeMenu(engine: engine, saved: saved)
    }

    /// The standard menu is not written, so that it can still change with the app.
    public static func save(_ menu: TypeMenu, _ engine: Engine, in defaults: UserDefaults = .standard) {
        if menu == TypeMenu(engine: engine) {
            defaults.removeObject(forKey: key(engine))
        } else {
            defaults.set(try? JSONEncoder().encode(menu), forKey: key(engine))
        }
    }
}
