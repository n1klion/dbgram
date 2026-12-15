// Port of schematic-core `resolve.rs`.
//
// Name resolution: relationships, embedded document types, enum types, view lineage, group and diagram members.

extension Diagnostic: Error {}

private struct DbName: Hashable {
    var db: Int
    var name: String
}

private struct Names {
    var databases: [String: Int] = [:]
    /// (database, local name) -> table.
    var local: [DbName: Int] = [:]
    /// local name -> tables in any database.
    var global: [String: [Int]] = [:]
    /// Keys of `global` in first-seen order, so suggestions are deterministic.
    var globalKeys: [String] = []

    enum Lookup {
        case found(Int)
        case missing(String)
        case ambiguous(String)
    }

    init(_ schema: Schema) {
        for (i, d) in schema.databases.enumerated() where databases[d.name] == nil {
            databases[d.name] = i
        }
        for (i, t) in schema.tables.enumerated() {
            let name = t.localName
            let key = DbName(db: t.database, name: name)
            if local[key] == nil { local[key] = i }
            if global[name] == nil { globalKeys.append(name) }
            global[name, default: []].append(i)
        }
    }

    func inDb(_ schema: Schema, _ db: Int, _ name: ArraySlice<String>) -> Int? {
        let joined = name.joined(separator: ".")
        if let t = local[DbName(db: db, name: joined)] { return t }
        // `public.users` is `users` in PostgreSQL.
        if schema.databases[db].engine == .postgres, name.count == 2, name.first == "public" {
            return local[DbName(db: db, name: name[name.startIndex + 1])]
        }
        return nil
    }

    func table(_ schema: Schema, _ name: [String], _ ctx: Int?) -> Lookup {
        if name.isEmpty { return .missing("expected a table name") }
        if name.count >= 2, let db = databases[name[0]], let t = inDb(schema, db, name[1...]) {
            return .found(t)
        }
        if let db = ctx, let t = inDb(schema, db, name[...]) {
            return .found(t)
        }
        let joined = name.joined(separator: ".")
        if let many = global[joined] {
            if many.count == 1 { return .found(many[0]) }
            let ids = many.map { "`\(schema.tables[$0].id)`" }
            return .ambiguous("`\(joined)` matches several tables: \(ids.joined(separator: ", ")); write the database name")
        }
        var msg = "no table `\(joined)`"
        let candidates = schema.tables.map(\.id) + globalKeys
        if let s = suggest(joined, candidates) {
            msg += "; did you mean `\(s)`?"
        }
        return .missing(msg)
    }
}

/// The closest candidate: same name in another case, or at most two edits away.
func suggest<S: Sequence>(_ name: String, _ candidates: S) -> String? where S.Element == String {
    let lower = name.lowercased()
    var best: (Int, String)?
    for c in candidates {
        let cl = c.lowercased()
        let d = cl == lower ? 0 : distance(lower, cl)
        if d <= 2, best == nil || d < best!.0 {
            best = (d, c)
        }
    }
    return best?.1
}

func distance(_ a: String, _ b: String) -> Int {
    let a = Array(a.unicodeScalars)
    let b = Array(b.unicodeScalars)
    if abs(a.count - b.count) > 2 { return 3 }
    var prev = Array(0...b.count)
    if a.isEmpty { return prev[b.count] }
    for i in 1...a.count {
        var cur = [Int](repeating: i, count: b.count + 1)
        if !b.isEmpty {
            for j in 1...b.count {
                let cost = a[i - 1] != b[j - 1] ? 1 : 0
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            }
        }
        prev = cur
    }
    return prev[b.count]
}

private func namesOf(_ segs: ArraySlice<Seg>) -> [String]? {
    var out: [String] = []
    out.reserveCapacity(segs.count)
    for s in segs {
        guard case .name(let n) = s else { return nil }
        out.append(n)
    }
    return out
}

extension Lowerer {
    mutating func resolve() {
        let names = Names(schema)
        resolveTypes(names)
        let pending = refs
        refs = []
        for r in pending {
            resolveRef(names, r)
        }
        embeddingRefs()
        resolveLineage(names)
        resolveMembers(names)
    }

    private func columnIn(_ table: Int, _ name: String, _ span: Span) throws(Diagnostic) -> Int {
        let t = schema.tables[table]
        if let c = t.column(name) { return c }
        var msg = "table `\(t.id)` has no column `\(name)`"
        if let s = suggest(name, t.columns.map(\.name)) {
            msg += "; did you mean `\(s)`?"
        }
        throw Diagnostic.error("unresolved", span, msg)
    }

    private static func lookupError(_ lookup: Names.Lookup, _ span: Span) -> Diagnostic {
        switch lookup {
        case .ambiguous(let m): return .error("ambiguous", span, m)
        case .missing(let m): return .error("unresolved", span, m)
        case .found: fatalError("unreachable")
        }
    }

