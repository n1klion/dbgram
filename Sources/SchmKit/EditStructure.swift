// Edits that add or remove something: tables, columns and relationships. Names and types are in `Edit.swift`.
//
// Every result is compared with what the edit should leave: the same tables, relationships, groups and diagrams,
// plus or minus the ones it is about.

/// A relationship to write: `from op to`.
public struct RefSpec: Equatable, Sendable {
    public struct End: Equatable, Sendable {
        /// Table id.
        public var table: String
        public var columns: [String]

        public init(table: String, columns: [String]) {
            self.table = table
            self.columns = columns
        }
    }

    public var from: End
    public var op: Op
    public var to: End

    public init(from: End, op: Op, to: End) {
        self.from = from
        self.op = op
        self.to = to
    }
}

extension Schema {
    /// The `_id` of a collection: MongoDB always has it, first, so it can't be renamed, retyped or removed.
    public func isFixed(_ column: Column, in table: Table) -> Bool {
        table.kind == .collection && column.name == "_id"
    }
}

extension Schema {
    /// The relationship two connected columns most likely mean: many to one, with the key on the "one" side
    /// whichever way it was drawn, and one to one between two keys.
    public func refSpec(connecting a: RefSpec.End, with b: RefSpec.End) -> RefSpec {
        func isKey(_ e: RefSpec.End) -> Bool {
            guard let t = table(e.table) else { return false }
            let key = t.primaryKey().map { t.columns[$0].name }
            return !key.isEmpty && key == e.columns
        }
        switch (isKey(a), isKey(b)) {
        case (true, true): return RefSpec(from: a, op: .minus, to: b)
        case (true, false): return RefSpec(from: b, op: .gt, to: a)
        default: return RefSpec(from: a, op: .gt, to: b)
        }
    }
}

private struct ColumnKey: Hashable {
    var table: Int
    var column: Int
}

/// Everything an edit must leave as it was, with ids instead of indexes.
struct Contents: Equatable {
    var tables: [String]
    var refs: [String: Int] = [:]
    /// Without embeds: they follow the fields that hold them in and out of groups and diagrams.
    var members: [[String]]

    init(_ s: Schema) {
        tables = s.tables.map(Self.text).sorted()
        members = (s.groups.map(\.tables) + s.diagrams.map(\.tables)).map { list in
            list.map { s.tables[$0] }.filter { $0.kind != .embed }.map(\.id).sorted()
        }
        for r in s.refs { refs[Self.text(r, s), default: 0] += 1 }
    }

    static func text(_ t: Table) -> String { "\(t.id) (\(t.columns.map(\.name).joined(separator: ", ")))" }

    static func text(_ r: Ref, _ s: Schema) -> String {
        func end(_ e: Endpoint) -> String {
            let t = s.tables[e.table]
            return "\(t.id) (\(e.columns.map { t.columns[$0].name }.joined(separator: ", "))) \(e.cardinality)"
        }
        return "\(r.kind) \(end(r.from)) \(end(r.to))"
    }

    mutating func add(_ ref: Ref, _ s: Schema) { refs[Self.text(ref, s), default: 0] += 1 }

    mutating func remove(_ ref: Ref, _ s: Schema) { remove(Self.text(ref, s)) }

    private mutating func remove(_ key: String) { refs[key] = refs[key].flatMap { $0 > 1 ? $0 - 1 : nil } }

    private static func embedding(_ field: String, isArray: Bool, _ document: String, in table: String) -> String {
        "\(RefKind.embedding) \(table) (\(field)) \(Cardinality.one) \(document) () \(isArray ? Cardinality.many : .one)"
    }

    /// An empty inline document in a field.
    mutating func addDocument(_ field: String, isArray: Bool, in table: String) {
        let id = "\(table).\(field)"
        tables = (tables + ["\(id) ()"]).sorted()
        holdDocument(field, isArray: isArray, id, in: table)
    }

