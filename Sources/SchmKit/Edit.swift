// Small edits of a `.schm` source: renames and types here, adding and removing in `EditStructure.swift`.
// Not part of schematic-core.
//
// An edit is a list of replaced spans, so the rest of the file stays byte for byte the same. The result is parsed
// again before it is returned: an edit that would add a diagnostic or change what another name means is refused.

public enum SchemaEdit: Equatable, Sendable {
    /// Renames a table-like object by id. An inline embed is named by its field, so its field is renamed.
    case renameTable(id: String, to: String)
    case renameColumn(table: String, column: String, to: String)
    case changeType(table: String, column: String, to: String)
    /// Sets the header color (`#3b82f6`), or removes it.
    case setColor(table: String, to: String?)
    /// Adds a table (a collection in MongoDB) with a primary key at the end of a database.
    case addTable(database: String, name: String)
    /// Removes tables with the relationships, group and diagram entries that name them.
    case removeTables([String])
    case addColumn(table: String, name: String, type: String, required: Bool = false)
    /// Removes a column with its relationships and indexes.
    case removeColumn(table: String, column: String)
    case setRequired(table: String, column: String, to: Bool)
    /// Sets or removes the note of a table (`column` is nil) or a column.
    case setNote(table: String, column: String?, to: String?)
    /// Puts a column in front of another one of the same table, or last.
    case moveColumn(table: String, column: String, before: String?)
    case addRef(RefSpec)
    /// Changes or removes a relationship by its index in `Schema.refs`.
    case changeRef(Int, to: RefSpec)
    case removeRef(Int)
    /// Puts a copied field into a table or object: after `after`, or last. A taken name gets `_copy`.
    case pasteField(SchemaClip, into: String, after: String?)
    /// Puts copied tables at the end of a database. A taken name gets `_copy`.
    case pasteTables(SchemaClip, into: String)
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
    /// Id of the table the edit made: with `addTable`, or a document in a field with the type `object`.
    public var newTable: String?
    /// The names of pasted fields, or the ids of pasted tables.
    public var pasted: [String] = []
}

extension Schema {
    public var hasSyntaxErrors: Bool {
        diagnostics.contains { $0.code == "syntax" }
    }

    /// The types a column of this table can have: `types`, or all of the engine's, then enums and embeds of its database.
    public func typeChoices(forTable id: String, types: [String]? = nil) -> [String] {
        guard let t = table(id) else { return [] }
        let engine = databases[t.database].engine
        var names: [String] = []
        if engine != .clickHouse { names += enums.filter { $0.database == t.database }.map(\.name) }
        if engine == .mongoDb {
            names += tables.filter { $0.database == t.database && $0.kind == .embed && $0.owner == nil }.map(\.name)
        }
        var seen = Set<String>()
        return ((types ?? typeNames(engine)) + names.filter(isBareName)).filter { seen.insert($0).inserted }
    }
}

/// A type as the editor shows it: what it is, and whether a column holds many of them.
public struct ElementType: Equatable, Sendable {
    public var name: String
    public var isArray: Bool

    public init(name: String, isArray: Bool) {
        self.name = name
        self.isArray = isArray
    }

    /// Reads `String[]`, and `Array(String)` in ClickHouse.
    public init(_ text: String, engine: Engine) {
        let text = text.trimmingSpaces()
        if engine == .clickHouse, text.hasPrefix("Array("), text.hasSuffix(")") {
            self.init(name: String(text.dropFirst(6).dropLast()), isArray: true)
        } else if text.hasSuffix("[]") {
            self.init(name: String(text.dropLast(2)).trimmingSpaces(), isArray: true)
        } else {
            self.init(name: text, isArray: false)
        }
    }

    public func text(engine: Engine) -> String {
        if !isArray || name.isEmpty { return name }
        return engine == .clickHouse ? "Array(\(name))" : "\(name)[]"
    }
}