    /// A relationship end: `table.column`, `table.(a, b)`, or a bare `table` meaning its primary key.
    private func endpoint(_ names: Names, _ path: PathRef, _ ctx: Int?) throws(Diagnostic) -> (Int, [Int]) {
        let span = path.span
        guard let last = path.segs.last else {
            throw Diagnostic.error("unresolved", span, "`*` is not allowed here")
        }
        let tableSegs = path.segs.dropLast()
        switch last {
        case .columns(let cols):
            guard let tn = namesOf(tableSegs) else {
                throw Diagnostic.error("unresolved", span, "expected `table.(a, b)`")
            }
            let table: Int
            switch names.table(schema, tn, ctx) {
            case .found(let t): table = t
            case let other: throw Self.lookupError(other, span)
            }
            var resolved: [Int] = []
            for c in cols { resolved.append(try columnIn(table, c.name, c.span)) }
            return (table, resolved)
        case .name(let column):
            guard let tn = namesOf(tableSegs) else {
                throw Diagnostic.error("unresolved", span, "`*` is not allowed here")
            }
            // First as `table.column`, then the whole path as a table.
            let asColumn: Names.Lookup? = tn.isEmpty ? nil : names.table(schema, tn, ctx)
            if case .found(let t)? = asColumn, let c = schema.tables[t].column(column) {
                return (t, [c])
            }
            let whole = tn + [column]
            if case .found(let t) = names.table(schema, whole, ctx) {
                let pk = schema.tables[t].primaryKey()
                if pk.isEmpty {
                    let id = schema.tables[t].id
                    throw Diagnostic.error(
                        "unresolved", span, "table `\(id)` has no primary key; write the column: `\(id).column`")
                }
                return (t, pk)
            }
            switch asColumn {
            case .found(let t)?:
                _ = try columnIn(t, column, span)
                fatalError("unreachable")
            case let other?:
                throw Self.lookupError(other, span)
            case nil:
                throw Self.lookupError(names.table(schema, whole, ctx), span)
            }
        case .star:
            throw Diagnostic.error("unresolved", span, "`*` is not allowed here")
        }
    }

    private mutating func resolveRef(_ names: Names, _ r: PendingRef) {
        let left: Result<(Int, [Int]), Diagnostic>
        switch r.left {
        case .column(let t, let c): left = .success((t, [c]))
        case .path(let p): left = Result { () throws(Diagnostic) -> (Int, [Int]) in try endpoint(names, p, r.ctx) }
        }
        let right = Result { () throws(Diagnostic) -> (Int, [Int]) in try endpoint(names, r.right, r.ctx) }
        guard case .success(let l) = left, case .success(let rt) = right else {
            if case .failure(let e) = left { diags.append(e) }
            if case .failure(let e) = right { diags.append(e) }
            return
        }
        if l.1.count != rt.1.count {
            errorAt(
                "ref-mismatch", r.span,
                "the left side has \(l.1.count) column(s) and the right side \(rt.1.count)")
            return
        }
        let fc: Cardinality, tc: Cardinality
        switch r.op {
        case .gt: (fc, tc) = (.many, .one)
        case .lt: (fc, tc) = (.one, .many)
        case .minus: (fc, tc) = (.one, .one)
        case .ltGt, .eq: (fc, tc) = (.many, .many)
        }
        var rf = Ref(
            kind: .reference,
            name: r.name,
            from: Endpoint(table: l.0, columns: l.1, cardinality: fc),
            to: Endpoint(table: rt.0, columns: rt.1, cardinality: tc),
            onDelete: r.onDelete,
            onUpdate: r.onUpdate,
            color: r.color,
            note: r.note,
            crossDatabase: schema.tables[l.0].database != schema.tables[rt.0].database,
            optional: false,
            span: r.span)
        if r.op != .ltGt {
            let child = rf.child
            rf.optional = child.columns.contains { schema.tables[child.table].columns[$0].nullable }
            for c in child.columns {
                schema.tables[child.table].columns[c].fk = true
            }
        }
        schema.refs.append(rf)
    }

    mutating func errorAt(_ code: String, _ span: Span, _ msg: String) {
        diags.append(.error(code, span, msg))
    }

