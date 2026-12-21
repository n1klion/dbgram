import Foundation
import SchmKit

/// The collections of a schema as Mongoose schemas in JavaScript. Relationships become `ref: 'collection'`,
/// `required: true` is written only for fields that are required.
public enum MongooseExport {
    /// `collections`: ids of the ones to write, with the embeds they use; nil for all of them.
    /// Collections that only have an `_id` are described elsewhere and never written, though refs to them are.
    /// Nil when there is nothing to write.
    public static func text(_ schema: Schema, collections: Set<String>? = nil) -> String? {
        writer(schema, collections).map { (["import { Schema } from 'mongoose';"] + $0.blocks.map(\.text)).joined(separator: "\n\n") + "\n" }
    }

    /// The same schemas for documentation: a `##` heading and a `js` code block for each.
    public static func markdown(_ schema: Schema, collections: Set<String>? = nil) -> String? {
        writer(schema, collections).map { $0.blocks.map { "## \($0.title)\n\n```js\n\($0.text)\n```\n" }.joined(separator: "\n") }
    }

    /// A collection with nothing but its `_id`: one that exists and is only shown to be referenced.
    public static func isExisting(_ t: Table) -> Bool {
        t.kind == .collection && t.columns.count == 1 && t.columns[0].name == "_id"
    }

    /// The collections that can be written, by group in the order of the file (each in its first group),
    /// then those in no group by database.
    public static func sections(_ schema: Schema) -> [(title: String, collections: [String])] {
        let writable = schema.tables.indices.filter { i in
            let t = schema.tables[i]
            return t.kind == .collection && schema.databases[t.database].engine == .mongoDb && !isExisting(t)
        }
        var placed = Set<Int>()
        var sections: [(title: String, collections: [String])] = []
        for g in schema.groups {
            let own = g.tables.filter { writable.contains($0) && placed.insert($0).inserted }
            if !own.isEmpty { sections.append((g.name, own.map { schema.tables[$0].id })) }
        }
        for (d, database) in schema.databases.enumerated() {
            let rest = writable.filter { schema.tables[$0].database == d && !placed.contains($0) }
            if !rest.isEmpty { sections.append((database.name, rest.map { schema.tables[$0].id })) }
        }
        return sections
    }

    /// Ids of the collections that are only referenced (see `isExisting`).
    public static func existing(_ schema: Schema) -> [String] {
        schema.tables.filter { isExisting($0) && schema.databases[$0.database].engine == .mongoDb }.map(\.id)
    }

    private static func writer(_ schema: Schema, _ collections: Set<String>?) -> Writer? {
        var writer = Writer(schema: schema)
        let shown = schema.tables.indices.filter { i in
            let t = schema.tables[i]
            return t.kind == .collection && schema.databases[t.database].engine == .mongoDb && !isExisting(t)
                && collections?.contains(t.id) ?? true
        }
        guard !shown.isEmpty else { return nil }
        for i in shown { writer.add(i, path: []) }
        return writer
    }

    private struct Writer {
        let schema: Schema
        private let refs: [Place: Ref]
        private var written: [Int: String] = [:]
        private var names = Uniquer()
        private(set) var blocks: [(title: String, text: String)] = []

        private struct Place: Hashable {
            var table: Int
            var column: Int
        }

        init(schema: Schema) {
            self.schema = schema
            var refs: [Place: Ref] = [:]
            for r in schema.refs where r.kind == .reference {
                guard let c = r.child.columns.first, r.child.columns.count == 1, r.parent.columns.count == 1 else { continue }
                refs[Place(table: r.child.table, column: c), default: r] = r
            }
            self.refs = refs
        }

        /// Writes a collection or a named embed after the embeds it uses. `path`: the tables being written around it.
        mutating func add(_ i: Int, path: Set<Int>) {
            guard written[i] == nil else { return }
            let t = schema.tables[i]
            let body = fields(of: i, indent: "  ", path: path.union([i]))
            let name = names.claim(Self.identifier(t.name) + "Schema").name
            written[i] = name
            var head = t.note.map(Self.comment) ?? ""
            head += "export const \(name) = new Schema({\n\(body)}, \(options(of: t)));"
            blocks.append((t.name, ([head] + indexes(of: t, name: name)).joined(separator: "\n")))
        }

        // MARK: fields

        private mutating func fields(of i: Int, indent: String, path: Set<Int>) -> String {
            let t = schema.tables[i]
            var lines = ""
            for (c, column) in t.columns.enumerated() {
                let ref = refs[Place(table: i, column: c)]
                // Mongoose adds this one.
                if column.name == "_id", ref == nil, column.ty.arrayDims == 0, column.ty.name.lowercased() == "objectid" { continue }
                if let note = column.note { lines += Self.comment(note).split(separator: "\n").map { indent + $0 + "\n" }.joined() }
                lines += "\(indent)\(Self.key(column.name)): \(value(of: column, ref: ref, indent: indent, path: path)),\n"
            }
            return lines
        }