    mutating func holdDocument(_ field: String, isArray: Bool, _ document: String, in table: String) {
        refs[Self.embedding(field, isArray: isArray, document, in: table), default: 0] += 1
    }

    /// The field no longer holds this named document, which stays in the file.
    mutating func removeDocument(_ field: String, isArray: Bool, _ document: String, in table: String) {
        remove(Self.embedding(field, isArray: isArray, document, in: table))
    }
}

extension References {
    var conflict: EditError { EditError("This would change the meaning of another name in the file, so it can't be done here.") }

    // ---- color -----------------------------------------------------------------------------------------------

    func setColor(_ color: String?, of t: Int) throws(EditError) -> EditResult {
        let table = schema.tables[t]
        if table.owner != nil { throw EditError("An inline document has the color of its collection.") }
        if let color {
            let tokens = lex(color)
            guard tokens.diagnostics.isEmpty, tokens.comments.isEmpty, tokens.tokens.map(\.kind) == [.color, .eof] else {
                throw EditError("`\(color)` is not a color. Write it like `#3b82f6`.")
            }
        }
        guard let stmt = statement(table.span) else { throw conflict }
        let old = stmt.settings?.items.filter { ["color", "headercolor"].contains(normKey($0.key)) } ?? []
        let edits: [TextEdit]
        if let color {
            if let value = old.last?.value?.last {
                edits = [TextEdit(span: value.span, text: color)]
            } else if let last = stmt.settings?.items.last {
                edits = [TextEdit(span: Span(start: last.span.end, end: last.span.end), text: ", color: \(color)")]
            } else {
                let end = stmt.terms.last?.span.end ?? table.nameSpan.end
                edits = [TextEdit(span: Span(start: end, end: end), text: " [color: \(color)]")]
            }
        } else {
            edits = cuts(Set(old.map(\.span)))
        }
        if edits.isEmpty || color == table.color { return unchanged }
        let after = splice(edits)
        try checkDiagnostics(after.schema)
        guard after.schema.table(table.id)?.color == color, Contents(after.schema) == Contents(schema) else { throw conflict }
        return result(edits, after)
    }

    // ---- adding tables and columns ---------------------------------------------------------------------------

    func addTable(_ newName: String, in databaseName: String) throws(EditError) -> EditResult {
        guard let d = schema.databases.firstIndex(where: { $0.name == databaseName }) else {
            throw EditError("There is no database `\(databaseName)` in the file.")
        }
        let database = schema.databases[d]
        var parts = [newName.trimmingSpaces()]
        if database.engine == .postgres, parts[0].utf8.contains(UInt8(ascii: ".")) {
            parts = parts[0].split(separator: ".", omittingEmptySubsequences: false).map { String($0).trimmingSpaces() }
            if parts.count > 2 { throw EditError("Write the name as `table` or `schema.table`: only one `.` is allowed.") }
        }
        for part in parts { if let problem = fieldNameProblem(part, engine: database.engine) { throw EditError(problem) } }
        let local = parts.count == 2 && parts[0] == "public" ? parts[1] : parts.joined(separator: ".")
        let id = "\(database.name).\(local)"
        if schema.table(id) != nil { throw EditError("`\(id)` already exists.") }

        guard let stmt = statement(database.span), let body = stmt.body else { throw conflict }
        let name = parts.map(quoteIfNeeded).joined(separator: ".")
        let (head, column) =
            switch database.engine {
            case .postgres: ("table \(name)", "id bigint [pk]")
            case .mongoDb: ("collection \(name)", "_id ObjectId [pk]")
            case .clickHouse: ("table \(name) [engine: MergeTree, order_by: `id`]", "id UInt64")
            }
        let edit = insertion(into: body, of: stmt, after: body.stmts.last, blankLine: true) { indent, unit in
            ["\(indent)\(head) {", "\(indent)\(unit)\(column)", "\(indent)}"]
        }
        var r = try finishAdding([edit]) { contents in
            let columnName = column.prefix { $0 != " " }
            contents.tables = (contents.tables + ["\(id) (\(columnName))"]).sorted()
        }
        r.newTable = id
        return r
    }