    /// Column types naming an `embed` (MongoDB) or an `enum`.
    private mutating func resolveTypes(_ names: Names) {
        var enums: [DbName: Int] = [:]
        for (i, e) in schema.enums.enumerated() {
            let key = DbName(db: e.database, name: e.name)
            if enums[key] == nil { enums[key] = i }
        }
        var foundEmbeds: [(Int, Int, Int)] = []
        var foundEnums: [(Int, Int, Int)] = []
        for (ti, t) in schema.tables.enumerated() {
            for (ci, c) in t.columns.enumerated() {
                if c.embed != nil || c.ty.name.isEmpty || !c.ty.args.isEmpty { continue }
                let parts = c.ty.name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
                if c.ty.name.contains(" ") { continue }
                // `db.Name` or `Name` in the same database.
                let db: Int?
                let name: String
                if parts.count == 1 {
                    (db, name) = (t.database, parts[0])
                } else if parts.count == 2 {
                    (db, name) = (names.databases[parts[0]], parts[1])
                } else {
                    (db, name) = (nil, "")
                }
                guard let db else { continue }
                let key = DbName(db: db, name: name)
                if schema.databases[t.database].engine == .mongoDb,
                    let e = names.local[key],
                    schema.tables[e].kind == .embed,
                    schema.tables[e].owner == nil
                {
                    foundEmbeds.append((ti, ci, e))
                } else if let e = enums[key] {
                    foundEnums.append((ti, ci, e))
                }
            }
        }
        for (t, c, e) in foundEmbeds { schema.tables[t].columns[c].embed = e }
        for (t, c, e) in foundEnums { schema.tables[t].columns[c].enumType = e }
    }

    /// One embedding relationship per field that holds an embedded document.
    private mutating func embeddingRefs() {
        for ti in 0..<schema.tables.count {
            for ci in 0..<schema.tables[ti].columns.count {
                let col = schema.tables[ti].columns[ci]
                guard let embed = col.embed else { continue }
                let many = col.ty.arrayDims > 0
                schema.refs.append(
                    Ref(
                        kind: .embedding,
                        name: nil,
                        from: Endpoint(table: ti, columns: [ci], cardinality: .one),
                        to: Endpoint(table: embed, columns: [], cardinality: many ? .many : .one),
                        crossDatabase: false,
                        optional: col.nullable,
                        span: col.ty.span))
            }
        }
    }

    private mutating func resolveTablePath(_ names: Names, _ path: PathRef, _ ctx: Int?) -> Int? {
        guard let n = namesOf(path.segs[...]) else {
            errorAt("unresolved", path.span, "expected a table name")
            return nil
        }
        switch names.table(schema, n, ctx) {
        case .found(let t): return t
        case let other:
            diags.append(Self.lookupError(other, path.span))
            return nil
        }
    }

    private mutating func resolveLineage(_ names: Names) {
        let pending = lineage
        lineage = []
        for l in pending {
            let ctx = Optional(schema.tables[l.table].database)
            var pairs: [(Int, Int, Span)] = []
            for src in l.sources {
                if let s = resolveTablePath(names, src, ctx) {
                    pairs.append((s, l.table, src.span))
                }
            }
            if let target = l.target, let t = resolveTablePath(names, target, ctx) {
                pairs.append((l.table, t, target.span))
            }
            for (from, to, span) in pairs {
                let cross = schema.tables[from].database != schema.tables[to].database
                schema.refs.append(
                    Ref(
                        kind: .lineage,
                        name: nil,
                        from: Endpoint(table: from, columns: [], cardinality: .one),
                        to: Endpoint(table: to, columns: [], cardinality: .one),
                        crossDatabase: cross,
                        optional: false,
                        span: span))
            }
        }
    }

    private mutating func resolveMembers(_ names: Names) {
        let pending = members
        members = []
        // Embedded documents follow their parents into groups and diagrams.
        var embeds: [Int: [Int]] = [:]
        for r in schema.refs where r.kind == .embedding {
            embeds[r.from.table, default: []].append(r.to.table)
        }
        for m in pending {
            var tables: [Int] = []
            for path in m.paths {
                if path.segs.count == 1, case .star = path.segs[0] {
                    tables.append(contentsOf: 0..<schema.tables.count)
                    continue
                }
                if path.segs.count == 2, case .name(let db) = path.segs[0], case .star = path.segs[1] {
                    if let d = names.databases[db] {
                        for t in 0..<schema.tables.count where schema.tables[t].database == d { tables.append(t) }
                    } else {
                        errorAt("unresolved", path.span, "no database `\(db)`")
                    }
                    continue
                }
                if let t = resolveTablePath(names, path, m.ctx) {
                    tables.append(t)
                }
            }
            // Dedupe in order; each table is expanded once, so embed cycles end.
            var seen = [Bool](repeating: false, count: schema.tables.count)
            var ordered: [Int] = []
            ordered.reserveCapacity(tables.count)
            var i = 0
            while i < tables.count {
                let t = tables[i]
                i += 1
                if seen[t] { continue }
                seen[t] = true
                ordered.append(t)
                if let children = embeds[t] {
                    tables.append(contentsOf: children.filter { !seen[$0] })
                }
            }
            switch m.target {
            case .group(let g): schema.groups[g].tables = ordered
            case .diagram(let d): schema.diagrams[d].tables = ordered
            }
        }
    }
}
