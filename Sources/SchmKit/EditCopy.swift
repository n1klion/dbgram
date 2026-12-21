// Copying fields and tables out of a `.schm` source, and pasting them into this file or another one.
// Not part of schematic-core.

/// Fields or tables copied out of a file, as they are written there.
public struct SchemaClip: Equatable, Sendable, Codable {
    public enum Kind: String, Equatable, Sendable, Codable {
        case field
        case tables
    }

    public struct Item: Equatable, Sendable, Codable {
        public var name: String
        /// The PostgreSQL schema written before the name of a table.
        public var schema: String?
        /// As written, without the indentation of its first line.
        public var text: String
        /// With the database in front of every path, for another database.
        public var qualifiedText: String
        /// Where the name is, in bytes; the same in both texts.
        public var nameStart: Int
        public var nameEnd: Int
        /// Named embeds used as types: another database needs them too.
        public var embedTypes: [String]
        public var isEmbed: Bool
    }

    public var kind: Kind
    public var engine: Engine
    public var database: String
    public var items: [Item]

    public init(kind: Kind, engine: Engine, database: String, items: [Item]) {
        self.kind = kind
        self.engine = engine
        self.database = database
        self.items = items
    }

    /// What goes to the clipboard as text.
    public var text: String { items.map(\.text).joined(separator: "\n\n") }
}

/// A field with everything inside it. Nil for the `_id` of a collection.
public func copyField(_ column: String, of table: String, in src: String) -> SchemaClip? {
    let r = References(src)
    guard !r.schema.hasSyntaxErrors, let t = r.schema.tableIndex(table), let c = r.schema.tables[t].column(column) else { return nil }
    let owner = r.schema.tables[t], field = owner.columns[c]
    if r.schema.isFixed(field, in: owner) { return nil }
    let database = r.schema.databases[owner.database]
    return SchemaClip(kind: .field, engine: database.engine, database: database.name,
                      items: [r.clipItem(field.span, name: field.nameSpan, field.name, schema: nil, isEmbed: false)])
}

/// Tables with their fields, indexes and settings, in the order of the file.
public func copyTables(_ ids: [String], in src: String) -> SchemaClip? {
    let r = References(src)
    guard !r.schema.hasSyntaxErrors else { return nil }
    let tables = Set(ids.compactMap { r.schema.tableIndex($0) }).sorted().filter { r.schema.tables[$0].owner == nil }
    guard let first = tables.first, tables.allSatisfy({ r.schema.tables[$0].database == r.schema.tables[first].database }) else { return nil }
    let database = r.schema.databases[r.schema.tables[first].database]
    let items = tables.compactMap { t -> SchemaClip.Item? in
        let table = r.schema.tables[t]
        guard let name = r.nameSpans(table.nameSpan).last else { return nil }
        return r.clipItem(table.span, name: name, table.name, schema: table.schema, isEmbed: table.kind == .embed)
    }
    return items.count == tables.count ? SchemaClip(kind: .tables, engine: database.engine, database: database.name, items: items) : nil
}