    func addColumn(_ newName: String, _ newType: String, required: Bool, to t: Int) throws(EditError) -> EditResult {
        let table = schema.tables[t]
        let name = newName.trimmingSpaces(), type = newType.trimmingSpaces()
        try checkColumnName(name, table)
        try checkTypeText(type)
        guard let stmt = statement(table.span) else { throw conflict }

        let isId = table.kind == .collection && name == "_id"
        let object = isId ? nil : objectType(type, in: t)
        let settings = isId ? " [pk]" : required ? " [not null]" : ""
        let text = columnText(name) + (object ?? " \(type)") + settings + (object == nil ? "" : " {}")
        let edit: TextEdit
        if isId, let first = table.columns.first {
            let start = first.span.start
            let gap = isFirstOnLine(first.span) ? newline + indent(first.span) : ", "
            edit = TextEdit(span: Span(start: start, end: start), text: text + gap)
        } else if let last = table.columns.last, !isFirstOnLine(last.span) {
            edit = TextEdit(span: Span(start: last.span.end, end: last.span.end), text: ", " + text)
        } else if let body = stmt.body {
            let last = table.columns.last.flatMap { c in body.stmts.first { $0.span == c.span } }
            edit = insertion(into: body, of: stmt, after: last, blankLine: false) { indent, _ in [indent + text] }
        } else {
            let outer = indent(stmt.span)
            let inner = outer + unit(outer)
            edit = TextEdit(span: Span(start: stmt.span.end, end: stmt.span.end), text: " {\(newline)\(inner)\(text)\(newline)\(outer)}")
        }
        let columns = table.columns.map(\.name)
        var r = try finishAdding([edit]) { contents in
            let old = "\(table.id) (\(columns.joined(separator: ", ")))"
            let new = "\(table.id) (\((isId ? [name] + columns : columns + [name]).joined(separator: ", ")))"
            contents.tables = contents.tables.map { $0 == old ? new : $0 }.sorted()
            if let object { contents.addDocument(name, isArray: !object.isEmpty, in: table.id) }
            let element = ElementType(type, engine: .mongoDb)
            if object == nil, let embed = schema.tables.first(where: { $0.database == table.database && $0.kind == .embed && $0.owner == nil && $0.name == element.name }) {
                contents.holdDocument(name, isArray: element.isArray, embed.id, in: table.id)
            }
        }
        if object != nil { r.newTable = "\(table.id).\(name)" }
        return r
    }

    /// How a MongoDB field that holds a document is written before its body: nothing, or ` object[]` for an array.
    /// Nil for other types. Without a body `object` is only the name of a type, and fields have nowhere to go.
    func objectType(_ text: String, in t: Int) -> String? {
        guard schema.databases[schema.tables[t].database].engine == .mongoDb else { return nil }
        switch text.asciiLowercased() {
        case "object": return ""
        case "object[]": return " object[]"
        default: return nil
        }
    }

    /// Makes the document of a field an array of documents, or the other way round. Its fields stay.
    func changeArray(_ t: Int, _ c: Int, _ object: String) throws(EditError) -> EditResult {
        let table = schema.tables[t], column = table.columns[c]
        let wasArray = column.ty.arrayDims > 0, isArray = !object.isEmpty
        if wasArray == isArray { return unchanged }
        let edit = TextEdit(span: Span(start: column.nameSpan.end, end: max(column.nameSpan.end, column.ty.span.end)), text: object)
        let id = "\(table.id).\(column.name)"
        return try finishAdding([edit]) { contents in
            contents.removeDocument(column.name, isArray: wasArray, id, in: table.id)
            contents.holdDocument(column.name, isArray: isArray, id, in: table.id)
        }
    }

