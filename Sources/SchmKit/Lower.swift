// Port of schematic-core `lower.rs`. Keep function names and order close to the Rust file so syncs stay easy.
//
// Lowering gives the generic syntax tree its meaning. Names are only collected here; they are resolved in
// `resolve.rs` (not ported yet, see TODO(#10) in `SchmKit.swift`) once every table is known, so the order of
// declarations never matters.

/// A path as written, kept until resolution.
struct PathRef: Equatable {
    var segs: [Seg]
    var span: Span

    var text: String {
        segs.map { s -> String in
            switch s {
            case .name(let n): needsQuotes(n) ? "\"\(n)\"" : n
            case .star: "*"
            case .columns(let c): "(" + c.map(\.name).joined(separator: ", ") + ")"
            }
        }.joined(separator: ".")
    }
}

enum Seg: Equatable {
    case name(String)
    case star
    case columns([ColumnName])
}

private func needsQuotes(_ name: String) -> Bool {
    name.isEmpty || !name.utf8.allSatisfy {
        ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x5F
            || $0 >= 0x80
    }
}

struct PendingRef {
    /// The database the statement is written in, for relative paths.
    var ctx: Int?
    var name: String?
    /// For an inline ref, the column it is written on; otherwise the left path.
    var left: RefSide
    var op: Op
    var right: PathRef
    var onDelete: String?
    var onUpdate: String?
    var color: String?
    var note: String?
    var span: Span
}

enum RefSide {
    case column(Int, Int)
    case path(PathRef)
}

struct PendingMembers {
    var target: MemberTarget
    var ctx: Int?
    var paths: [PathRef]
}

enum MemberTarget {
    case group(Int)
    case diagram(Int)
}

/// `from:` / `to:` of a view, resolved into lineage relationships.
struct PendingLineage {
    var table: Int
    var sources: [PathRef]
    var target: PathRef?
}

struct Lowerer {
    let src: [UInt8]
    var schema = Schema()
    var diags: [Diagnostic]
    var refs: [PendingRef] = []
    var members: [PendingMembers] = []
    var lineage: [PendingLineage] = []

    init(_ src: String, _ diags: [Diagnostic]) {
        self.src = Array(src.utf8)
        self.diags = diags
    }
}

/// `key: value` written as a statement, like `note: '...'`.
private func asProperty(_ stmt: Stmt) -> (key: String, value: [Term])? {
    guard stmt.terms.count >= 2, stmt.terms[1].kind == .colon, let key = stmt.terms[0].asKeyword else { return nil }
    return (key, Array(stmt.terms[2...]))
}

/// Normalized setting key: `Order By` -> `order_by`.
func normKey(_ key: String) -> String {
    key.splitWhitespace().map { $0.asciiLowercased() }.joined(separator: "_")
}

func pathOf(_ segs: [Segment], _ span: Span) -> PathRef {
    PathRef(
        segs: segs.map { s in
            switch s.kind {
            case .name(let text, _): .name(text)
            case .star: .star
            case .columns(let c): .columns(c)
            }
        }, span: span)
}

private func termsSpan(_ terms: ArraySlice<Term>) -> Span {
    guard let f = terms.first, let l = terms.last else { return Span(start: 0, end: 0) }
    return f.span.to(l.span)
}

private func termsSpan(_ terms: [Term]) -> Span { termsSpan(terms[...]) }

/// Collapses whitespace runs to single spaces.
private func squash(_ text: String) -> String {
    text.splitWhitespace().joined(separator: " ")
}

extension Lowerer {
    private mutating func error(_ code: String, _ span: Span, _ msg: String) {
        diags.append(.error(code, span, msg))
    }

    private mutating func warning(_ code: String, _ span: Span, _ msg: String) {
        diags.append(.warning(code, span, msg))
    }

    func text(_ span: Span) -> String {
        span.text(src)
    }

    // ---- values -------------------------------------------------------------------------------------------