extension References {
    func clipItem(_ span: Span, name: Span, _ text: String, schema: String?, isEmbed: Bool) -> SchemaClip.Item {
        let inside = { (s: Span) in span.start <= s.start && s.end <= span.end }
        var prefixes: [(at: Int, text: String)] = []
        for r in all where inside(r.path.span) {
            guard let target = r.target, r.tableSegments <= nameParts(target.table).count else { continue }
            let database = self.schema.databases[self.schema.tables[target.table].database].name
            prefixes.append((Int(r.path.span.start), quoteIfNeeded(database) + "."))
        }
        let embeds = self.schema.tables.flatMap(\.columns).filter { inside($0.span) }.compactMap { c in
            c.embed.flatMap { e in self.schema.tables[e].owner == nil ? self.schema.tables[e].name : nil }
        }
        let base = indent(span)
        func written(_ inserts: [(at: Int, text: String)]) -> String {
            var out: [UInt8] = []
            var at = Int(span.start)
            for p in inserts.sorted(by: { $0.at < $1.at }) {
                out += source[at..<p.at]
                out += Array(p.text.utf8)
                at = p.at
            }
            out += source[at..<Int(span.end)]
            let lines = String(decoding: out.filter { $0 != 0x0D }, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
            return lines.enumerated().map { i, line in i > 0 && line.hasPrefix(base) ? String(line.dropFirst(base.count)) : String(line) }
                .joined(separator: "\n")
        }
        return SchemaClip.Item(
            name: text, schema: schema, text: written([]), qualifiedText: written(prefixes),
            nameStart: Int(name.start - span.start), nameEnd: Int(name.end - span.start),
            embedTypes: Array(Set(embeds)).sorted(), isEmbed: isEmbed)
    }

    // ---- pasting -----------------------------------------------------------------------------------------------

    func paste(field clip: SchemaClip, into t: Int, after: String?) throws(EditError) -> EditResult {
        guard clip.kind == .field, let item = clip.items.first else { return unchanged }
        let table = schema.tables[t], database = schema.databases[table.database]
        try checkPaste(clip, into: table.database)
        let name = Self.copyName(item.name, style: nameStyles[database.engine] ?? .any) { table.column($0) != nil }
        try checkColumnName(name, table)
        let lines = written(item, clip, in: database, name: columnText(name))
        guard let stmt = statement(table.span) else { throw conflict }
        let anchor = (after.flatMap { table.column($0) } ?? table.columns.indices.last).flatMap { statement(table.columns[$0].span) }
        let edit: TextEdit
        if let body = stmt.body {
            edit = insertion(into: body, of: stmt, after: anchor, blankLine: false) { indent, _ in lines.map { $0.isEmpty ? $0 : indent + $0 } }
        } else {
            let outer = indent(stmt.span)
            let inner = outer + unit(outer)
            let text = lines.map { $0.isEmpty ? $0 : inner + $0 }.joined(separator: newline)
            edit = TextEdit(span: Span(start: stmt.span.end, end: stmt.span.end), text: " {\(newline)\(text)\(newline)\(outer)}")
        }
        let after = splice([edit])
        try checkDiagnostics(after.schema)
        guard let t2 = after.schema.tableIndex(table.id), let c2 = after.schema.tables[t2].column(name) else { throw conflict }
        let column = ColumnKey(table: t2, column: c2)
        if Contents(after.schema, without: after.owned(by: [column]), columns: [column]) != Contents(schema) { throw conflict }
        var r = result([edit], after)
        r.pasted = [name]
        return r
    }

    func paste(tables clip: SchemaClip, into databaseName: String) throws(EditError) -> EditResult {
        guard clip.kind == .tables, !clip.items.isEmpty else { return unchanged }
        guard let d = schema.databases.firstIndex(where: { $0.name == databaseName }) else {
            throw EditError("There is no database `\(databaseName)` in the file.")
        }
        let database = schema.databases[d]
        try checkPaste(clip, into: d)
        var taken = Set(schema.tables.map(\.id)), ids: [String] = [], lines: [String] = []
        for item in clip.items {
            let prefix = "\(database.name)." + (item.schema.map { "\($0)." } ?? "")
            let name = Self.copyName(item.name, style: .snakeCase) { taken.contains(prefix + $0) }
            if let problem = tableNameProblem(name, engine: database.engine) { throw EditError(problem) }
            taken.insert(prefix + name)
            ids.append(prefix + name)
            if !lines.isEmpty { lines.append("") }
            lines += written(item, clip, in: database, name: quoteIfNeeded(name))
        }
        guard let stmt = statement(database.span), let body = stmt.body else { throw conflict }
        let edit = insertion(into: body, of: stmt, after: body.stmts.last, blankLine: true) { indent, _ in
            lines.map { $0.isEmpty ? $0 : indent + $0 }
        }
        let after = splice([edit])
        try checkDiagnostics(after.schema)
        let new = ids.compactMap { after.schema.tableIndex($0) }
        guard new.count == ids.count else { throw conflict }
        if Contents(after.schema, without: after.owned(by: [], tables: Set(new)), columns: []) != Contents(schema) { throw conflict }
        var r = result([edit], after)
        r.pasted = ids
        r.newTable = ids.first
        return r
    }

    /// The same kind of database, and the named embeds the items use as types.
    private func checkPaste(_ clip: SchemaClip, into d: Int) throws(EditError) {
        let database = schema.databases[d]
        if clip.engine != database.engine {
            throw EditError("These come from \(clip.engine.title) and can't go into a \(database.engine.title) database.")
        }
        guard clip.database != database.name else { return }
        let pasted = Set(clip.items.filter(\.isEmbed).map(\.name))
        for name in clip.items.flatMap(\.embedTypes) where !pasted.contains(name) {
            if !schema.tables.contains(where: { $0.database == d && $0.kind == .embed && $0.owner == nil && $0.name == name }) {
                throw EditError("`\(name)` is described in \(clip.database), not in \(database.name). Copy `\(name)` there first.")
            }
        }
    }

    /// The lines of an item with its new name; with the database in front of its paths in another database.
    private func written(_ item: SchemaClip.Item, _ clip: SchemaClip, in database: Database, name: String) -> [String] {
        var bytes = Array((clip.database == database.name ? item.text : item.qualifiedText).utf8)
        bytes.replaceSubrange(item.nameStart..<item.nameEnd, with: Array(name.utf8))
        return String(decoding: bytes, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// The name, or the first free `name_copy`, `name_copy2`, … in the style of the database.
    static func copyName(_ name: String, style: NameStyle, isTaken: (String) -> Bool) -> String {
        if !isTaken(name) { return name }
        let word = switch style {
            case .camelCase: "Copy"
            case .kebabCase: "-copy"
            case .any, .snakeCase: "_copy"
            }
        var n = 1
        while isTaken(name + word + (n == 1 ? "" : "\(n)")) { n += 1 }
        return name + word + (n == 1 ? "" : "\(n)")
    }

    /// Tables, and the documents inside them or inside these columns, at any depth.
    func owned(by columns: Set<ColumnKey>, tables: Set<Int> = []) -> Set<Int> {
        var found = tables
        var grew = true
        while grew {
            grew = false
            for (i, t) in schema.tables.enumerated() where !found.contains(i) {
                if let o = t.owner, found.contains(o.table) || columns.contains(ColumnKey(table: o.table, column: o.column)) {
                    found.insert(i)
                    grew = true
                }
            }
        }
        return found
    }
}

extension Contents {
    /// Everything but what was pasted.
    init(_ s: Schema, without tables: Set<Int>, columns: Set<ColumnKey>) {
        func kept(_ e: Endpoint) -> Bool {
            !tables.contains(e.table) && !e.columns.contains { columns.contains(ColumnKey(table: e.table, column: $0)) }
        }
        self.tables = s.tables.indices.filter { !tables.contains($0) }.map { t in
            let names = s.tables[t].columns.indices.filter { !columns.contains(ColumnKey(table: t, column: $0)) }.map { s.tables[t].columns[$0].name }
            return "\(s.tables[t].id) (\(names.joined(separator: ", ")))"
        }.sorted()
        members = (s.groups.map(\.tables) + s.diagrams.map(\.tables)).map { list in
            list.filter { !tables.contains($0) }.map { s.tables[$0] }.filter { $0.kind != .embed }.map(\.id).sorted()
        }
        for r in s.refs where kept(r.from) && kept(r.to) { refs[Self.text(r, s), default: 0] += 1 }
    }
}

extension Engine {
    var title: String {
        switch self {
        case .postgres: "PostgreSQL"
        case .mongoDb: "MongoDB"
        case .clickHouse: "ClickHouse"
        }
    }
}
