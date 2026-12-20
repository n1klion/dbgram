// Small edits of a `.schm` source: rename a table or a column, change a column's type. Not part of schematic-core.
//
// An edit is a list of replaced spans, so the rest of the file stays byte for byte the same. The result is parsed
// again before it is returned: an edit that would add a diagnostic or change what another name means is refused.

public enum SchemaEdit: Equatable, Sendable {
    /// Renames a table-like object by id. An inline embed is named by its field, so its field is renamed.
    case renameTable(id: String, to: String)
    case renameColumn(table: String, column: String, to: String)
    case changeType(table: String, column: String, to: String)
}

/// One replaced piece of the source.
public struct TextEdit: Equatable, Sendable {
    public var span: Span
    public var text: String
}

/// Why an edit was refused, in words for the user.
public struct EditError: Error, Equatable, Sendable {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }
}

public struct EditResult: Equatable, Sendable {
    public var source: String
    /// Sorted by position.
    public var edits: [TextEdit]
    /// Old id -> new id of every table whose id changed, with the inline embeds inside a renamed one.
    public var renamedTables: [String: String]
}

extension Schema {
    public var hasSyntaxErrors: Bool {
        diagnostics.contains { $0.code == "syntax" }
    }

    /// The types a column of this table can have: enums and embeds of its database, then the engine's own types.
    public func typeChoices(forTable id: String) -> [String] {
        guard let t = table(id) else { return [] }
        let engine = databases[t.database].engine
        var names: [String] = []
        if engine != .clickHouse { names += enums.filter { $0.database == t.database }.map(\.name) }
        if engine == .mongoDb {
            names += tables.filter { $0.database == t.database && $0.kind == .embed && $0.owner == nil }.map(\.name)
        }
        var seen = Set<String>()
        return (names.filter(isBareName) + typeNames(engine)).filter { seen.insert($0).inserted }
    }
}

public func applyEdit(_ edit: SchemaEdit, to src: String) throws(EditError) -> EditResult {
    let before = References(src)
    let schema = before.schema
    if schema.hasSyntaxErrors { throw EditError("The file has syntax errors. Fix them before editing on the diagram.") }
    switch edit {
    case .renameTable(let id, let name):
        let t = try before.tableIndex(id)
        let table = schema.tables[t]
        if let owner = table.owner {
            return try before.rename(.column(owner.table, owner.column), to: name)
        }
        return try before.rename(.table(t), to: name)
    case .renameColumn(let id, let column, let name):
        return try before.rename(try before.column(id, column), to: name)
    case .changeType(let id, let column, let type):
        return try before.changeType(try before.column(id, column), to: type)
    }
}

/// What a rename changes: one named thing of the schema, by index.
private enum Named: Equatable {
    case schema(String)
    case table(Int)
    case column(Int, Int)
}

/// A path written in the source and what it points at.
private struct Reference {
    var path: PathRef
    /// Nil when it points at nothing (already reported) or is `*` or `db.*`.
    var target: Target?

    struct Target: Equatable {
        var table: Int
        /// The columns written in the path; empty for a path that names only a table.
        var columns: [Int]
    }

    /// How many of the segments name the table.
    var tableSegments: Int {
        target?.columns.isEmpty == false ? path.segs.count - 1 : path.segs.count
    }
}

/// A parsed source with every path in it, resolved the way `Resolve.swift` does.
private struct References {
    let source: [UInt8]
    let schema: Schema
    let all: [Reference]

    init(_ src: String) {
        self.init(Array(src.utf8), src)
    }

    init(_ bytes: [UInt8], _ src: String) {
        source = bytes
        let schema = parse(src)
        self.schema = schema
        let names = Names(schema)
        var lowerer = Lowerer(src, [])
        lowerer.file(parseSyntax(src).stmts)

        var all: [Reference] = []
        func add(_ path: PathRef, _ ctx: Int?, columns: Bool) {
            all.append(Reference(path: path, target: Self.target(schema, names, path.segs, ctx, columns: columns)))
        }
        for r in lowerer.refs {
            if case .path(let left) = r.left { add(left, r.ctx, columns: true) }
            add(r.right, r.ctx, columns: true)
        }
        for l in lowerer.lineage {
            let ctx = schema.tables[l.table].database
            for path in l.sources { add(path, ctx, columns: false) }
            if let target = l.target { add(target, ctx, columns: false) }
        }
        for m in lowerer.members {
            for path in m.paths { add(path, m.ctx, columns: false) }
        }
        self.all = all
    }

