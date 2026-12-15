import Foundation
import SchmKit

/// A field that holds an embedded document: one use of an embed.
public struct EmbedUse: Equatable, Sendable {
    /// Id of the table (collection or embed) holding the field.
    public var parent: String
    public var column: Int
    public var field: String
    /// The field is an array of documents.
    public var isArray: Bool
    /// The field may be absent.
    public var isOptional: Bool

    /// Uses by embed id, from the embedding relationships of the whole file.
    static func index(of file: Schema) -> [String: [EmbedUse]] {
        var result: [String: [EmbedUse]] = [:]
        for r in file.refs where r.kind == .embedding {
            guard file.tables.indices.contains(r.from.table), file.tables.indices.contains(r.to.table),
                  let col = r.from.columns.first, file.tables[r.from.table].columns.indices.contains(col) else { continue }
            let parent = file.tables[r.from.table]
            result[file.tables[r.to.table].id, default: []].append(
                EmbedUse(parent: parent.id, column: col, field: parent.columns[col].name, isArray: r.to.cardinality == .many, isOptional: r.optional))
        }
        return result
    }
}

/// One line of a summary: a setting and its value (nil for a flag).
public struct SettingLine: Equatable, Sendable {
    public var name: String
    public var value: String?

    public var text: String { value.map { "\(name): \($0)" } ?? name }
}

/// Short texts about MongoDB collections, indexes and views, for the inspector and tooltips.
public enum MongoText {
    /// Collection settings in the order of the language reference, then any other setting the file has.
    public static let collectionOptionOrder = ["capped", "size", "max", "validation", "timeseries", "expire_after"]

    /// The settings of a collection or view: `capped`, `size: 1048576`, `from: orders`, `pipeline: …`.
    public static func options(of table: SchmKit.Table) -> [SettingLine] {
        let order = table.kind == .view ? ["from", "pipeline"] : collectionOptionOrder
        let known = order.compactMap { key in table.options.first { $0.key == key } }
        let other = table.options.filter { o in !order.contains(o.key) }
        return (known + other).map(setting)
    }

    static func setting(_ o: Opt) -> SettingLine {
        switch o.value {
        case .flag, .bool(true): SettingLine(name: o.key, value: nil)
        case .bool(false): SettingLine(name: o.key, value: "false")
        default: SettingLine(name: o.key, value: o.value.text)
        }
    }

    /// `(customerId, created desc)` or `email`.
    public static func indexTitle(_ index: SchmKit.Index) -> String {
        let parts = index.columns.map { p in
            guard let o = p.order, ["asc", "desc"].contains(o.lowercased()) else { return p.expr }
            return "\(p.expr) \(o)"
        }
        return parts.count == 1 ? parts[0] : "(" + parts.joined(separator: ", ") + ")"
    }

    /// Flags of an index: `pk`, `unique`, `sparse`, `ttl 3600`, the kind of every part (`hashed`, `2dsphere`, `text`)
    /// and any other setting. `asc`/`desc` stay in the title.
    public static func indexBadges(_ index: SchmKit.Index) -> [String] {
        var badges: [String] = []
        if index.pk { badges.append("pk") }
        if index.unique { badges.append("unique") }
        if let k = index.kind { badges.append(k) }
        for part in index.columns {
            if let o = part.order, !["asc", "desc"].contains(o.lowercased()), !badges.contains(o) { badges.append(o) }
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