/// How the words of a field name are joined. `any` only asks for Latin letters, digits and `_`.
public enum NameStyle: String, CaseIterable, Sendable, Codable {
    case any
    case snakeCase = "snake_case"
    case camelCase
    case kebabCase = "kebab-case"

    public var title: String {
        switch self {
        case .any: "Any"
        case .snakeCase: "snake_case"
        case .camelCase: "camelCase"
        case .kebabCase: "kebab-case"
        }
    }
}

/// Why a new field name is not allowed in a database of `engine`, or nil when it is: Latin letters and digits joined
/// as `style` asks, not starting with a digit, and at most 63 bytes in PostgreSQL.
public func fieldNameProblem(_ name: String, engine: Engine, style: NameStyle = .any) -> String? {
    if name.isEmpty { return "The name can't be empty." }
    let bytes = Array(name.utf8)
    let isLower = { (c: UInt8) in c >= 0x61 && c <= 0x7A }
    let isUpper = { (c: UInt8) in c >= 0x41 && c <= 0x5A }
    let isDigit = { (c: UInt8) in c >= 0x30 && c <= 0x39 }
    let underscore = UInt8(ascii: "_"), dash = UInt8(ascii: "-")
    let isWord = { (c: UInt8) in isLower(c) || isUpper(c) || isDigit(c) }
    let separator = style == .kebabCase ? "-" : "_"
    var wrong: [Character] = []
    for c in name where !(c.isASCII && (c.isLetter || c.isNumber || String(c) == separator || c == "_")) && !wrong.contains(c) {
        wrong.append(c)
    }
    if !wrong.isEmpty {
        let list = wrong.map { $0 == " " ? "a space" : "`\($0)`" }.joined(separator: ", ")
        if wrong.allSatisfy(\.isLetter) {
            return "\(list) \(wrong.count == 1 ? "isn't a Latin letter" : "aren't Latin letters"): switch the keyboard to English."
        }
        return "A name can only have Latin letters, digits and `\(separator)`, not \(list)."
    }
    guard let first = bytes.first(where: { $0 != underscore }) else { return "A name needs a letter or a digit." }
    if isDigit(first) { return "A name can't start with a digit." }
    let body = Array(bytes.drop { $0 == underscore })
    func joined(by separator: UInt8) -> Bool {
        isLower(body[0]) && body.last != separator && body.allSatisfy { isLower($0) || isDigit($0) || $0 == separator }
            && !zip(body, body.dropFirst()).contains { $0 == separator && $1 == separator }
    }
    switch style {
    case .any: break
    case .snakeCase:
        if !joined(by: underscore) { return "Write the name in snake_case: lowercase words joined by `_`, like `created_at`." }
    case .camelCase:
        if !isLower(body[0]) || !body.allSatisfy(isWord) { return "Write the name in camelCase: words without separators, like `createdAt`." }
    case .kebabCase:
        if body.count != bytes.count || !joined(by: dash) { return "Write the name in kebab-case: lowercase words joined by `-`, like `created-at`." }
    }
    if engine == .postgres, bytes.count > 63 { return "A PostgreSQL name can have at most 63 characters." }
    return nil
}

/// Why a new table or collection name is not allowed in a database of `engine`, or nil when it is. PostgreSQL takes
/// `table` or `schema.table`; each part follows the rule of field names.
public func tableNameProblem(_ name: String, engine: Engine) -> String? {
    guard engine == .postgres, name.utf8.contains(UInt8(ascii: ".")) else { return fieldNameProblem(name, engine: engine) }
    let parts = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    if parts.count > 2 { return "Write the name as `table` or `schema.table`: only one `.` is allowed." }
    return parts.lazy.compactMap { fieldNameProblem($0, engine: engine) }.first
}

