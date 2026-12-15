import Foundation
import SchmKit

/// One line of a summary: a setting and its value (nil for a flag).
public struct SettingLine: Equatable, Sendable {
    public var name: String
    public var value: String?

    public var text: String { value.map { "\(name): \($0)" } ?? name }
}

/// A small mark on a column row of a table card.
public enum ColumnMarker: Equatable, Sendable {
    /// The column has its own `ttl` (ClickHouse).
    case ttl
    /// A computed column: `materialized` or `alias` (ClickHouse).
    case computed
    /// A `check` constraint (PostgreSQL).
    case check

    public var help: String {
        switch self {
        case .ttl: "ttl"
        case .computed: "computed column"
        case .check: "check constraint"
        }
    }
}

/// A place where an enum is used: a column whose type is the enum.
public struct EnumUse: Equatable, Sendable {
    /// Id of the table holding the column.
    public var table: String
    public var column: Int
    public var columnName: String
}

/// Short texts about tables, columns and indexes of every engine, for card subtitles, the inspector and tooltips.
public enum SchemaText {
    // MARK: table settings

    /// The settings of a table kind in the order of the language reference (section 3.1).
    public static func optionOrder(engine: Engine, kind: TableKind) -> [String] {
        switch (engine, kind) {
        case (.postgres, .table): ["partition_by", "inherits", "unlogged"]
        case (.postgres, _): ["from"]
        case (.clickHouse, .table): ["engine", "order_by", "partition_by", "primary_key", "sample_by", "ttl", "settings", "cluster"]
        case (.clickHouse, .materializedView): ["from", "to", "engine", "order_by", "partition_by", "populate"]
        case (.clickHouse, .dictionary): ["source", "layout", "lifetime", "range"]
        case (.clickHouse, _): ["from"]
        case (.mongoDb, .view): ["from", "pipeline"]
        case (.mongoDb, _): ["capped", "size", "max", "validation", "timeseries", "expire_after"]
        }
    }

    /// The settings of a table: the known ones in reference order, then any other setting the file has.
    /// `from` and `to` of a view are included (as written, `(a, b)` for several sources).
    public static func settings(of table: SchmKit.Table, engine: Engine) -> [SettingLine] {
        let order = optionOrder(engine: engine, kind: table.kind)
        let known = order.compactMap { key in table.options.first { $0.key == key } }
        let other = table.options.filter { o in !order.contains(o.key) }
        return (known + other).map(setting)
    }

    public static func setting(_ o: Opt) -> SettingLine {
        switch o.value {
        case .flag, .bool(true): SettingLine(name: o.key, value: nil)
        case .bool(false): SettingLine(name: o.key, value: "false")
        default: SettingLine(name: o.key, value: o.value.text)
        }
    }

    /// Title of the inspector section that lists a table's settings.
    public static func settingsTitle(engine: Engine, kind: TableKind) -> String {
        switch kind {
        case .view: "View"
        case .materializedView: "Materialized view"
        case .dictionary: "Dictionary"
        case .collection: "Collection options"
        default: engine == .clickHouse ? "Engine and storage" : "Table settings"
        }
    }

    /// A view or materialized view: it has a query and reads from other tables.
    public static func isViewLike(_ kind: TableKind) -> Bool { kind == .view || kind == .materializedView }

    /// Pill on a table card: "embedded", "view", "mat. view", "dictionary", else the engine.
    public static func badge(of table: SchmKit.Table, engine: Engine) -> String {
        switch table.kind {
        case .embed: "embedded"
        case .view: "view"
        case .materializedView: "mat. view"
        case .dictionary: "dictionary"
        case .table, .collection: engine.badge
        }
    }

    /// The small second line under a card's title: the ClickHouse engine, where a view reads from or writes to,
    /// the dictionary layout, or the flags of a PostgreSQL table. MongoDB cards have none.
    public static func subtitle(of table: SchmKit.Table, engine: Engine) -> String? {
        func value(_ key: String) -> String? { table.options.first { $0.key == key }?.value.text }
        switch (engine, table.kind) {
        case (.mongoDb, _), (_, .embed), (_, .collection):
            return nil
        case (.clickHouse, .table):
            return value("engine")
        case (.clickHouse, .materializedView):
            if let to = value("to") { return "→ \(to)" }
            return value("engine") ?? value("from").map { "from \($0)" }
        case (_, .view), (_, .materializedView):
            return value("from").map { "from \($0)" }
        case (_, .dictionary):
            return value("layout").map { "layout \($0)" }
        case (.postgres, .table):
            var parts: [String] = []
            if table.options.contains(where: { $0.key == "unlogged" && $0.value != .bool(false) }) { parts.append("unlogged") }
            if value("partition_by") != nil { parts.append("partitioned") }
            if let parent = value("inherits") { parts.append("inherits \(parent)") }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        default:
            return nil
        }
    }

    // MARK: columns

    /// Column options in a fixed order: `check`, `codec`, `materialized`, `alias`, `ttl`, then any other.
    public static let columnOptionOrder = ["check", "codec", "materialized", "alias", "ephemeral", "ttl"]

    public static func columnOptions(of column: SchmKit.Column) -> [SettingLine] {
        let known = columnOptionOrder.compactMap { key in column.options.first { $0.key == key } }
        let other = column.options.filter { o in !columnOptionOrder.contains(o.key) }
        return (known + other).map(setting)
    }

    public static func markers(of column: SchmKit.Column) -> [ColumnMarker] {
        var result: [ColumnMarker] = []
        for o in column.options {
            switch o.key {
            case "check": result.append(.check)
            case "ttl": result.append(.ttl)
            case "materialized", "alias": if !result.contains(.computed) { result.append(.computed) }
            default: break
            }
        }
        return result
    }

    // MARK: indexes

    /// `(customerId, created desc)` or `email`.
    public static func indexTitle(_ index: SchmKit.Index) -> String {
        let parts = index.columns.map { p in
            guard let o = p.order, ["asc", "desc"].contains(o.lowercased()) else { return p.expr }
            return "\(p.expr) \(o)"
        }
        return parts.count == 1 ? parts[0] : "(" + parts.joined(separator: ", ") + ")"
    }

    /// Flags of an index: `pk`, `unique`, its kind and any other setting. `asc`/`desc` stay in the title.
    /// In MongoDB the kind of every part (`hashed`, `2dsphere`, `text`) is a badge too, `sparse` is tidied
    /// and `ttl`/`expire_after` read `ttl 3600`.
    public static func indexBadges(_ index: SchmKit.Index, engine: Engine) -> [String] {
        var badges: [String] = []
        if index.pk { badges.append("pk") }
        if index.unique { badges.append("unique") }
        if let k = index.kind { badges.append(k) }
        if engine == .mongoDb {
            for part in index.columns {
                if let o = part.order, !["asc", "desc"].contains(o.lowercased()), !badges.contains(o) { badges.append(o) }
            }
        }
        for o in index.options {
            switch o.key {
            case "sparse" where o.value == .bool(false): break
            case "sparse": badges.append("sparse")
            case "ttl", "expire_after": badges.append(o.value == .flag ? "ttl" : "ttl \(o.value.text)")
            default: badges.append(setting(o).text)
            }
        }
        return badges
    }
}