    private static func target(
        _ schema: Schema, _ names: Names, _ segs: [Seg], _ ctx: Int?, columns: Bool
    ) -> Reference.Target? {
        func table(_ name: [String]) -> Int? {
            if case .found(let t) = names.table(schema, name, ctx) { return t }
            return nil
        }
        var name: [String] = []
        for seg in segs {
            switch seg {
            case .name(let n): name.append(n)
            case .star: return nil
            case .columns(let list):
                guard let t = table(name) else { return nil }
                let found = list.compactMap { schema.tables[t].column($0.name) }
                return found.count == list.count ? Reference.Target(table: t, columns: found) : nil
            }
        }
        if columns, name.count > 1, let t = table(name.dropLast()), let c = schema.tables[t].column(name[name.count - 1]) {
            return Reference.Target(table: t, columns: [c])
        }
        return table(name).map { Reference.Target(table: $0, columns: []) }
    }

    // ---- lookup --------------------------------------------------------------------------------------------

    func tableIndex(_ id: String) throws(EditError) -> Int {
        guard let t = schema.tableIndex(id) else { throw EditError("There is no table `\(id)` in the file.") }
        if schema.tables[(t + 1)...].contains(where: { $0.id == id }) {
            throw EditError("`\(id)` is defined twice. Fix that in the file first.")
        }
        return t
    }

    func column(_ id: String, _ name: String) throws(EditError) -> Named {
        let t = try tableIndex(id)
        let columns = schema.tables[t].columns
        guard let c = schema.tables[t].column(name) else { throw EditError("`\(id)` has no column `\(name)`.") }
        if columns[(c + 1)...].contains(where: { $0.name == name }) {
            throw EditError("Column `\(name)` is defined twice in `\(id)`. Fix that in the file first.")
        }
        return .column(t, c)
    }

    /// The parts of a table's local name: `billing`, `invoices`, or the collection and the fields of an inline embed.
    private func nameParts(_ table: Int) -> [(what: Named, name: String)] {
        let t = schema.tables[table]
        if let owner = t.owner {
            return nameParts(owner.table)
                + [(.column(owner.table, owner.column), schema.tables[owner.table].columns[owner.column].name)]
        }
        return (t.schema.map { [(.schema($0), $0)] } ?? []) + [(.table(table), t.name)]
    }

    /// Spans of the names written inside `span`, in order.
    private func nameSpans(_ span: Span) -> [Span] {
        lex(bytes: Array(source[span.range])).tokens
            .filter { $0.kind == .ident || $0.kind == .quotedIdent }
            .map { Span(start: $0.span.start + span.start, end: $0.span.end + span.start) }
    }

    // ---- rename --------------------------------------------------------------------------------------------

    func rename(_ what: Named, to newName: String) throws(EditError) -> EditResult {
        let name = newName.trimmingSpaces()
        let text: String
        var edits: [TextEdit] = []
        switch what {
        case .schema:
            return unchanged
        case .table(let t):
            let table = schema.tables[t]
            if name == table.name { return unchanged }
            try checkTableName(name, table)
            text = isBareName(name) ? name : quotedName(name)
            edits += nameSpans(table.nameSpan).suffix(1).map { TextEdit(span: $0, text: text) }
            if table.kind == .embed { edits += embedTypeEdits(t, text) }
        case .column(let t, let c):
            let table = schema.tables[t]
            let column = table.columns[c]
            if name == column.name { return unchanged }
            try checkName(name)
            if table.column(name) != nil { throw EditError("`\(table.id)` already has a column `\(name)`.") }
            text = isBareName(name) && !statementWords.contains(name.asciiLowercased()) ? name : quotedName(name)
            edits.append(TextEdit(span: column.nameSpan, text: text))
            for part in table.indexes.flatMap(\.columns) where !part.isExpression && part.expr == column.name {
                edits += nameSpans(part.span).prefix(1).map { TextEdit(span: $0, text: text) }
            }
        }
        for r in all { edits += pathEdits(r, what, text) }
        return try finishRename(edits)
    }

    private var unchanged: EditResult {
        EditResult(source: String(decoding: source, as: UTF8.self), edits: [], renamedTables: [:])
    }