/// `nameStyles` says how new field names are written in each kind of database; `any` where it has none.
public func applyEdit(_ edit: SchemaEdit, to src: String, nameStyles: [Engine: NameStyle] = [:]) throws(EditError) -> EditResult {
    var before = References(src)
    before.nameStyles = nameStyles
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
    case .setColor(let id, let color): return try before.setColor(color, of: try before.tableIndex(id))
    case .addTable(let database, let name): return try before.addTable(name, in: database)
    case .removeTables(let ids):
        var tables = Set<Int>()
        for id in ids { tables.insert(try before.tableIndex(id)) }
        return try before.remove(tables: tables)
    case .addColumn(let id, let name, let type, let required):
        return try before.addColumn(name, type, required: required, to: try before.tableIndex(id))
    case .removeColumn(let id, let column):
        guard case .column(let t, let c) = try before.column(id, column) else { return before.unchanged }
        return try before.remove(column: c, of: t)
    case .setRequired(let id, let column, let required):
        guard case .column(let t, let c) = try before.column(id, column) else { return before.unchanged }
        return try before.setRequired(required, t, c)
    case .setNote(let id, let column, let note):
        guard let column else { return try before.setNote(note, try before.tableIndex(id), nil) }
        guard case .column(let t, let c) = try before.column(id, column) else { return before.unchanged }
        return try before.setNote(note, t, c)
    case .moveColumn(let id, let column, let target):
        guard case .column(let t, let c) = try before.column(id, column) else { return before.unchanged }
        guard let target else { return try before.move(c, of: t, before: nil) }
        guard case .column(_, let to) = try before.column(id, target) else { return before.unchanged }
        return try before.move(c, of: t, before: to)
    case .addRef(let spec): return try before.addRef(spec)
    case .changeRef(let i, let spec): return try before.changeRef(i, to: spec)
    case .removeRef(let i): return try before.removeRef(i)
    case .pasteField(let clip, let id, let after): return try before.paste(field: clip, into: try before.tableIndex(id), after: after)
    case .pasteTables(let clip, let database): return try before.paste(tables: clip, into: database)
    }
}

/// What a rename changes: one named thing of the schema, by index.
enum Named: Equatable {
    case schema(String)
    case table(Int)
    case column(Int, Int)
}

/// A path written in the source and what it points at.
struct Reference {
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
struct References {
    let source: [UInt8]
    let schema: Schema
    let all: [Reference]
    let stmts: [Stmt]
    /// What the paths were written for, in the order of `all`.
    let pending: (refs: [PendingRef], lineage: [PendingLineage], members: [PendingMembers])
    var nameStyles: [Engine: NameStyle] = [:]

    init(_ src: String) {
        self.init(Array(src.utf8), src)
    }

    init(_ bytes: [UInt8], _ src: String) {
        source = bytes
        let schema = parse(src)
        self.schema = schema
        let names = Names(schema)
        var lowerer = Lowerer(src, [])
        stmts = parseSyntax(src).stmts
        lowerer.file(stmts)
        pending = (lowerer.refs, lowerer.lineage, lowerer.members)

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
    func nameParts(_ table: Int) -> [(what: Named, name: String)] {
        let t = schema.tables[table]
        if let owner = t.owner {
            return nameParts(owner.table)
                + [(.column(owner.table, owner.column), schema.tables[owner.table].columns[owner.column].name)]
        }
        return (t.schema.map { [(.schema($0), $0)] } ?? []) + [(.table(table), t.name)]
    }

    /// Spans of the names written inside `span`, in order.
    func nameSpans(_ span: Span) -> [Span] {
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
            try checkNotFixed(t, c)
            try checkColumnName(name, table)
            if table.kind == .collection, name == "_id" { throw EditError("`_id` is always the first field of a collection.") }
            text = columnText(name)
            edits.append(TextEdit(span: column.nameSpan, text: text))
            for part in table.indexes.flatMap(\.columns) where !part.isExpression && part.expr == column.name {
                edits += nameSpans(part.span).prefix(1).map { TextEdit(span: $0, text: text) }
            }
        }
        for r in all { edits += pathEdits(r, what, text) }
        return try finishRename(edits)
    }