    func value(_ terms: [Term]) -> Value {
        if terms.isEmpty { return .flag }
        guard terms.count == 1 else { return .raw(formatTerms(terms, 0)) }
        let t = terms[0]
        switch t.kind {
        case .str(let s): return .str(s)
        case .num(let n): return .num(n)
        case .expr(let e): return .expr(e)
        case .color(let c): return .color(c)
        case .path(let segs):
            let p = pathOf(segs, t.span)
            switch t.asKeyword?.asciiLowercased() {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null": return .null
            default: return .name(p.text)
            }
        case .tuple(let items): return .list(items.map { value($0) })
        default: return .raw(formatTerms([t], 0))
        }
    }

    /// A string-like value for `note:`, `name:`, `as:` and similar.
    private mutating func stringValue(_ s: Setting) -> String? {
        stringTerms(s.value ?? [], s.span, s.key)
    }

    private mutating func stringTerms(_ terms: [Term], _ span: Span, _ key: String) -> String? {
        switch value(terms) {
        case .str(let s), .expr(let s), .name(let s), .num(let s): return s
        default:
            error("invalid-value", span, "`\(key)` expects a string")
            return nil
        }
    }

    private mutating func colorValue(_ s: Setting) -> String? {
        if let v = s.value, v.count == 1, case .color(let c) = v[0].kind { return c }
        error("invalid-value", s.span, "`color` expects a color like `#3b82f6`")
        return nil
    }

    /// `pk`, `unique: false` and the like: a flag with an optional boolean value.
    private mutating func flag(_ s: Setting) -> Bool {
        guard let v = s.value else { return true }
        if case .bool(let b) = value(v) { return b }
        error("invalid-value", s.span, "`\(s.key)` takes no value")
        return true
    }

    private func opt(_ s: Setting) -> Opt {
        Opt(key: normKey(s.key), value: value(s.value ?? []), span: s.span)
    }

    private static func settingsItems(_ settings: Settings?) -> [Setting] {
        settings?.items ?? []
    }

    // ---- file and databases -------------------------------------------------------------------------------

    mutating func file(_ stmts: [Stmt]) {
        for stmt in stmts {
            guard let first = stmt.terms.first else {
                error("syntax", stmt.span, "expected a statement")
                continue
            }
            let kw = first.asKeyword?.asciiLowercased()
            switch kw {
            case "project": project(stmt)
            case "ref": refStmt(stmt, nil)
            case "group": groupOrDiagram(stmt, nil, true)
            case "diagram": groupOrDiagram(stmt, nil, false)
            case let k? where Engine.fromKeyword(k) != nil: database(stmt, Engine.fromKeyword(k)!)
            case "table", "collection", "embed", "view", "materialized", "dictionary", "enum":
                error(
                    "unknown-statement", first.span,
                    "`\(kw!)` must be inside a database, for example `postgres main { ... }`")
            default:
                let what = text(first.span)
                error(
                    "unknown-statement", first.span,
                    "unknown statement `\(what)`; expected `project`, `postgres`, `mongodb`, `clickhouse`, `ref`, `group` or `diagram`"
                )
            }
        }
    }

    private mutating func project(_ stmt: Stmt) {
        let name = stmt.terms.count > 1 ? stmt.terms[1].asName : nil
        if stmt.terms.count > 2 || (stmt.terms.count == 2 && name == nil) {
            error("syntax", stmt.terms[1].span, "expected the project name")
        }
        var project = Project(name: name, note: nil, options: [], span: stmt.span)
        for s in Self.settingsItems(stmt.settings) {
            if normKey(s.key) == "note" {
                project.note = stringValue(s)
            } else {
                project.options.append(opt(s))
            }
        }
        for inner in stmt.body?.stmts ?? [] {
            if let (key, v) = asProperty(inner) {
                let key = normKey(key)
                if key == "note" {
                    project.note = stringTerms(v, inner.span, "note")
                } else {
                    project.options.append(Opt(key: key, value: value(v), span: inner.span))
                }
            } else {
                error("unknown-statement", inner.span, "expected `key: value` inside `project`")
            }
        }
        if schema.project != nil {
            error("duplicate", stmt.terms[0].span, "only one `project` is allowed")
        } else {
            schema.project = project
        }
    }