    private func checkName(_ name: String) throws(EditError) {
        if name.isEmpty { throw EditError("The name can't be empty.") }
        if name.unicodeScalars.contains(where: { $0 == "\"" || $0 == "\\" || $0.properties.generalCategory == .control }) {
            throw EditError("A name can't contain quotes, backslashes or line breaks.")
        }
    }

    private func checkTableName(_ name: String, _ table: Table) throws(EditError) {
        try checkName(name)
        let database = schema.databases[table.database]
        if database.engine == .postgres, name.utf8.contains(UInt8(ascii: ".")) {
            throw EditError("A table name can't contain `.`. Type the name without its schema.")
        }
        if table.kind == .embed {
            if !isBareName(name) { throw EditError("The name of an embed can only have letters, digits and `_`: fields use it as their type.") }
            if isMongoType(name) { throw EditError("`\(name)` is the name of a built-in type.") }
        }
        let id = "\(database.name)." + (table.schema.map { "\($0)." } ?? "") + name
        if schema.table(id) != nil { throw EditError("`\(id)` already exists.") }
    }

    /// Fields typed with a named embed: `Address`, `Address[]`, `app.Address`.
    private func embedTypeEdits(_ embed: Int, _ text: String) -> [TextEdit] {
        let id = schema.tables[embed].id
        return schema.tables.flatMap(\.columns)
            .filter { $0.embed == embed || ($0.embed == nil && $0.ty.name == id) }
            .flatMap { nameSpans($0.ty.span).suffix(1) }
            .map { TextEdit(span: $0, text: text) }
    }

    private func pathEdits(_ r: Reference, _ what: Named, _ text: String) -> [TextEdit] {
        guard let target = r.target else { return [] }
        var edits: [TextEdit] = []
        let spans = nameSpans(r.path.span)

        let parts = nameParts(target.table)
        if let changed = parts.firstIndex(where: { $0.what == what }) {
            let written = r.path.segs.prefix(r.tableSegments).map { seg -> String in
                if case .name(let n) = seg { n } else { "" }
            }
            if written.suffix(parts.count) == parts.map(\.name)[...] {
                edits.append(TextEdit(span: spans[written.count - parts.count + changed], text: text))
            } else if let first = written.indices.last(where: {
                written[$0...].joined(separator: ".") == schema.tables[target.table].localName
            }) {
                // Written with other quotes than the name has (`"a.b"` for `a.b`): write that part anew.
                let names = parts.indices.map { $0 == changed ? text : quoteIfNeeded(parts[$0].name) }
                edits.append(TextEdit(span: spans[first].to(spans[written.count - 1]), text: names.joined(separator: ".")))
            }
        }

        for (i, c) in target.columns.enumerated() where what == .column(target.table, c) {
            if case .columns(let list)? = r.path.segs.last {
                edits.append(TextEdit(span: list[i].span, text: text))
            } else {
                edits += spans.suffix(1).map { TextEdit(span: $0, text: text) }
            }
        }
        return edits
    }

    /// Applies the edits and adds the database to every path that would now point at something else.
    private func finishRename(_ edits: [TextEdit]) throws(EditError) -> EditResult {
        var edits = edits
        var after = splice(edits)
        let moved = all.indices.filter { i in
            all[i].target != nil && (!after.all.indices.contains(i) || after.all[i].target != all[i].target)
        }
        if !moved.isEmpty {
            for i in moved {
                let database = schema.databases[schema.tables[all[i].target!.table].database].name
                let start = all[i].path.span.start
                edits.append(TextEdit(span: Span(start: start, end: start), text: quoteIfNeeded(database) + "."))
            }
            after = splice(edits)
        }
        try checkDiagnostics(after.schema)
        let conflict = EditError("Another name in the file would change its meaning. Pick a different name.")
        guard after.schema.tables.count == schema.tables.count, after.all.count == all.count else { throw conflict }
        for (old, new) in zip(all, after.all) where old.target != nil && old.target != new.target { throw conflict }
        for (old, new) in zip(schema.tables, after.schema.tables) {
            guard old.columns.count == new.columns.count else { throw conflict }
            for (a, b) in zip(old.columns, new.columns) {
                if a.embed != nil && a.embed != b.embed || a.enumType != nil && a.enumType != b.enumType { throw conflict }
            }
        }
        return result(edits, after)
    }