        private mutating func value(of column: Column, ref: Ref?, indent: String, path: Set<Int>) -> String {
            var type = type(of: column, indent: indent, path: path)
            var settings: [String] = []
            if let e = column.enumType { settings.append("enum: [\(schema.enums[e].values.map { Self.string($0.name) }.joined(separator: ", "))]") }
            if let ref, let target = target(of: ref) { settings.append("ref: \(Self.string(target))") }
            let dims = Int(column.ty.arrayDims)
            if dims > 0 {
                // What belongs to one value stays inside the brackets.
                if !settings.isEmpty { type = "{ type: \(type), \(settings.joined(separator: ", ")) }"; settings = [] }
                type = String(repeating: "[", count: dims) + type + String(repeating: "]", count: dims)
            }
            if column.notNull || column.pk { settings.append("required: true") }
            if column.unique { settings.append("unique: true") }
            if let value = column.default.flatMap(Self.literal) { settings.append("default: \(value)") }
            // Mongoose would read a field called `type` as the type of the object around it.
            return settings.isEmpty && column.name != "type" ? type : "{ " + (["type: \(type)"] + settings).joined(separator: ", ") + " }"
        }

        private mutating func type(of column: Column, indent: String, path: Set<Int>) -> String {
            if let e = column.embed {
                if schema.tables[e].owner != nil {
                    let body = fields(of: e, indent: indent + "  ", path: path)
                    if body.isEmpty { return "Schema.Types.Mixed" }
                    let keepsID = schema.tables[e].column("_id") != nil
                    return "new Schema({\n\(body)\(indent)}\(keepsID ? "" : ", { _id: false }"))"
                }
                if path.contains(e) { return "Schema.Types.Mixed" }
                add(e, path: path)
                return written[e] ?? "Schema.Types.Mixed"
            }
            if column.enumType != nil { return "String" }
            return Self.typeName(column.ty)
        }

        private static func typeName(_ t: TypeExpr) -> String {
            switch t.name.lowercased() {
            case "string": return "String"
            case "number", "int", "int32", "integer", "long", "int64", "double", "float": return "Number"
            case "decimal", "decimal128": return "Schema.Types.Decimal128"
            case "boolean", "bool": return "Boolean"
            case "date", "timestamp": return "Date"
            case "objectid": return "Schema.Types.ObjectId"
            case "buffer", "bindata", "binary": return "Buffer"
            case "uuid": return "Schema.Types.UUID"
            case "map": return "Map"
            case "array": return "Array"
            default: return "Schema.Types.Mixed"
            }
        }

        /// The collection a `ref` points to. Mongoose can only follow one inside MongoDB.
        private func target(of ref: Ref) -> String? {
            let t = schema.tables[ref.parent.table]
            return t.kind == .collection && !ref.crossDatabase ? t.name : nil
        }

        // MARK: options and indexes

        private func options(of t: Table) -> String {
            guard t.kind == .collection else { return t.column("_id") == nil ? "{ _id: false }" : "{}" }
            var options = ["collection: \(Self.string(t.name))"]
            if case .bool(true)? = t.option("capped")?.value {
                let limits = ["size", "max"].compactMap { key in t.option(key).map { "\(key): \($0.value.text)" } }
                options.append(limits.isEmpty ? "capped: true" : "capped: { \(limits.joined(separator: ", ")) }")
            }
            return "{ \(options.joined(separator: ", ")) }"
        }

        private func indexes(of t: Table, name: String) -> [String] {
            t.indexes.filter { !$0.pk }.map { index in
                if index.columns.contains(where: \.isExpression) { return "// The index on \(index.columns.map(\.expr).joined(separator: ", ")) was skipped: it uses an expression." }
                let parts = index.columns.map { part in
                    let order = switch part.order { case nil, "asc": "1"; case "desc": "-1"; case let other?: Self.string(other) }
                    return "\(Self.key(part.expr)): \(order)"
                }
                var options: [String] = []
                if index.unique { options.append("unique: true") }
                if let n = index.name { options.append("name: \(Self.string(n))") }
                for o in index.options {
                    if o.key == "sparse" { options.append("sparse: true") }
                    if o.key == "ttl" { options.append("expireAfterSeconds: \(o.value.text)") }
                }
                return "\(name).index({ \(parts.joined(separator: ", ")) }\(options.isEmpty ? "" : ", { \(options.joined(separator: ", ")) }"));"
            }
        }

        // MARK: text

        private static func identifier(_ name: String) -> String {
            let words = name.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
            guard let first = words.first else { return "collection" }
            let joined = first.prefix(1).lowercased() + first.dropFirst() + words.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
            return joined.first!.isNumber ? "_" + joined : joined
        }

        private static func key(_ name: String) -> String {
            let isPlain = name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) || $0 == "_" || $0 == "$" } && name.first?.isNumber == false
            return isPlain ? name : string(name)
        }

        private static func string(_ s: String) -> String {
            let escapes: [Character: String] = ["\\": "\\\\", "'": "\\'", "\n": "\\n", "\r": "\\r", "\r\n": "\\n", "\t": "\\t"]
            return "'" + s.map { escapes[$0] ?? String($0) }.joined() + "'"
        }

        private static func literal(_ v: Value) -> String? {
            switch v {
            case .str(let s), .name(let s), .color(let s): string(s)
            case .num(let s), .expr(let s): s
            case .bool(let b): b ? "true" : "false"
            case .null: "null"
            case .flag, .list, .raw: nil
            }
        }

        private static func comment(_ note: String) -> String {
            note.split(whereSeparator: \.isNewline).map { "// \($0)\n" }.joined()
        }
    }
}