    var unchanged: EditResult {
        EditResult(source: String(decoding: source, as: UTF8.self), edits: [], renamedTables: [:])
    }

    func checkColumnName(_ name: String, _ table: Table) throws(EditError) {
        let engine = schema.databases[table.database].engine
        if let problem = fieldNameProblem(name, engine: engine, style: nameStyles[engine] ?? .any) { throw EditError(problem) }
        if table.column(name) != nil { throw EditError("`\(table.id)` already has a column `\(name)`.") }
    }

    func checkNotFixed(_ t: Int, _ c: Int) throws(EditError) {
        if schema.isFixed(schema.tables[t].columns[c], in: schema.tables[t]) {
            throw EditError("Every collection has an `_id`, so it can't be changed or removed.")
        }
    }

    private func checkTableName(_ name: String, _ table: Table) throws(EditError) {
        let database = schema.databases[table.database]
        if database.engine == .postgres, name.utf8.contains(UInt8(ascii: ".")) {
            throw EditError("A table name can't contain `.`. Type the name without its schema.")
        }
        if let problem = tableNameProblem(name, engine: database.engine) { throw EditError(problem) }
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
        try checkNotFixed(t, c)
        let text = newType.trimmingSpaces()
        if let embed = column.embed, schema.tables[embed].owner != nil {
            if let object = objectType(text, in: t) { return try changeArray(t, c, object) }
            return try removeDocument(t, c, text)
        }
        if let object = objectType(text, in: t) { return try makeDocument(t, c, object) }
        if text == column.ty.text, !text.isEmpty { return unchanged }
        try checkTypeText(text)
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

    func checkTypeText(_ text: String) throws(EditError) {
        if text.isEmpty { throw EditError("The type can't be empty.") }
        let tree = parseSyntax(text)
        guard tree.diagnostics.isEmpty, tree.comments.isEmpty, !text.utf8.contains(0x0A), !text.utf8.contains(UInt8(ascii: ";")),
            tree.stmts.count == 1, tree.stmts[0].settings == nil, tree.stmts[0].body == nil
        else {
            throw EditError("`\(text)` is not a type.")
        }
    }

    // ---- result --------------------------------------------------------------------------------------------

    func splice(_ edits: [TextEdit]) -> References {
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

    func result(_ edits: [TextEdit], _ after: References) -> EditResult {
        var renamed: [String: String] = [:]
        // Adding and removing tables moves the others to new indexes, but renames none.
        if schema.tables.count == after.schema.tables.count {
            for (old, new) in zip(schema.tables, after.schema.tables) where old.id != new.id { renamed[old.id] = new.id }
        }
        return EditResult(source: String(decoding: after.source, as: UTF8.self), edits: sorted(edits), renamedTables: renamed)
    }

    /// Refuses a result with more diagnostics of any kind than the file has now.
    func checkDiagnostics(_ after: Schema) throws(EditError) {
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
func isBareName(_ name: String) -> Bool {
    let tokens = lex(name)
    return tokens.diagnostics.isEmpty && tokens.comments.isEmpty && tokens.tokens.count == 2
        && tokens.tokens[0].kind == .ident && tokens.tokens[0].span.range.count == name.utf8.count
}

private func quotedName(_ name: String) -> String { "\"\(name)\"" }

func columnText(_ name: String) -> String {
    isBareName(name) && !statementWords.contains(name.asciiLowercased()) ? name : quotedName(name)
}

func quoteIfNeeded(_ name: String) -> String {
    isBareName(name) ? name : "\"" + name.replacingBytes([(0x5C, "\\\\"), (0x22, "\\\"")]) + "\""
}

extension String {
    func trimmingSpaces() -> String {
        var s = unicodeScalars[...]
        while let first = s.first, first.properties.isWhitespace { s.removeFirst() }
        while let last = s.last, last.properties.isWhitespace { s.removeLast() }
        return String(s)
    }
}
