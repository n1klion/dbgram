import CoreGraphics
import Foundation

/// A Moon Modeler model (`.dmm`, JSON), as far as the converter needs it. Ported from MongoGram's `MoonKit`.
/// Tolerant: missing or oddly typed fields fall back to defaults and problems become warnings.
enum Moon {
    struct Model {
        var name = ""
        var databaseType: String?
        var note: String?
        /// Visible tables in the order of the Moon Modeler sidebar.
        var tables: [Table] = []
        var relations: [Relation] = []
        var diagrams: [Diagram] = []
        var hiddenTables = 0
        var warnings: [String] = []
        var failure: String?

        func table(_ id: String) -> Table? { tables.first { $0.id == id } }
    }

    struct Table {
        var id: String
        var name: String
        var columns: [Column] = []
        var indexes: [Index] = []
        var isEmbeddable = false
        var note: String?
    }

    struct Column {
        var id: String
        var name: String
        /// Raw datatype: a type name like `String`, or the UUID of an embeddable table.
        var datatype: String
        /// Set when the column holds an embedded document (or an array of them).
        var embeddedTableID: String?
        var param: String?
        var isPrimaryKey = false
        var isNotNull = false
        var isList = false
        var note: String?
        var sample: String?
        var options: String?
    }

    struct Index {
        var name: String?
        var columns: [String]
        var isUnique = false
    }

    struct Relation {
        var id: String
        var name: String?
        /// The side holding the foreign key.
        var fkTable: String
        var fkColumns: [String]
        /// The side holding the referenced key.
        var keyTable: String
        var keyColumns: [String]
        var fkMany: Bool
        var keyMany: Bool
        /// The relation is marked "zero or ..." on a side.
        var isOptional: Bool
    }

    struct Diagram {
        var id: String
        var name: String
        var isMain = false
        var description: String?
        var items: [String: Item] = [:]
        var tableIDs: [String] = []
    }

    struct Item {
        var origin: CGPoint
        var background: String?
    }

    static func parse(_ source: String) -> Model {
        var model = Model()
        let root: [String: Any]
        do {
            guard let obj = try JSONSerialization.jsonObject(with: Data(source.utf8)) as? [String: Any] else {
                model.failure = "not a Moon Modeler file: the top level is not a JSON object"
                return model
            }
            root = obj
        } catch {
            model.failure = "invalid JSON: \(((error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String) ?? error.localizedDescription)"
            return model
        }
        guard let rawTables = root["tables"] as? [String: Any] else {
            model.failure = "not a Moon Modeler file: no \"tables\" object"
            return model
        }
        var ctx = Context()
        ctx.parse(root, rawTables, into: &model)
        return model
    }

    private struct Context {
        var warnings: [String] = []

        mutating func warn(_ s: String) { warnings.append(s) }

        mutating func parse(_ root: [String: Any], _ rawTables: [String: Any], into model: inout Model) {
            let info = root["model"] as? [String: Any] ?? [:]
            model.name = string(info["name"]) ?? ""
            model.databaseType = string(info["type"])
            model.note = string(info["desc"])

            let raw = rawTables.compactMapValues { $0 as? [String: Any] }
            var listed: Set<String> = []
            var ids = (root["order"] as? [Any] ?? []).compactMap { $0 as? String }.filter { raw[$0] != nil && listed.insert($0).inserted }
            ids += raw.keys.filter { !listed.contains($0) }.sorted()
            let visible = ids.filter { raw[$0]?["visible"] as? Bool ?? true }
            model.hiddenTables = ids.count - visible.count
            let names = raw.mapValues { string($0["name"]) ?? "?" }

            var tables: [Table] = []
            for id in visible {
                let t = raw[id]!
                var table = Table(id: id, name: names[id]!)
                table.isEmbeddable = t["embeddable"] as? Bool ?? false
                table.note = string(t["desc"])
                for case let c as [String: Any] in t["cols"] as? [Any] ?? [] {
                    let colID = string(c["id"]) ?? UUID().uuidString
                    let name = string(c["name"]) ?? "?"
                    let datatype = string(c["datatype"]) ?? "?"
                    var col = Column(id: colID, name: name, datatype: datatype)
                    col.param = string(c["param"])
                    col.isPrimaryKey = c["pk"] as? Bool ?? false
                    col.isNotNull = c["nn"] as? Bool ?? false
                    col.isList = c["list"] as? Bool ?? false
                    col.note = string(c["comment"])
                    col.sample = string(c["data"])
                    col.options = string(c["options"])
                    if names[datatype] != nil { col.embeddedTableID = datatype }
                    else if looksLikeUUID(datatype) { warn("\(table.name).\(name): its type \(datatype) is not a table in this file") }
                    table.columns.append(col)
                }
                for case let k as [String: Any] in t["indexes"] as? [Any] ?? [] {
                    let colIDs = (k["cols"] as? [Any] ?? []).compactMap { ($0 as? [String: Any]).flatMap { string($0["colid"]) } }
                    let cols = colIDs.map { cid in table.columns.first { $0.id == cid }?.name ?? cid }
                    table.indexes.append(Index(name: string(k["name"]), columns: cols, isUnique: k["unique"] as? Bool ?? false))
                }
                tables.append(table)
            }
            let index = Dictionary(tables.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })

            // Relations. Which side holds the key is decided by the columns, not by `parent`/`child`:
            // files disagree on what those mean.
            let rawRelations = (root["relations"] as? [String: Any] ?? [:]).compactMapValues { $0 as? [String: Any] }
            for (id, r) in rawRelations.sorted(by: { $0.key < $1.key }) {
                let label = string(r["name"]) ?? "relation"
                guard let pid = string(r["parent"]), let cid = string(r["child"]) else { warn("\(label): missing parent or child"); continue }
                guard let pi = index[pid], let ci = index[cid] else {
                    if raw[pid] == nil || raw[cid] == nil { warn("\(label): points to a table that doesn't exist") }
                    continue  // Hidden table.
                }
                let pairs = (r["cols"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
                var pcols: [Int] = [], ccols: [Int] = []
                for p in pairs {
                    guard let a = string(p["parentcol"]).flatMap({ id in tables[pi].columns.firstIndex { $0.id == id } }),
                          let b = string(p["childcol"]).flatMap({ id in tables[ci].columns.firstIndex { $0.id == id } }) else {
                        warn("\(label): a column of this relation doesn't exist")
                        continue
                    }
                    pcols.append(a); ccols.append(b)
                }
                let parentKeyID = string(r["parent_key"])
                let parentOwnsKey = (raw[pid]?["keys"] as? [Any] ?? []).contains { ($0 as? [String: Any]).flatMap { string($0["id"]) } == parentKeyID }
                let keyIsChild: Bool
                if let c = ccols.first, tables[ci].columns[c].isPrimaryKey { keyIsChild = true }
                else if let p = pcols.first, tables[pi].columns[p].isPrimaryKey { keyIsChild = false }
                else { keyIsChild = !parentOwnsKey }
                let (fkT, fkC, keyT, keyC) = keyIsChild ? (pi, pcols, ci, ccols) : (ci, ccols, pi, pcols)
                let keyCard = (string(r["c_p"]) ?? "one").lowercased(), fkCard = (string(r["c_ch"]) ?? "many").lowercased()
                model.relations.append(Relation(
                    id: id, name: string(r["name"]),
                    fkTable: tables[fkT].id, fkColumns: fkC.map { tables[fkT].columns[$0].id },
                    keyTable: tables[keyT].id, keyColumns: keyC.map { tables[keyT].columns[$0].id },
                    fkMany: fkCard.contains("many"), keyMany: keyCard.contains("many"),
                    isOptional: fkCard.hasPrefix("zero") || keyCard.hasPrefix("zero")))
            }

            // Diagrams.
            let rawDiagrams = (root["diagrams"] as? [String: Any] ?? [:]).compactMapValues { $0 as? [String: Any] }
            var ordered: Set<String> = []
            var order = (root["diagramsOrder"] as? [Any] ?? []).compactMap { $0 as? String }.filter { rawDiagrams[$0] != nil && ordered.insert($0).inserted }
            order += rawDiagrams.keys.filter { !ordered.contains($0) }.sorted()
            for did in order {
                let d = rawDiagrams[did]!
                var diagram = Diagram(id: did, name: string(d["name"]) ?? "Diagram", isMain: d["main"] as? Bool ?? false, description: string(d["description"]))
                for (key, value) in d["diagramItems"] as? [String: Any] ?? [:] {
                    guard let item = value as? [String: Any] else { continue }
                    let tid = string(item["referencedItemId"]) ?? key
                    guard index[tid] != nil else { continue }
                    diagram.items[tid] = Item(
                        origin: CGPoint(x: number(item["x"]) ?? 0, y: number(item["y"]) ?? 0),
                        background: string(item["background"]).flatMap { $0.lowercased() == "transparent" ? nil : $0 })
                }
                diagram.tableIDs = tables.map(\.id).filter { diagram.items[$0] != nil }
                model.diagrams.append(diagram)
            }
            model.tables = tables
            model.warnings = warnings
        }
    }

    static func looksLikeUUID(_ s: String) -> Bool {
        s.count == 36 && s.filter { $0 == "-" }.count == 4 && s.allSatisfy { $0.isHexDigit || $0 == "-" }
    }
}

/// A non-empty, trimmed string, or nil.
private func string(_ v: Any?) -> String? {
    switch v {
    case let s as String:
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    case let n as NSNumber: return n.stringValue
    default: return nil
    }
}

private func number(_ v: Any?) -> CGFloat? {
    switch v {
    case let n as NSNumber: return CGFloat(n.doubleValue)
    case let s as String: return Double(s).map { CGFloat($0) }
    default: return nil
    }
}
