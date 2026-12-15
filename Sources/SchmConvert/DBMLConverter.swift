import CoreGraphics
import DBMLKit
import Foundation
import SchmKit

/// DBML (DBGram 1.x) to a Schematic file with one `postgres` database.
public enum DBMLConverter {
    /// - Parameters:
    ///   - database: name of the database; default the DBML `Project` name, else `main`.
    ///   - positions: stored 1.x table positions by DBML table id, when there are some.
    public static func convert(_ source: String, database: String? = nil, positions: [String: CGPoint]? = nil) -> ConversionResult {
        var c = Converter(source: source, parsed: DBML.parse(source), database: database)
        return c.run(positions: positions)
    }

    private struct Converter {
        let source: String
        var parsed: DBMLKit.Schema
        var report: [ConversionNote] = []
        let db: String
        /// DBML table id -> id of the table in the result.
        var tableName: [String: String] = [:]
        /// Old enum text (`schema.name` or `name`) -> new enum name.
        var enumName: [String: String] = [:]

        init(source: String, parsed: DBMLKit.Schema, database: String?) {
            self.source = source
            self.parsed = parsed
            let name = database ?? parsed.project.flatMap { $0.name.isEmpty ? nil : $0.name }
            db = Schm.databaseName(name)
        }

        mutating func note(_ s: String) { report.append(.init(.note, s)) }
        mutating func warn(_ s: String) { report.append(.init(.warning, s)) }

        /// A path to a table: `users`, `billing.invoices`; qualified with the database only when the first
        /// segment would be read as the database name.
        func path(_ id: String) -> String {
            let segs = id.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            let p = segs.map(Schm.name).joined(separator: ".")
            return segs.first == db ? "\(Schm.name(db)).\(p)" : p
        }

        mutating func run(positions: [String: CGPoint]?) -> ConversionResult {
            for d in parsed.diagnostics {
                report.append(.init(d.severity == .error ? .warning : .note, "DBML line \(d.line): \(d.message)"))
            }
            if let p = parsed.project, let t = p.databaseType, t.lowercased() != "postgresql", t.lowercased() != "postgres" {
                note("project database_type is \(t); the database is written as postgres and column types are kept as they are")
            }
            for s in parsed.stickyNotes { warn("sticky note '\(s.name)' is not carried over (Schematic has no sticky notes)") }
            if sourceHasRecords() { warn("Records (sample data) are not carried over") }
            ignoredSettingsNote()

            var out = Out()
            if let p = parsed.project, p.note != nil {
                out.open("project" + (p.name.isEmpty ? "" : " " + Schm.name(p.name))) { o in
                    if let n = p.note { Schm.noteLines(n).forEach { o.line($0) } }
                }
                out.blank()
            }
            out.open("postgres \(Schm.name(db))") { o in body(&o) }
            groupsAndDone(&out)

            var text = out.text
            // Positions
            var result: [String: [String: CGPoint]]?
            if let positions, !positions.isEmpty {
                var main: [String: CGPoint] = [:]
                var missing = 0
                for (id, point) in positions {
                    if let new = tableName[id] { main[new] = point } else { missing += 1 }
                }
                if missing > 0 { note("\(missing) stored table position(s) belong to tables that are not in the file; skipped") }
                if !main.isEmpty { result = ["main": main] }
            }
            text = text.isEmpty ? "\n" : text
            validate(text, into: &report)
            return ConversionResult(text: text, report: report, positions: result, style: nil)
        }