    private mutating func database(_ stmt: Stmt, _ engine: Engine) {
        let kw = stmt.terms[0]
        guard stmt.terms.count > 1 else {
            error("syntax", kw.span, "expected a database name, for example `\(text(kw.span)) main { ... }`")
            return
        }
        let nameTerm = stmt.terms[1]
        guard let name = nameTerm.asName else {
            error("syntax", nameTerm.span, "a database name is a single name")
            return
        }
        if stmt.terms.count > 2 {
            error("syntax", stmt.terms[2].span, "unexpected text after the database name")
        }
        var db = Database(name: name, engine: engine, note: nil, options: [], span: stmt.span, nameSpan: nameTerm.span)
        for s in Self.settingsItems(stmt.settings) {
            if normKey(s.key) == "note" {
                db.note = stringValue(s)
            } else {
                db.options.append(opt(s))
            }
        }
        let index = schema.databases.count
        schema.databases.append(db)
        guard let body = stmt.body else {
            error("syntax", stmt.span, "expected `{` with the database contents")
            return
        }
        for inner in body.stmts {
            databaseMember(inner, index)
        }
    }

    private mutating func databaseMember(_ stmt: Stmt, _ db: Int) {
        if let f = stmt.terms.first, f.isKeyword("ref") {
            return refStmt(stmt, db)
        }
        if let (key, v) = asProperty(stmt) {
            if normKey(key) == "note" {
                schema.databases[db].note = stringTerms(v, stmt.span, "note")
            } else {
                error("unknown-statement", stmt.terms[0].span, "unknown property `\(key)` in a database")
            }
            return
        }
        guard let first = stmt.terms.first else {
            error("syntax", stmt.span, "expected a statement")
            return
        }
        let kw = first.asKeyword?.asciiLowercased()
        let kind: TableKind
        let nameAt: Int
        switch kw {
        case "table": (kind, nameAt) = (.table, 1)
        case "collection": (kind, nameAt) = (.collection, 1)
        case "embed": (kind, nameAt) = (.embed, 1)
        case "view": (kind, nameAt) = (.view, 1)
        case "dictionary": (kind, nameAt) = (.dictionary, 1)
        case "materialized" where stmt.terms.count > 1 && stmt.terms[1].isKeyword("view"):
            (kind, nameAt) = (.materializedView, 2)
        case "enum": return enumStmt(stmt, db)
        case "ref": return refStmt(stmt, db)
        case "group": return groupOrDiagram(stmt, db, true)
        case "diagram": return groupOrDiagram(stmt, db, false)
        default:
            let what = text(first.span)
            let engine = schema.databases[db].engine
            error(
                "unknown-statement", first.span,
                "unknown statement `\(what)` in a \(engine.name) database; expected \(memberKeywords(engine))")
            return
        }
        tableStmt(stmt, db, kind, nameAt)
    }

    // ---- tables --------------------------------------------------------------------------------------------

    private mutating func tableStmt(_ stmt: Stmt, _ db: Int, _ kind: TableKind, _ nameAt: Int) {
        let kwSpan = termsSpan(stmt.terms[..<nameAt])
        guard nameAt < stmt.terms.count else {
            error("syntax", kwSpan, "expected a name after `\(kind.keyword)`")
            return
        }
        let nameTerm = stmt.terms[nameAt]
        guard case .path(let segs) = nameTerm.kind else {
            error("syntax", nameTerm.span, "expected a name after `\(kind.keyword)`")
            return
        }
        let names: [String]? = segs.count <= 2 ? segs.compactMap(\.name) : nil
        let engine = schema.databases[db].engine
        let tableSchema: String?
        let name: String
        if let names, names.count == segs.count, names.count == 1 {
            (tableSchema, name) = (nil, names[0])
        } else if let names, names.count == segs.count, names.count == 2, engine == .postgres {
            (tableSchema, name) = (names[0] != "public" ? names[0] : nil, names[1])
        } else {
            let msg =
                engine == .postgres
                ? "expected a name or `schema.name`"
                : "expected a single name (quote names with dots: \"a.b\")"
            error("syntax", nameTerm.span, msg)
            return
        }
        if nameAt + 1 < stmt.terms.count {
            error("syntax", stmt.terms[nameAt + 1].span.to(stmt.terms[stmt.terms.count - 1].span), "unexpected text after the name")
        }
        let dbName = schema.databases[db].name
        let local = tableSchema.map { "\($0).\(name)" } ?? name
        let index = schema.tables.count
        var table = Table(
            id: "\(dbName).\(local)", database: db, kind: kind, schema: tableSchema, name: name,
            span: stmt.span, nameSpan: nameTerm.span)
        var lin = PendingLineage(table: index, sources: [], target: nil)
        let isView = kind == .view || kind == .materializedView
        for s in Self.settingsItems(stmt.settings) {
            let key = normKey(s.key)
            switch key {
            case "color", "headercolor":
                table.color = colorValue(s)
            case "note":
                table.note = stringValue(s)
            case "from" where isView, "to" where isView:
                let paths = pathsValue(s)
                if key == "from" {
                    lin.sources.append(contentsOf: paths)
                } else if paths.count == 1 {
                    lin.target = paths[0]
                } else {
                    error("invalid-value", s.span, "`to` expects one table")
                }
                table.options.append(opt(s))
            default:
                table.options.append(opt(s))
            }
        }
        if !lin.sources.isEmpty || lin.target != nil {
            lineage.append(lin)
        }
        schema.tables.append(table)
        if let body = stmt.body {
            tableBody(body.stmts, index)
        }
    }