    // ---- types ---------------------------------------------------------------------------------------------

    func changeType(_ what: Named, to newType: String) throws(EditError) -> EditResult {
        guard case .column(let t, let c) = what else { return unchanged }
        let column = schema.tables[t].columns[c]
        if let embed = column.embed, schema.tables[embed].owner != nil {
            throw EditError("`\(column.name)` holds an inline document, so its type can't be changed here.")
        }
        let text = newType.trimmingSpaces()
        if text.isEmpty { throw EditError("The type can't be empty.") }
        if text == column.ty.text { return unchanged }
        let tree = parseSyntax(text)
        guard tree.diagnostics.isEmpty, tree.comments.isEmpty, !text.utf8.contains(0x0A), !text.utf8.contains(UInt8(ascii: ";")),
            tree.stmts.count == 1, tree.stmts[0].settings == nil, tree.stmts[0].body == nil
        else {
            throw EditError("`\(text)` is not a type.")
        }
        let edit =
            column.ty.name.isEmpty
            ? TextEdit(span: Span(start: column.nameSpan.end, end: column.nameSpan.end), text: " " + text)
            : TextEdit(span: column.ty.span, text: text)
        let after = splice([edit])
        try checkDiagnostics(after.schema)
        guard after.schema.tables.map(\.id) == schema.tables.map(\.id),
            after.schema.tables.map({ $0.columns.map(\.name) }) == schema.tables.map({ $0.columns.map(\.name) })
        else {
            throw EditError("`\(text)` is not a type.")
        }
        return result([edit], after)
    }

    // ---- result --------------------------------------------------------------------------------------------

    private func splice(_ edits: [TextEdit]) -> References {
        var out: [UInt8] = []
        out.reserveCapacity(source.count + 64)
        var at = 0
        for e in sorted(edits) {
            out.append(contentsOf: source[at..<e.span.range.lowerBound])
            out.append(contentsOf: e.text.utf8)
            at = e.span.range.upperBound
        }
        out.append(contentsOf: source[at...])
        return References(out, String(decoding: out, as: UTF8.self))
    }

    private func sorted(_ edits: [TextEdit]) -> [TextEdit] {
        edits.sorted { ($0.span.start, $0.span.end) < ($1.span.start, $1.span.end) }
    }

    private func result(_ edits: [TextEdit], _ after: References) -> EditResult {
        var renamed: [String: String] = [:]
        for (old, new) in zip(schema.tables, after.schema.tables) where old.id != new.id { renamed[old.id] = new.id }
        return EditResult(source: String(decoding: after.source, as: UTF8.self), edits: sorted(edits), renamedTables: renamed)
    }

    /// Refuses a result with more diagnostics of any kind than the file has now.
    private func checkDiagnostics(_ after: Schema) throws(EditError) {
        var known: [String: Int] = [:]
        for d in schema.diagnostics { known[d.code, default: 0] += 1 }
        for (code, list) in Dictionary(grouping: after.diagnostics, by: \.code) where list.count > known[code, default: 0] {
            let old = Set(schema.diagnostics.map(\.message))
            let new = list.first { !old.contains($0.message) } ?? list[0]
            throw EditError("This would add a problem to the file: \(new.message).")
        }
    }
}

// ---- names -------------------------------------------------------------------------------------------------

/// Words that start a statement inside a table body; a column of that name is quoted.
private let statementWords: Set<String> = ["note", "indexes", "as", "ref"]

/// Whether a name can be written without quotes.
private func isBareName(_ name: String) -> Bool {
    let tokens = lex(name)
    return tokens.diagnostics.isEmpty && tokens.comments.isEmpty && tokens.tokens.count == 2
        && tokens.tokens[0].kind == .ident && tokens.tokens[0].span.range.count == name.utf8.count
}

private func quotedName(_ name: String) -> String { "\"\(name)\"" }

private func quoteIfNeeded(_ name: String) -> String {
    isBareName(name) ? name : "\"" + name.replacingBytes([(0x5C, "\\\\"), (0x22, "\\\"")]) + "\""
}

extension String {
    fileprivate func trimmingSpaces() -> String {
        var s = unicodeScalars[...]
        while let first = s.first, first.properties.isWhitespace { s.removeFirst() }
        while let last = s.last, last.properties.isWhitespace { s.removeLast() }
        return String(s)
    }
}
