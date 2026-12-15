import CoreGraphics
import Foundation
import SchmKit

/// A Moon Modeler file (`.dmm`, as used by MongoGram) to a Schematic file with one `mongodb` database.
///
/// Embeddable tables: an embeddable that exactly one field uses becomes an **inline document** of that field
/// (`shipping { ... }`, or `history object[] { ... }` for a list). That is what such a model means (the
/// document belongs to its parent) and it reads best. An embeddable used by several fields, by none, or one
/// that would make a cycle becomes a named `embed` and the fields use it as their type (`items OrderItem[]`).
public enum DMMConverter {
    public static func convert(_ source: String, database: String? = nil) -> ConversionResult {
        let model = Moon.parse(source)
        if let failure = model.failure {
            return ConversionResult(text: "", report: [.init(.error, failure)], positions: nil, style: nil)
        }
        var c = Converter(model: model, database: database)
        return c.run()
    }

    private struct Converter {
        let model: Moon.Model
        let db: String
        var report: [ConversionNote] = []

        /// Embeddable id -> the (table, column) that holds it, for the ones written inline.
        var inlineOwner: [String: (table: String, column: String)] = [:]
        /// Table id -> its name in the result (collections and named embeds).
        var topName: [String: String] = [:]
        /// Column id -> its name in the result.
        var fieldName: [String: String] = [:]
        var inlineRefs: [String: [String]] = [:]
        var standalone: [String] = []
        var droppedExtras = 0

        init(model: Moon.Model, database: String?) {
            self.model = model
            db = Schm.databaseName(database ?? model.name)
        }

        mutating func note(_ s: String) { report.append(.init(.note, s)) }
        mutating func warn(_ s: String) { report.append(.init(.warning, s)) }

        func isInline(_ id: String) -> Bool { inlineOwner[id] != nil }

        /// Segments of the id of a table in the result: `[orders]`, `[orders, shipping]`.
        func segments(_ tableID: String) -> [String] {
            if let o = inlineOwner[tableID] { return segments(o.table) + [fieldName[o.column] ?? "?"] }
            return [topName[tableID] ?? "?"]
        }

        func path(_ tableID: String) -> String {
            let segs = segments(tableID)
            let p = segs.map(Schm.name).joined(separator: ".")
            return segs.first == db ? "\(Schm.name(db)).\(p)" : p
        }

        mutating func run() -> ConversionResult {
            for w in model.warnings { note("Moon Modeler: \(w)") }
            if model.hiddenTables > 0 { warn("\(model.hiddenTables) hidden table(s) are not carried over") }
            if let t = model.databaseType, !["mongoose", "mongodb", "mongo"].contains(t.lowercased()) {
                note("model type is \(t); the database is written as mongodb")
            }
            planInline()
            assignNames()

            let mainDiagram = model.diagrams.first(where: \.isMain) ?? model.diagrams.first
            var colors: [String: String] = [:]
            for d in ([mainDiagram].compactMap { $0 } + model.diagrams.filter { $0.id != mainDiagram?.id }) {
                for (tid, item) in d.items where colors[tid] == nil {
                    if let bg = item.background {
                        if let c = Schm.color(bg) { colors[tid] = c } else { warn("table color \(bg) is not a hex color; skipped") }
                    }
                }
            }

            planRefs()
            var out = Out()
            if let note = model.note {
                out.open("project" + (model.name.isEmpty ? "" : " " + Schm.name(model.name))) { o in
                    Schm.noteLines(note).forEach { o.line($0) }
                }
                out.blank()
            }
            out.open("mongodb \(Schm.name(db))") { o in
                for t in model.tables where !isInline(t.id) {
                    let head: String
                    var settings: [String] = []
                    if t.isEmbeddable { head = "embed \(Schm.name(topName[t.id]!))" }
                    else {
                        head = "collection \(Schm.name(topName[t.id]!))"
                        if let c = colors[t.id] { settings.append("color: \(c)") }
                    }
                    o.open(head + (settings.isEmpty ? "" : " [" + settings.joined(separator: ", ") + "]")) { o in
                        fields(of: t, &o)
                    }
                    o.blank()
                }
                for s in standalone { o.line(s) }
            }

            var diagramNames = Uniquer()
            var layoutKeys: [String: String] = [:]
            var diagramSources: [Moon.Diagram] = []
            for d in model.diagrams where d.id != mainDiagram?.id { diagramSources.append(d) }
            var diagramText: [(String, [String], String?)] = []
            for d in diagramSources {
                let r = diagramNames.claim(d.name)
                if r.renamed { note("duplicate diagram \(d.name) renamed to \(r.name)") }
                layoutKeys[d.id] = "diagram:\(r.name)"
                diagramText.append((r.name, d.tableIDs.filter { !isInline($0) }.map(path), d.description))
            }
            for (name, members, desc) in diagramText {
                out.blank()
                out.open("diagram \(Schm.name(name))") { o in
                    if let desc { Schm.noteLines(desc).forEach { o.line($0) } }
                    members.forEach { o.line($0) }
                }
            }
            if let m = mainDiagram, let d = m.description { note("description of the main diagram \"\(m.name)\" is not carried over: \(d.prefix(60))") }
            if let m = mainDiagram { layoutKeys[m.id] = "main" }

            if droppedExtras > 0 { warn("\(droppedExtras) field(s) have sample data or options in Moon Modeler; those are not carried over") }

            var positions: [String: [String: CGPoint]] = [:]
            for d in model.diagrams {
                guard let key = layoutKeys[d.id] else { continue }
                var map: [String: CGPoint] = [:]
                for (tid, item) in d.items { map[([db] + segments(tid)).joined(separator: ".")] = item.origin }
                if !map.isEmpty { positions[key] = map }
            }

            let text = out.text
            validate(text, into: &report)
            return ConversionResult(text: text, report: report, positions: positions.isEmpty ? nil : positions, style: nil)
        }