    /// Gives a field another type in place of its document, when that has no fields to lose.
    func removeDocument(_ t: Int, _ c: Int, _ type: String) throws(EditError) -> EditResult {
        let table = schema.tables[t], column = table.columns[c]
        guard let stmt = statement(column.span), let body = stmt.body else { throw conflict }
        try checkTypeText(type)
        var gone = Set(column.embed.map { [$0] } ?? [])
        for (i, nested) in schema.tables.enumerated() where nested.owner.map({ gone.contains($0.table) }) == true { gone.insert(i) }
        try checkUnused(gone, [ColumnKey(table: t, column: c)])
        let refs = schema.refs.filter { gone.contains($0.from.table) || gone.contains($0.to.table) }
        let ids = Set(gone.map { schema.tables[$0].id })
        let end = stmt.settings?.span.end ?? stmt.terms.last?.span.end ?? column.nameSpan.end
        let outside = refs.filter { $0.kind == .reference && !(body.span.start <= $0.span.start && $0.span.end <= body.span.end) }
        let edits = [
            TextEdit(span: Span(start: column.nameSpan.end, end: max(column.nameSpan.end, column.ty.span.end)), text: " " + type),
            TextEdit(span: Span(start: end, end: body.span.end), text: ""),
        ] + cuts(Set(outside.map(\.span)))
        let after = splice(edits)
        try checkDiagnostics(after.schema)
        var expected = Contents(schema)
        for r in refs { expected.remove(r, schema) }
        expected.tables.removeAll { t in ids.contains { t.hasPrefix("\($0) (") } }
        if Contents(after.schema) != expected { throw conflict }
        return result(edits, after)
    }

    /// Gives a field an empty document in place of its type.
    func makeDocument(_ t: Int, _ c: Int, _ object: String) throws(EditError) -> EditResult {
        let table = schema.tables[t], column = table.columns[c]
        let typeEnd = column.ty.name.isEmpty ? column.nameSpan.end : column.ty.span.end
        let edits = [
            TextEdit(span: Span(start: column.nameSpan.end, end: typeEnd), text: object),
            TextEdit(span: Span(start: column.span.end, end: column.span.end), text: " {}"),
        ]
        var r = try finishAdding(edits) { contents in
            if let embed = column.embed { contents.removeDocument(column.name, isArray: column.ty.arrayDims > 0, schema.tables[embed].id, in: table.id) }
            contents.addDocument(column.name, isArray: !object.isEmpty, in: table.id)
        }
        r.newTable = "\(table.id).\(column.name)"
        return r
    }