    /// `from: a.b` or `from: (a.b, c.d)`.
    private mutating func pathsValue(_ s: Setting) -> [PathRef] {
        let terms = s.value ?? []
        var items: [[Term]] = [terms]
        if terms.count == 1, case .tuple(let tupleItems) = terms[0].kind { items = tupleItems }
        var out: [PathRef] = []
        for item in items {
            if item.count == 1, case .path(let segs) = item[0].kind {
                out.append(pathOf(segs, item[0].span))
            } else {
                error("invalid-value", s.span, "`\(s.key)` expects a table name or `(a, b)`")
            }
        }
        return out
    }

    private mutating func tableBody(_ stmts: [Stmt], _ table: Int) {
        for stmt in stmts {
            if let (key, v) = asProperty(stmt) {
                switch normKey(key) {
                case "note":
                    schema.tables[table].note = stringTerms(v, stmt.span, "note")
                case "as":
                    schema.tables[table].query = stringTerms(v, stmt.span, "as")
                default:
                    error(
                        "unknown-statement", stmt.terms[0].span,
                        "unknown property `\(key):`; a column is written `name type [settings]`")
                }
                continue
            }
            if stmt.terms.count == 1, stmt.terms[0].isKeyword("indexes"), let body = stmt.body {
                for inner in body.stmts {
                    if let ix = index(inner) {
                        schema.tables[table].indexes.append(ix)
                    }
                }
                continue
            }
            column(stmt, table)
        }
    }

    private mutating func column(_ stmt: Stmt, _ table: Int) {
        guard let nameTerm = stmt.terms.first else {
            error("syntax", stmt.span, "expected a column name")
            return
        }
        guard let name = nameTerm.asName else {
            error("syntax", nameTerm.span, "expected a column name (quote unusual names: \"my col\")")
            return
        }
        let typeTerms = Array(stmt.terms.dropFirst())
        var parsedType: TypeExpr?
        if !typeTerms.isEmpty {
            guard let t = typeExpr(typeTerms) else { return }
            parsedType = t
        }
        let isObject = parsedType.map { $0.name.asciiLowercased() == "object" && $0.args.isEmpty } ?? false
        if let body = stmt.body, parsedType != nil, !isObject {
            error("syntax", body.span, "only fields of type `object` or `object[]` can have a body")
        }
        let ty: TypeExpr
        if let t = parsedType {
            ty = t
        } else if stmt.body != nil {
            ty = TypeExpr(text: "object", name: "object", args: [], arrayDims: 0, span: nameTerm.span)
        } else {
            error("missing-type", nameTerm.span, "column `\(name)` has no type")
            ty = TypeExpr(text: "", name: "", args: [], arrayDims: 0, span: nameTerm.span)
        }
        let colIndex = schema.tables[table].columns.count
        var col = Column(name: name, ty: ty, span: stmt.span, nameSpan: nameTerm.span)
        for s in Self.settingsItems(stmt.settings) {
            switch normKey(s.key) {
            case "pk", "primary_key": col.pk = flag(s)
            case "not_null", "required": col.notNull = flag(s)
            case "null": col.notNull = !flag(s)
            case "unique": col.unique = flag(s)
            case "increment", "autoincrement", "auto_increment": col.increment = flag(s)
            case "default": col.default = value(s.value ?? [])
            case "note": col.note = stringValue(s)
            case "ref": inlineRef(s, table, colIndex)
            default: col.options.append(opt(s))
            }
        }
        schema.tables[table].columns.append(col)
        if let body = stmt.body {
            inlineEmbed(table, colIndex, body.stmts)
        }
    }