        // MARK: planning

        /// Decides which embeddables are written inline.
        mutating func planInline() {
            var users: [String: [(table: String, column: String)]] = [:]
            for t in model.tables {
                for c in t.columns { if let e = c.embeddedTableID, model.table(e) != nil { users[e, default: []].append((t.id, c.id)) } }
            }
            var candidates: [String: (table: String, column: String)] = [:]
            for t in model.tables where t.isEmbeddable {
                if let u = users[t.id], u.count == 1 { candidates[t.id] = u[0] }
            }
            // Drop the ones that sit in a cycle (an embed that contains itself).
            var changed = true
            while changed {
                changed = false
                for (e, _) in candidates {
                    var cur = e
                    var seen: Set<String> = [e]
                    while let o = candidates[cur] {
                        cur = o.table
                        if !seen.insert(cur).inserted { candidates[e] = nil; changed = true; note("embeddable \(model.table(e)?.name ?? e) is part of a cycle; written as a named embed"); break }
                    }
                    if changed { break }
                }
            }
            inlineOwner = candidates
        }

        mutating func assignNames() {
            var names = Uniquer()
            for t in model.tables where !isInline(t.id) {
                var n = t.name
                if t.isEmbeddable, !Schm.isBareIdentifier(n) {
                    let safe = Schm.databaseName(n)
                    note("embed \"\(n)\" renamed to \(safe): its name is used as a field type")
                    n = safe
                }
                let r = names.claim(n)
                if r.renamed { note("duplicate name \(n) renamed to \(r.name)") }
                topName[t.id] = r.name
            }
            for t in model.tables {
                var cols = Uniquer()
                for c in t.columns {
                    let r = cols.claim(c.name)
                    if r.renamed { note("\(t.name): duplicate field \(c.name) renamed to \(r.name)") }
                    fieldName[c.id] = r.name
                }
            }
        }

        func column(_ tableID: String, _ colID: String) -> Moon.Column? {
            model.table(tableID)?.columns.first { $0.id == colID }
        }

