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

/// MongoDB flavour of `SchemaText`: collection options, indexes and views.
public enum MongoText {
    /// Collection settings in the order of the language reference, then any other setting the file has.
    public static let collectionOptionOrder = SchemaText.optionOrder(engine: .mongoDb, kind: .collection)

    /// The settings of a collection or view: `capped`, `size: 1048576`, `from: orders`, `pipeline: …`.
    public static func options(of table: SchmKit.Table) -> [SettingLine] {
        SchemaText.settings(of: table, engine: .mongoDb)
    }

    /// `(customerId, created desc)` or `email`.
    public static func indexTitle(_ index: SchmKit.Index) -> String { SchemaText.indexTitle(index) }

    /// Flags of an index: `pk`, `unique`, `sparse`, `ttl 3600`, the kind of every part (`hashed`, `2dsphere`, `text`)
    /// and any other setting. `asc`/`desc` stay in the title.
    public static func indexBadges(_ index: SchmKit.Index) -> [String] { SchemaText.indexBadges(index, engine: .mongoDb) }
}