        func sourceHasRecords() -> Bool {
            source.range(of: #"(?im)^\s*records\b"#, options: .regularExpression) != nil
        }

        /// Settings DBMLKit does not read at all.
        mutating func ignoredSettingsNote() {
            let rx = try? NSRegularExpression(pattern: #"(?im)^\s*(?:\w[\w. ]*\s+[\w()., \[\]]+\s*)?\[[^\]\n]*\b(check|collate|generated)\b"#)
            if let rx, rx.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) != nil {
                warn("column settings DBMLKit does not read (check, collate, generated) are not carried over")
            }
        }

        // MARK: database body

        mutating func body(_ o: inout Out) {
            // Enums first, with schema'd names flattened.
            var enumNames = Uniquer()
            for e in parsed.enums {
                var n = e.name
                if e.schema != nil {
                    let bare = enumNames.claim(n)
                    // Keep `status` for the first one; qualified duplicates get `schema_status`.
                    n = bare.renamed ? "\(e.schema!)_\(e.name)" : n
                    if bare.renamed { _ = enumNames.claim(n) }
                    if bare.renamed || e.schema != nil { note("enum \(e.id) is written as `\(n)`: Schematic enums have no schema") }
                } else {
                    let r = enumNames.claim(n)
                    if r.renamed { note("duplicate enum \(e.id) renamed to \(r.name)"); n = r.name }
                }
                enumName[e.id] = n
            }
            for e in parsed.enums {
                let n = enumName[e.id]!
                o.open("enum \(Schm.name(n))") { o in
                    var seen = Set<String>()
                    for v in e.values {
                        guard seen.insert(v.name).inserted else { warn("enum \(e.id): duplicate value \(v.name) skipped"); continue }
                        o.line(Schm.name(v.name) + (v.note.map { " [note: \(Schm.string($0))]" } ?? ""))
                    }
                }
                o.blank()
            }

            // Which refs go inline on a column.
            var inline: [String: [Int]] = [:]  // "tableID\0column" -> ref indexes
            var standalone: [Int] = []
            for (i, r) in parsed.refs.enumerated() {
                if canInline(r) { inline["\(r.from.tableID)\u{0}\(r.from.columns[0])", default: []].append(i) }
                else { standalone.append(i) }
            }

            for t in parsed.tables {
                table(t, inline: inline, &o)
                o.blank()
            }

            if !standalone.isEmpty {
                for i in standalone { standaloneRef(parsed.refs[i], &o) }
            }
        }

        func canInline(_ r: DBMLKit.Ref) -> Bool {
            guard r.name == nil, r.onDelete == nil, r.onUpdate == nil, r.color == nil,
                  r.from.columns.count == 1, r.to.columns.count == 1,
                  (r.from.cardinality == .many && r.to.cardinality == .one) || (r.from.cardinality == .one && r.to.cardinality == .one),
                  let t = parsed.table(id: r.from.tableID), t.columnIndex(named: r.from.columns[0]) != nil,
                  let target = parsed.table(id: r.to.tableID), target.columnIndex(named: r.to.columns[0]) != nil
            else { return false }
            // The text must name the exact column of the exact table; names are case-insensitive in DBML.
            return t.columns.contains { $0.name == r.from.columns[0] } && target.columns.contains { $0.name == r.to.columns[0] }
        }

        func op(_ r: DBMLKit.Ref) -> String {
            switch (r.from.cardinality, r.to.cardinality) {
            case (.many, .one): ">"
            case (.one, .many): "<"
            case (.many, .many): "<>"
            case (.one, .one): "-"
            }
        }

        func endpoint(_ e: DBMLKit.RefEndpoint) -> String {
            let cols = e.columns.map(Schm.columnName)
            return path(e.tableID) + "." + (cols.count == 1 ? cols[0] : "(" + cols.joined(separator: ", ") + ")")
        }

        mutating func standaloneRef(_ r: DBMLKit.Ref, _ o: inout Out) {
            var s = "ref" + (r.name.map { " " + Schm.name($0) } ?? "") + ": \(endpoint(r.from)) \(op(r)) \(endpoint(r.to))"
            var settings: [String] = []
            if let d = r.onDelete { settings.append("delete: \(word(d))") }
            if let u = r.onUpdate { settings.append("update: \(word(u))") }
            if let c = r.color { if let h = Schm.color(c) { settings.append("color: \(h)") } else { warn("ref color \(c) is not a hex color; skipped") } }
            if !settings.isEmpty { s += " [" + settings.joined(separator: ", ") + "]" }
            o.line(s)
            checkOptional(r)
        }

        /// DBML's `?` marks an optional relationship; Schematic derives that from the foreign key's nullability.
        mutating func checkOptional(_ r: DBMLKit.Ref) {
            guard r.from.isOptional || r.to.isOptional else { return }
            let child = r.child
            guard let t = parsed.table(id: child.tableID) else { return }
            let required = child.columns.compactMap { t.columnIndex(named: $0) }.map { t.columns[$0] }.filter { $0.isNotNull || $0.isPrimaryKey }
            if !required.isEmpty {
                note("ref \(endpointText(r)): marked optional, but \(required.map(\.name).joined(separator: ", ")) is not null, so it is required in the result")
            }
        }

        func endpointText(_ r: DBMLKit.Ref) -> String {
            "\(r.from.tableID).\(r.from.columns.joined(separator: ",")) -> \(r.to.tableID).\(r.to.columns.joined(separator: ","))"
        }

        /// A value written bare: `cascade`, `set null`.
        func word(_ s: String) -> String { s.lowercased() }

        mutating func table(_ t: DBMLKit.Table, inline: [String: [Int]], _ o: inout Out) {
            let parts = [t.schema, t.name].compactMap { $0 }
            let id = parts.joined(separator: ".")
            tableName["\(t.id)"] = "\(db).\(id)"
            var head = "table " + parts.map(Schm.name).joined(separator: ".")
            var settings: [String] = []
            if let c = t.headerColor {
                if let h = Schm.color(c) { settings.append("color: \(h)") } else { warn("table \(t.displayName): headercolor \(c) is not a hex color; skipped") }
            }
            if !settings.isEmpty { head += " [" + settings.joined(separator: ", ") + "]" }

            // Primary key by index: composite keys are written as an index, not as `pk` on each column.
            var pkByIndex = Set<String>()
            var dropIndex = Set<Int>()
            for (i, ix) in t.indexes.enumerated() where ix.isPrimaryKey {
                if ix.columns.count >= 2 { ix.columns.forEach { pkByIndex.insert($0) } }
                else if ix.name == nil, ix.note == nil, ix.type == nil, !ix.columns.contains(where: { $0.hasPrefix("`") }) { dropIndex.insert(i) }
            }

            o.open(head) { o in
                var cols = Uniquer()
                for c in t.columns {
                    let r = cols.claim(c.name)
                    if r.renamed { note("table \(t.displayName): duplicate column \(c.name) renamed to \(r.name)") }
                    var s: [String] = []
                    if pkByIndex.contains(c.name) { s.append("not null") }
                    else if c.isPrimaryKey { s.append("pk") }
                    else if c.isNotNull { s.append("not null") }
                    if c.isUnique { s.append("unique") }
                    if c.isIncrement { s.append("increment") }
                    if let d = c.defaultValue { s.append("default: \(defaultValue(d, t, c))") }
                    for i in inline["\(t.id)\u{0}\(c.name)"] ?? [] {
                        let ref = parsed.refs[i]
                        s.append("ref: \(op(ref)) \(path(ref.to.tableID)).\(Schm.columnName(ref.to.columns[0]))")
                        checkOptional(ref)
                    }
                    if let n = c.note { s.append("note: \(Schm.string(n))") }
                    o.line(Schm.columnName(r.name) + " " + type(c.type) + (s.isEmpty ? "" : " [" + s.joined(separator: ", ") + "]"))
                }
                let kept = t.indexes.enumerated().filter { !dropIndex.contains($0.offset) }.map(\.element)
                if !kept.isEmpty {
                    if !t.columns.isEmpty { o.blank() }
                    o.open("indexes") { o in for ix in kept { index(ix, t, &o) } }
                }
                if let n = t.note {
                    if !t.columns.isEmpty || !kept.isEmpty { o.blank() }
                    Schm.noteLines(n).forEach { o.line($0) }
                }
            }
        }

        mutating func index(_ ix: DBMLKit.Index, _ t: DBMLKit.Table, _ o: inout Out) {
            let cols = ix.columns.map { $0.hasPrefix("`") ? $0 : Schm.columnName($0) }
            var s = cols.count == 1 ? cols[0] : "(" + cols.joined(separator: ", ") + ")"
            var settings: [String] = []
            if ix.isPrimaryKey { settings.append("pk") }
            if ix.isUnique { settings.append("unique") }
            if let n = ix.name { settings.append("name: \(Schm.string(n))") }
            if let ty = ix.type { settings.append("type: \(Schm.isBareIdentifier(ty) ? ty : Schm.string(ty))") }
            if let n = ix.note { settings.append("note: \(Schm.string(n))") }
            if !settings.isEmpty { s += " [" + settings.joined(separator: ", ") + "]" }
            o.line(s)
        }

        /// The column type; enum names are rewritten to the flattened ones.
        func type(_ t: String) -> String {
            var base = t, suffix = ""
            while base.hasSuffix("[]") { base.removeLast(2); suffix += "[]" }
            if let n = enumName[base], n != base { return Schm.name(n) + suffix }
            return t
        }

        /// DBML default text: `'str'`, `` `expr` ``, or a bare number / keyword.
        mutating func defaultValue(_ d: String, _ t: DBMLKit.Table, _ c: DBMLKit.Column) -> String {
            if d.count >= 2, d.hasPrefix("'"), d.hasSuffix("'") { return Schm.string(String(d.dropFirst().dropLast())) }
            if d.hasPrefix("`") { return d }
            let lower = d.lowercased()
            if ["true", "false", "null"].contains(lower) { return lower }
            if Double(d) != nil, d.range(of: #"^-?\d+(\.\d+)?$"#, options: .regularExpression) != nil { return d }
            note("table \(t.displayName).\(c.name): default \(d) is written as an expression `\(d)`")
            return "`\(d.replacingOccurrences(of: "`", with: "'"))`"
        }

        // MARK: groups

        mutating func groupsAndDone(_ out: inout Out) {
            var names = Uniquer()
            for g in parsed.groups {
                let r = names.claim(g.name)
                if r.renamed { note("duplicate group \(g.name) renamed to \(r.name)") }
                out.blank()
                var settings: [String] = []
                if let c = g.color {
                    if let h = Schm.color(c) { settings.append("color: \(h)") } else { warn("group \(g.name): color \(c) is not a hex color; skipped") }
                }
                if let n = g.note { settings.append("note: \(Schm.string(n))") }
                let head = "group \(Schm.name(r.name))" + (settings.isEmpty ? "" : " [" + settings.joined(separator: ", ") + "]")
                let members = g.tableIDs.map(path)
                out.open(head) { o in members.forEach { o.line($0) } }
            }
        }
    }
}