    private mutating func inlineEmbed(_ owner: Int, _ column: Int, _ stmts: [Stmt]) {
        let parent = schema.tables[owner]
        let field = parent.columns[column]
        let embed = Table(
            id: "\(parent.id).\(field.name)", database: parent.database, kind: .embed, schema: nil,
            name: "\(parent.localName).\(field.name)", owner: Owner(table: owner, column: column),
            span: field.span, nameSpan: field.nameSpan)
        let index = schema.tables.count
        schema.tables.append(embed)
        schema.tables[owner].columns[column].embed = index
        tableBody(stmts, index)
    }

    private mutating func typeExpr(_ terms: [Term]) -> TypeExpr? {
        let span = termsSpan(terms)
        var words: [String] = []
        var args: [TypeArg] = []
        var arrayDims: UInt8 = 0
        // `email varchar not null`: settings written without brackets.
        let settingWords: Set<String> = ["not", "null", "pk", "unique", "increment", "required"]
        if let pos = terms.indices.dropFirst().first(where: { i in
            terms[i].asKeyword.map { settingWords.contains($0.asciiLowercased()) } ?? false
        }) {
            let at = terms[pos].span.to(terms[terms.count - 1].span)
            let settings = squash(text(at))
            error("syntax", at, "settings go in brackets: `[\(settings)]`")
            return nil
        }
        for t in terms {
            switch t.kind {
            case .path(let segs):
                let p = pathOf(segs, t.span)
                if arrayDims > 0 {
                    error("syntax", t.span, "`[]` must come at the end of the type")
                    return nil
                }
                words.append(p.text)
            case .call(let name, let callArgs):
                words.append(pathOf(name, t.span).text)
                if args.isEmpty {
                    args = callArgs.map { typeArg($0) }
                }
            case .arraySuffix:
                arrayDims = arrayDims == .max ? .max : arrayDims + 1
            case .colon:
                error("syntax", t.span, "unexpected `:`; settings go in `[...]`, like `[default: 1]`")
                return nil
            default:
                error("syntax", t.span, "unexpected `\(text(t.span))` in a type")
                return nil
            }
        }
        if words.isEmpty {
            error("syntax", span, "expected a type name")
            return nil
        }
        return TypeExpr(text: formatTerms(terms, 0), name: words.joined(separator: " "), args: args, arrayDims: arrayDims, span: span)
    }

    private mutating func typeArg(_ terms: [Term]) -> TypeArg {
        func isTypeHead(_ t: Term) -> Bool {
            switch t.kind {
            case .path, .call: true
            default: false
            }
        }
        let isType = !terms.isEmpty && isTypeHead(terms[0]) && terms.dropFirst().allSatisfy { $0.kind == .arraySuffix }
        if isType, let t = typeExpr(terms) {
            return .type(t)
        }
        return .literal(formatTerms(terms, 0))
    }

    private mutating func index(_ stmt: Stmt) -> Index? {
        var parts: [IndexPart] = []
        if stmt.terms.isEmpty {
            error("syntax", stmt.span, "expected an index column")
            return nil
        }
        if stmt.terms.count == 1, case .tuple(let items) = stmt.terms[0].kind {
            for item in items {
                guard let p = indexPart(item) else { return nil }
                parts.append(p)
            }
        } else {
            guard let p = indexPart(stmt.terms) else { return nil }
            parts.append(p)
        }
        var index = Index(columns: parts, span: stmt.span)
        for s in Self.settingsItems(stmt.settings) {
            switch normKey(s.key) {
            case "pk", "primary_key": index.pk = flag(s)
            case "unique": index.unique = flag(s)
            case "name": index.name = stringValue(s)
            case "type": index.kind = stringValue(s)
            case "note": index.note = stringValue(s)
            default: index.options.append(opt(s))
            }
        }
        return index
    }