    /// Like a rename, a new name can take over a short path that meant another table: such paths get their database.
    private func finishAdding(_ edits: [TextEdit], _ expect: (inout Contents) -> Void) throws(EditError) -> EditResult {
        func meaning(_ r: References, _ target: Reference.Target?) -> [String]? {
            target.map { t in [r.schema.tables[t.table].id] + t.columns.map { r.schema.tables[t.table].columns[$0].name } }
        }
        var edits = edits
        var after = splice(edits)
        let moved = all.indices.filter { i in
            all[i].target != nil && (!after.all.indices.contains(i) || meaning(after, after.all[i].target) != meaning(self, all[i].target))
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
        var expected = Contents(schema)
        expect(&expected)
        var found = Contents(after.schema)
        // A new table joins every `*` and `db.*`.
        found.members = expected.members.count == found.members.count ? expected.members : found.members
        if found != expected { throw conflict }
        return result(edits, after)
    }

    // ---- removing tables and columns -------------------------------------------------------------------------

    func remove(tables: Set<Int>) throws(EditError) -> EditResult {
        // An inline document is removed with the field that holds it.
        let owners = tables.compactMap { schema.tables[$0].owner }.map { ColumnKey(table: $0.table, column: $0.column) }
        return try remove(tables: tables.filter { schema.tables[$0].owner == nil }, columns: Set(owners))
    }

    func remove(column c: Int, of t: Int) throws(EditError) -> EditResult {
        try checkNotFixed(t, c)
        return try remove(tables: [], columns: [ColumnKey(table: t, column: c)])
    }

    private func remove(tables: Set<Int>, columns: Set<ColumnKey>) throws(EditError) -> EditResult {
        var gone = tables
        for (i, t) in schema.tables.enumerated() {
            if let o = t.owner, gone.contains(o.table) || columns.contains(ColumnKey(table: o.table, column: o.column)) { gone.insert(i) }
        }
        try checkUnused(gone, columns)

        func touches(_ e: Endpoint) -> Bool {
            gone.contains(e.table) || e.columns.contains { columns.contains(ColumnKey(table: e.table, column: $0)) }
        }
        var spans = Set(tables.map { schema.tables[$0].span } + columns.map { schema.tables[$0.table].columns[$0.column].span })
        let refs = schema.refs.filter { touches($0.from) || touches($0.to) }
        spans.formUnion(refs.filter { $0.kind == .reference }.map(\.span))
        for key in columns {
            let name = schema.tables[key.table].columns[key.column].name
            for index in schema.tables[key.table].indexes where index.columns.contains(where: { !$0.isExpression && $0.expr == name }) {
                spans.insert(index.span)
            }
        }
        for r in all.suffix(pending.members.reduce(0) { $0 + $1.paths.count }) {
            if let target = r.target, gone.contains(target.table) { spans.insert(r.path.span) }
        }

        var expected = Contents(schema)
        for r in refs { expected.remove(r, schema) }
        expected.tables = schema.tables.enumerated().filter { !gone.contains($0.offset) }.map { i, t in
            let left = t.columns.indices.filter { !columns.contains(ColumnKey(table: i, column: $0)) }.map { t.columns[$0].name }
            return "\(t.id) (\(left.joined(separator: ", ")))"
        }.sorted()
        let ids = Set(gone.map { schema.tables[$0].id })
        expected.members = expected.members.map { $0.filter { !ids.contains($0) } }
        return try finishRemoving(spans, expected)
    }

    private func checkUnused(_ gone: Set<Int>, _ columns: Set<ColumnKey>) throws(EditError) {
        for (i, t) in schema.tables.enumerated() where !gone.contains(i) {
            for (j, c) in t.columns.enumerated() where !columns.contains(ColumnKey(table: i, column: j)) {
                if let e = c.embed, gone.contains(e) {
                    throw EditError("`\(schema.tables[e].id)` is the type of `\(t.id).\(c.name)`. Change or remove that field first.")
                }
            }
        }
        for r in schema.refs where r.kind == .lineage && gone.contains(r.from.table) != gone.contains(r.to.table) {
            let view = pending.lineage.contains { $0.table == r.to.table && $0.sources.contains { $0.span == r.span } } ? r.to.table : r.from.table
            if gone.contains(view) { continue }
            let table = view == r.to.table ? r.from.table : r.to.table
            throw EditError("The view `\(schema.tables[view].id)` uses `\(schema.tables[table].id)`. Remove the view first, or both together.")
        }
    }

    private func finishRemoving(_ spans: Set<Span>, _ expected: Contents) throws(EditError) -> EditResult {
        let edits = cuts(spans)
        let after = splice(edits)
        try checkDiagnostics(after.schema)
        if Contents(after.schema) != expected { throw conflict }
        return result(edits, after)
    }

    // ---- relationships ---------------------------------------------------------------------------------------

    private func reference(_ i: Int) throws(EditError) -> (ref: Ref, pending: PendingRef) {
        guard schema.refs.indices.contains(i) else { throw EditError("There is no relationship to change.") }
        let ref = schema.refs[i]
        switch ref.kind {
        case .embedding: throw EditError("This is a document stored in a field. Change or remove the field instead.")
        case .lineage: throw EditError("This comes from the `from` and `to` settings of a view. Change them in the file.")
        case .reference: break
        }
        guard let p = pending.refs.first(where: { $0.span == ref.span }) else { throw conflict }
        return (ref, p)
    }

    func removeRef(_ i: Int) throws(EditError) -> EditResult {
        let ref = try reference(i).ref
        var expected = Contents(schema)
        expected.remove(ref, schema)
        return try finishRemoving([ref.span], expected)
    }

    func addRef(_ spec: RefSpec) throws(EditError) -> EditResult {
        let new = try resolved(spec, replacing: nil)
        guard new.from.columns.count == 1 else { throw EditError("A new relationship connects one column with one column.") }
        var expected = Contents(schema)
        expected.add(new, schema)
        return try finishRef(expected) { qualified in [inlineRef(new, spec.op, qualified)] }
    }

    func changeRef(_ i: Int, to spec: RefSpec) throws(EditError) -> EditResult {
        let (old, p) = try reference(i)
        let new = try resolved(spec, replacing: i)
        if Contents.text(new, schema) == Contents.text(old, schema) { return unchanged }
        var expected = Contents(schema)
        expected.remove(old, schema)
        expected.add(new, schema)

        func sameEnd(_ a: Endpoint, _ b: Endpoint) -> Bool { a.table == b.table && a.columns == b.columns }
        if case .column = p.left, !sameEnd(old.from, new.from) {
            guard new.from.columns.count == 1 else { throw EditError("This relationship starts at one column.") }
            return try finishRef(expected) { qualified in cuts([old.span]) + [inlineRef(new, spec.op, qualified)] }
        }
        let start = Int(p.span.start)
        let before = lex(bytes: Array(source[start..<Int(p.right.span.start)])).tokens.last { $0.kind != .newline && $0.kind != .eof }
        guard let op = before?.span else { throw conflict }
        return try finishRef(expected) { qualified in
            var edits = [TextEdit(span: Span(Int(op.start) + start, Int(op.end) + start), text: spec.op.asString)]
            if case .path(let left) = p.left, !sameEnd(old.from, new.from) {
                edits.append(TextEdit(span: left.span, text: path(new.from, from: p.ctx, qualified)))
            }
            if !sameEnd(old.to, new.to) {
                edits.append(TextEdit(span: p.right.span, text: path(new.to, from: p.ctx, qualified)))
            }
            return edits
        }
    }

    /// The relationship a spec describes, checked against the schema.
    private func resolved(_ spec: RefSpec, replacing: Int?) throws(EditError) -> Ref {
        func end(_ e: RefSpec.End, _ cardinality: Cardinality) throws(EditError) -> Endpoint {
            let t = try tableIndex(e.table)
            var columns: [Int] = []
            for name in e.columns {
                guard case .column(_, let c) = try column(e.table, name) else { continue }
                columns.append(c)
            }
            return Endpoint(table: t, columns: columns, cardinality: cardinality)
        }
        let cardinalities: (Cardinality, Cardinality) =
            switch spec.op {
            case .gt: (.many, .one)
            case .lt: (.one, .many)
            case .minus: (.one, .one)
            case .ltGt, .eq: (.many, .many)
            }
        let from = try end(spec.from, cardinalities.0), to = try end(spec.to, cardinalities.1)
        if from.columns.isEmpty || from.columns.count != to.columns.count { throw EditError("Both sides need the same number of columns.") }
        func same(_ a: Endpoint, _ b: Endpoint) -> Bool { a.table == b.table && a.columns == b.columns }
        if same(from, to) { throw EditError("A column can't reference itself.") }
        for (i, r) in schema.refs.enumerated() where i != replacing && r.kind == .reference {
            if same(r.from, from) && same(r.to, to) || same(r.from, to) && same(r.to, from) {
                throw EditError("These columns already have a relationship.")
            }
        }
        return Ref(kind: .reference, name: nil, from: from, to: to, crossDatabase: false, optional: false, span: Span(0, 0))
    }

    /// Tries the short path first; a path that means something else without its database gets it.
    private func finishRef(_ expected: Contents, _ edits: (_ qualified: Bool) -> [TextEdit]) throws(EditError) -> EditResult {
        for qualified in [false, true] {
            let list = edits(qualified)
            let after = splice(list)
            if Contents(after.schema) == expected {
                try checkDiagnostics(after.schema)
                return result(list, after)
            }
        }
        throw conflict
    }

    /// `ref: > users.id` in the settings of the column on the left side.
    private func inlineRef(_ ref: Ref, _ op: Op, _ qualified: Bool) -> TextEdit {
        let table = schema.tables[ref.from.table], column = table.columns[ref.from.columns[0]]
        let text = "ref: \(op.asString) \(path(ref.to, from: table.database, qualified))"
        let stmt = statement(column.span)
        if let last = stmt?.settings?.items.last {
            return TextEdit(span: Span(start: last.span.end, end: last.span.end), text: ", " + text)
        }
        let end = stmt?.terms.last?.span.end ?? column.nameSpan.end
        return TextEdit(span: Span(start: end, end: end), text: " [\(text)]")
    }

    private func path(_ end: Endpoint, from ctx: Int?, _ qualified: Bool) -> String {
        let table = schema.tables[end.table]
        var parts = nameParts(end.table).map { quoteIfNeeded($0.name) }
        if qualified || ctx != table.database { parts.insert(quoteIfNeeded(schema.databases[table.database].name), at: 0) }
        let columns = end.columns.map { quoteIfNeeded(table.columns[$0].name) }
        return (parts + [columns.count == 1 ? columns[0] : "(\(columns.joined(separator: ", ")))"]).joined(separator: ".")
    }

    // ---- text ------------------------------------------------------------------------------------------------

    private var newline: String { source.contains(0x0D) ? "\r\n" : "\n" }

    func isBlank(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0D }

    func skipBlanks(_ at: Int) -> Int {
        var i = at
        while i < source.count, isBlank(source[i]) { i += 1 }
        return i
    }

    func lineStart(_ at: Int) -> Int {
        var i = at
        while i > 0, source[i - 1] != 0x0A { i -= 1 }
        return i
    }

    /// The end of the line when only blanks, commas and a comment follow; nil when something else does.
    func lineEnd(_ at: Int, skippingComma: Bool = false) -> Int? {
        var i = skipBlanks(at)
        if skippingComma, i < source.count, source[i] == UInt8(ascii: ",") { i = skipBlanks(i + 1) }
        if i + 1 < source.count, source[i] == UInt8(ascii: "/"), source[i + 1] == UInt8(ascii: "/") {
            while i < source.count, source[i] != 0x0A { i += 1 }
        }
        return i == source.count || source[i] == 0x0A ? i : nil
    }

    func isFirstOnLine(_ span: Span) -> Bool {
        source[lineStart(Int(span.start))..<Int(span.start)].allSatisfy(isBlank)
    }

    private func indent(_ span: Span) -> String {
        let start = lineStart(Int(span.start))
        return String(decoding: source[start..<skipBlanks(start)], as: UTF8.self)
    }

    private func unit(_ indent: String) -> String { indent.contains("\t") ? "\t" : "  " }

    /// The statement written at exactly this span.
    func statement(_ span: Span) -> Stmt? {
        var list = stmts
        while let s = list.first(where: { $0.span.start <= span.start && span.end <= $0.span.end }) {
            if s.span == span { return s }
            list = s.body?.stmts ?? []
        }
        return nil
    }

    /// New lines in a body: after a statement, or at its start.
    private func insertion(
        into body: Body, of owner: Stmt, after last: Stmt?, blankLine: Bool, _ lines: (_ indent: String, _ unit: String) -> [String]
    ) -> TextEdit {
        let outer = indent(owner.span)
        let indent = last.flatMap { isFirstOnLine($0.span) ? self.indent($0.span) : nil } ?? outer + unit(outer)
        let at = Int(last?.span.end ?? body.span.start + 1)
        var text = newline + lines(indent, unit(indent)).joined(separator: newline)
        if blankLine, last != nil { text = newline + text }
        if var end = lineEnd(at, skippingComma: last != nil) {
            while end > at, source[end - 1] == 0x0D { end -= 1 }
            return TextEdit(span: Span(end, end), text: text)
        }
        return TextEdit(span: Span(at, skipBlanks(at)), text: text + newline + outer)
    }

    /// Cuts statements and settings out, with the commas, lines and brackets that were only there for them.
    func cuts(_ spans: Set<Span>) -> [TextEdit] {
        var found: [(range: Range<Int>, hasComma: Bool)] = []

        func cut(_ span: Span) {
            let end = skipBlanks(Int(span.end))
            if end < source.count, source[end] == UInt8(ascii: ",") {
                found.append((Int(span.start)..<skipBlanks(end + 1), true))
            } else {
                found.append((span.range, false))
            }
        }
        func visit(_ stmts: [Stmt]) {
            for s in stmts {
                if spans.contains(s.span) { cut(s.span); continue }
                if let settings = s.settings {
                    let items = settings.items.filter { spans.contains($0.span) }
                    if !items.isEmpty, items.count == settings.items.count {
                        var start = Int(settings.span.start)
                        while start > 0, isBlank(source[start - 1]) { start -= 1 }
                        found.append((start..<Int(settings.span.end), false))
                    } else {
                        items.forEach { cut($0.span) }
                    }
                }
                guard let body = s.body else { continue }
                let isBlock = s.terms.first?.isKeyword("indexes") == true || s.terms.first?.isKeyword("ref") == true
                if isBlock, !body.stmts.isEmpty, body.stmts.allSatisfy({ spans.contains($0.span) }) { cut(s.span) } else { visit(body.stmts) }
            }
        }
        visit(stmts)

        var merged: [(range: Range<Int>, hasComma: Bool)] = []
        for c in found.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            if let last = merged.last, c.range.lowerBound <= skipBreaks(last.range.upperBound) {
                merged[merged.count - 1] = (last.range.lowerBound..<max(last.range.upperBound, c.range.upperBound), c.hasComma)
            } else {
                merged.append(c)
            }
        }
        return merged.map { c in
            let range = tidied(c.range, hasComma: c.hasComma)
            return TextEdit(span: Span(range.lowerBound, range.upperBound), text: "")
        }
    }