        mutating func planRefs() {
            for r in model.relations {
                let label = r.name ?? "relation"
                guard let fkT = model.table(r.fkTable), let keyT = model.table(r.keyTable) else { continue }
                guard !r.fkColumns.isEmpty else { warn("relation \(label) (\(fkT.name) -> \(keyT.name)) has no columns; skipped"); continue }
                var keyColumns = r.keyColumns
                if keyColumns.isEmpty {
                    if let pk = keyT.columns.first(where: \.isPrimaryKey) ?? keyT.columns.first(where: { $0.name == "_id" }) {
                        keyColumns = [pk.id]
                        if r.fkColumns.count > 1 { warn("relation \(label): no key columns for a composite relation; skipped"); continue }
                    } else {
                        warn("relation \(label) (\(fkT.name) -> \(keyT.name)): the target has no key field; skipped")
                        continue
                    }
                }
                guard keyColumns.count == r.fkColumns.count else { warn("relation \(label): column counts differ; skipped"); continue }
                let fkCols = r.fkColumns.compactMap { column(fkT.id, $0) }
                if r.isOptional, fkCols.contains(where: { $0.isNotNull || $0.isPrimaryKey }) {
                    note("relation \(label): marked optional, but \(fkT.name).\(fkCols.map(\.name).joined(separator: ", ")) is required, so it is required in the result")
                }
                let op: String?
                switch (r.fkMany, r.keyMany) {
                case (true, false): op = ">"
                case (false, false): op = "-"
                case (true, true): op = "<>"
                case (false, true): op = nil
                }
                let keyNames = keyColumns.map { Schm.columnName(fieldName[$0] ?? "?") }
                if r.fkColumns.count == 1, let op {
                    inlineRefs[r.fkColumns[0], default: []].append("ref: \(op) \(path(keyT.id)).\(keyNames[0])")
                } else {
                    let fkNames = r.fkColumns.map { Schm.columnName(fieldName[$0] ?? "?") }
                    func side(_ t: Moon.Table, _ names: [String]) -> String {
                        path(t.id) + "." + (names.count == 1 ? names[0] : "(" + names.joined(separator: ", ") + ")")
                    }
                    let sym = op ?? "<"
                    let text = sym == "<" ? "\(side(keyT, keyNames)) < \(side(fkT, fkNames))" : "\(side(fkT, fkNames)) \(sym) \(side(keyT, keyNames))"
                    let name = r.name.map { Schm.isBareIdentifier($0) ? " " + $0 : "" } ?? ""
                    standalone.append("ref\(name): \(text)")
                }
            }
        }

        // MARK: fields

        func typeText(_ c: Moon.Column, in t: Moon.Table) -> String {
            var base: String
            if let e = c.embeddedTableID, let et = model.table(e) {
                if et.isEmbeddable { base = topName[e] ?? et.name }
                else { base = topName[e] ?? et.name }
            } else {
                base = c.datatype
                if !base.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }) || Moon.looksLikeUUID(base) { base = "Mixed" }
                if let p = c.param, p.allSatisfy({ !"[]{}\n`'\"".contains($0) }) { base += "(\(p))" }
            }
            return c.isList ? base + "[]" : base
        }

        mutating func fields(of t: Moon.Table, _ o: inout Out) {
            for c in t.columns {
                var s: [String] = []
                if c.isPrimaryKey { s.append("pk") } else if c.isNotNull { s.append("not null") }
                s += inlineRefs[c.id] ?? []
                if let n = c.note { s.append("note: \(Schm.string(n))") }
                if c.sample != nil || c.options != nil { droppedExtras += 1 }
                let name = Schm.columnName(fieldName[c.id] ?? c.name)
                let settings = s.isEmpty ? "" : " [" + s.joined(separator: ", ") + "]"
                if let e = c.embeddedTableID, let et = model.table(e), isInline(e) {
                    if !et.isEmbeddable { warn("\(t.name).\(c.name): \(et.name) is not an embeddable") }
                    let head = name + (c.isList ? " object[]" : "") + settings
                    o.open(head) { o in
                        fields(of: et, &o)
                    }
                } else {
                    o.line("\(name) \(typeText(c, in: t))\(settings)")
                }
            }
            if !t.indexes.isEmpty {
                var lines: [String] = []
                for ix in t.indexes {
                    let cols = ix.columns.map { cid -> String? in
                        t.columns.first { $0.id == cid }.map { Schm.columnName(fieldName[$0.id] ?? $0.name) }
                    }
                    guard !cols.isEmpty, !cols.contains(where: { $0 == nil }) else { note("\(t.name): index \(ix.name ?? "") has unknown fields; skipped"); continue }
                    let names = cols.compactMap { $0 }
                    var line = names.count == 1 ? names[0] : "(" + names.joined(separator: ", ") + ")"
                    var settings: [String] = []
                    if ix.isUnique { settings.append("unique") }
                    if let n = ix.name { settings.append("name: \(Schm.string(n))") }
                    if !settings.isEmpty { line += " [" + settings.joined(separator: ", ") + "]" }
                    lines.append(line)
                }
                if !lines.isEmpty {
                    if !t.columns.isEmpty { o.blank() }
                    o.open("indexes") { o in lines.forEach { o.line($0) } }
                }
            }
            if let n = t.note, !(t.isEmbeddable && n.lowercased().hasPrefix("embedded in")) {
                if !t.columns.isEmpty || !t.indexes.isEmpty { o.blank() }
                Schm.noteLines(n).forEach { o.line($0) }
            }
        }
    }
}