    private mutating func indexPart(_ terms: [Term]) -> IndexPart? {
        let span = termsSpan(terms)
        let expr: String
        let isExpression: Bool
        switch terms.first?.kind {
        case .path(let segs)? where segs.count == 1 && segs[0].name != nil:
            (expr, isExpression) = (segs[0].name!, false)
        case .expr(let e)?:
            (expr, isExpression) = (e, true)
        default:
            error("syntax", span, "expected a column name or an `expression`")
            return nil
        }
        let rest = terms.dropFirst()
        let order: String?
        if rest.isEmpty {
            order = nil
        } else if rest.count == 1, let k = rest.first!.asKeyword {
            order = k.asciiLowercased()
        } else {
            error("syntax", termsSpan(rest), "expected `asc`, `desc`, `text`, `hashed` or `2dsphere`")
            return nil
        }
        return IndexPart(expr: expr, isExpression: isExpression, order: order, span: span)
    }

    // ---- enums ---------------------------------------------------------------------------------------------

    private mutating func enumStmt(_ stmt: Stmt, _ db: Int) {
        guard stmt.terms.count > 1, let name = stmt.terms[1].asName else {
            error("syntax", stmt.terms[0].span, "expected an enum name")
            return
        }
        var e = Enum(id: "\(schema.databases[db].name).\(name)", database: db, name: name, span: stmt.span)
        for s in Self.settingsItems(stmt.settings) {
            if normKey(s.key) == "note" {
                e.note = stringValue(s)
            } else {
                warning("unknown-setting", s.keySpan, "unknown enum setting `\(s.key)`")
            }
        }
        for inner in stmt.body?.stmts ?? [] {
            if let (key, v) = asProperty(inner), normKey(key) == "note" {
                e.note = stringTerms(v, inner.span, "note")
                continue
            }
            var valueName: String?
            if inner.terms.count == 1 {
                if case .str(let s) = inner.terms[0].kind {
                    valueName = s
                } else {
                    valueName = inner.terms[0].asName
                }
            }
            guard let valueName else {
                error("syntax", inner.span, "expected an enum value")
                continue
            }
            var v = EnumValue(name: valueName, span: inner.span)
            for s in Self.settingsItems(inner.settings) {
                if normKey(s.key) == "note" {
                    v.note = stringValue(s)
                } else {
                    warning("unknown-setting", s.keySpan, "unknown enum value setting `\(s.key)`")
                }
            }
            e.values.append(v)
        }
        schema.enums.append(e)
    }

    // ---- relationships -------------------------------------------------------------------------------------

    private mutating func inlineRef(_ s: Setting, _ table: Int, _ column: Int) {
        if let v = s.value, v.count == 2, case .op(let op) = v[0].kind, op != .eq, case .path(let segs) = v[1].kind {
            refs.append(
                PendingRef(
                    ctx: schema.tables[table].database, name: nil, left: .column(table, column), op: op,
                    right: pathOf(segs, v[1].span), onDelete: nil, onUpdate: nil, color: nil, note: nil, span: s.span))
        } else {
            error("invalid-value", s.span, "expected `ref: > table.column` (or `<`, `-`, `<>`)")
        }
    }