    private func skipBreaks(_ at: Int) -> Int {
        var i = at
        while i < source.count, isBlank(source[i]) || source[i] == 0x0A { i += 1 }
        return i
    }

    private func tidied(_ range: Range<Int>, hasComma: Bool) -> Range<Int> {
        var start = range.lowerBound, end = range.upperBound
        // The last item of a list: the comma before it goes too.
        let next = skipBreaks(end)
        if !hasComma, next < source.count, source[next] == UInt8(ascii: "}") || source[next] == UInt8(ascii: "]") {
            var i = start
            while i > 0, isBlank(source[i - 1]) || source[i - 1] == 0x0A { i -= 1 }
            if i > 0, source[i - 1] == UInt8(ascii: ",") { return i - 1..<end }
        }
        let line = lineStart(start)
        guard source[line..<start].allSatisfy(isBlank) else {
            if skipBlanks(end) == source.count || source[skipBlanks(end)] == 0x0A {
                while start > 0, source[start - 1] == 0x20 || source[start - 1] == 0x09 { start -= 1 }
            }
            return start..<end
        }
        guard let eol = lineEnd(end) else { return start..<end }
        start = line
        end = min(eol + 1, source.count)
        // Two blank lines, or one before a `}`, would be left where the statement was.
        let after = skipBlanks(end)
        if start > 0, after < source.count, source[after] == 0x0A || source[after] == UInt8(ascii: "}") {
            let previous = lineStart(start - 1)
            if source[previous..<start - 1].allSatisfy(isBlank) { start = previous }
        }
        return start..<end
    }
}