    private mutating func refStmt(_ stmt: Stmt, _ ctx: Int?) {
        let terms = Array(stmt.terms.dropFirst())
        var name: String?
        var rest: [Term]?
        if terms.count >= 2, terms[1].kind == .colon, terms[0].asName != nil {
            name = terms[0].asName
            rest = Array(terms[2...])
        } else if terms.count >= 1, terms[0].kind == .colon {
            rest = Array(terms[1...])
        } else if terms.count == 1, terms[0].asName != nil, stmt.body != nil {
            name = terms[0].asName
        } else if terms.isEmpty, stmt.body != nil {
        } else {
            error("syntax", stmt.span, "expected `ref: a.x > b.y` or `ref name: a.x > b.y`")
            return
        }
        if let rest {
            if let body = stmt.body {
                error("syntax", body.span, "a `ref:` line has no body")
            }
            refLine(rest, stmt.settings, stmt.span, ctx, name)
        } else {
            if let settings = stmt.settings {
                error("syntax", settings.span, "put settings on each line of the `ref` block")
            }
            for inner in stmt.body!.stmts {
                refLine(inner.terms, inner.settings, inner.span, ctx, name)
            }
        }
    }

    private mutating func refLine(_ terms: [Term], _ settings: Settings?, _ span: Span, _ ctx: Int?, _ name: String?) {
        guard terms.count == 3, case .path(let l) = terms[0].kind, case .op(let op) = terms[1].kind, op != .eq,
            case .path(let r) = terms[2].kind
        else {
            error("syntax", span, "expected `a.x > b.y` (or `<`, `-`, `<>`)")
            return
        }
        var ref = PendingRef(
            ctx: ctx, name: name, left: .path(pathOf(l, terms[0].span)), op: op, right: pathOf(r, terms[2].span),
            onDelete: nil, onUpdate: nil, color: nil, note: nil, span: span)
        for s in Self.settingsItems(settings) {
            switch normKey(s.key) {
            case "delete", "on_delete": ref.onDelete = value(s.value ?? []).text
            case "update", "on_update": ref.onUpdate = value(s.value ?? []).text
            case "color": ref.color = colorValue(s)
            case "note": ref.note = stringValue(s)
            case "name": ref.name = stringValue(s)
            default: warning("unknown-setting", s.keySpan, "unknown relationship setting `\(s.key)`")
            }
        }
        refs.append(ref)
    }

    // ---- groups and diagrams -------------------------------------------------------------------------------

    private mutating func groupOrDiagram(_ stmt: Stmt, _ ctx: Int?, _ isGroup: Bool) {
        let what = isGroup ? "group" : "diagram"
        var name: String?
        if stmt.terms.count > 1 {
            if case .str(let s) = stmt.terms[1].kind { name = s } else { name = stmt.terms[1].asName }
        }
        guard let name else {
            error("syntax", stmt.terms[0].span, "expected a \(what) name")
            return
        }
        if stmt.terms.count > 2 {
            error("syntax", stmt.terms[2].span, "unexpected text after the \(what) name")
        }
        var color: String?
        var note: String?
        for s in Self.settingsItems(stmt.settings) {
            switch normKey(s.key) {
            case "color" where isGroup: color = colorValue(s)
            case "note": note = stringValue(s)
            default: warning("unknown-setting", s.keySpan, "unknown \(what) setting `\(s.key)`")
            }
        }
        var paths: [PathRef] = []
        for inner in stmt.body?.stmts ?? [] {
            if let (key, v) = asProperty(inner), normKey(key) == "note" {
                note = stringTerms(v, inner.span, "note")
                continue
            }
            if inner.terms.count == 1, case .path(let segs) = inner.terms[0].kind, inner.settings == nil, inner.body == nil {
                paths.append(pathOf(segs, inner.terms[0].span))
            } else {
                error("syntax", inner.span, "expected a table name, `db.*` or `*`")
            }
        }
        let target: MemberTarget
        if isGroup {
            schema.groups.append(Group(name: name, color: color, note: note, span: stmt.span))
            target = .group(schema.groups.count - 1)
        } else {
            schema.diagrams.append(Diagram(name: name, note: note, span: stmt.span))
            target = .diagram(schema.diagrams.count - 1)
        }
        members.append(PendingMembers(target: target, ctx: ctx, paths: paths))
    }
}

private func memberKeywords(_ engine: Engine) -> String {
    switch engine {
    case .postgres: "`table`, `view`, `materialized view`, `enum` or `ref`"
    case .mongoDb: "`collection`, `embed`, `view`, `enum` or `ref`"
    case .clickHouse: "`table`, `view`, `materialized view`, `dictionary` or `ref`"
    }
}
