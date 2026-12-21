// Port of schematic-core `check.rs`.
//
// Per-engine checks on the finished model: allowed constructs, known types and settings, duplicate names.

func runChecks(_ schema: Schema, _ diags: inout [Diagnostic]) {
    duplicates(schema, &diags)
    let defined = DefinedTypes(schema)
    for t in schema.tables {
        let engine = schema.databases[t.database].engine
        if !kindAllowed(engine, t.kind) {
            let msg =
                t.owner != nil
                ? "embedded documents are only available in mongodb, not in \(engine.name)"
                : "`\(t.kind.keyword)` is not available in a \(engine.name) database"
            diags.append(.error("not-supported", t.nameSpan, msg))
        }
        tableOptions(engine, t, &diags)
        for c in t.columns {
            column(defined, engine, t, c, &diags)
        }
        for i in t.indexes {
            index(engine, t, i, &diags)
        }
        if engine == .clickHouse {
            clickhouseEngine(t, &diags)
        }
    }
    for e in schema.enums {
        let engine = schema.databases[e.database].engine
        if engine == .clickHouse {
            diags.append(
                .error(
                    "not-supported", e.span,
                    "`enum` is not available in a clickhouse database; use the `Enum8('a' = 1, ...)` type"))
        }
    }
}

/// Types defined in the schema (enum or embed), looked up by name. Rust scans the lists for every unknown
/// type; the sets give the same answer without quadratic work.
private struct DefinedTypes {
    var enumIds: Set<String> = []
    var enumLocal: Set<String> = []  // "<database>\u{0}<name>"
    var embedIds: Set<String> = []

    init(_ schema: Schema) {
        for e in schema.enums {
            enumIds.insert(e.id)
            enumLocal.insert("\(e.database)\u{0}\(e.name)")
        }
        for t in schema.tables where t.kind == .embed { embedIds.insert(t.id) }
    }

    func contains(_ name: String, database: Int) -> Bool {
        enumIds.contains(name) || enumLocal.contains("\(database)\u{0}\(name)") || embedIds.contains(name)
    }
}

private func kindAllowed(_ engine: Engine, _ kind: TableKind) -> Bool {
    switch engine {
    case .postgres: return kind == .table || kind == .view || kind == .materializedView
    case .mongoDb: return kind == .collection || kind == .embed || kind == .view
    case .clickHouse: return kind == .table || kind == .view || kind == .materializedView || kind == .dictionary
    }
}

private func duplicates(_ schema: Schema, _ diags: inout [Diagnostic]) {
    func report(_ items: [(String, Span)], _ what: String, _ diags: inout [Diagnostic]) {
        var seen = Set<String>()
        for (name, span) in items where !seen.insert(name).inserted {
            diags.append(.error("duplicate", span, "\(what) `\(name)` is defined twice"))
        }
    }
    report(schema.databases.map { ($0.name, $0.nameSpan) }, "database", &diags)
    report(schema.tables.map { ($0.id, $0.nameSpan) }, "table", &diags)
    report(schema.enums.map { ($0.id, $0.span) }, "enum", &diags)
    report(schema.groups.map { ($0.name, $0.span) }, "group", &diags)
    report(schema.diagrams.map { ($0.name, $0.span) }, "diagram", &diags)
    for t in schema.tables {
        var seen = Set<String>()
        for c in t.columns where !seen.insert(c.name).inserted {
            diags.append(.error("duplicate", c.nameSpan, "column `\(c.name)` is defined twice in `\(t.id)`"))
        }
    }
    for e in schema.enums {
        var seen = Set<String>()
        for v in e.values where !seen.insert(v.name).inserted {
            diags.append(.error("duplicate", v.span, "value `\(v.name)` is listed twice in `\(e.id)`"))
        }
    }
}

private func tableOptions(_ engine: Engine, _ t: Table, _ diags: inout [Diagnostic]) {
    let known: [String]
    switch (engine, t.kind) {
    case (.clickHouse, .table):
        known = ["engine", "order_by", "partition_by", "primary_key", "sample_by", "ttl", "settings", "cluster"]
    case (.clickHouse, .materializedView):
        known = ["to", "from", "engine", "order_by", "partition_by", "primary_key", "populate", "cluster"]
    case (.clickHouse, .view): known = ["from", "cluster"]
    case (.clickHouse, .dictionary): known = ["source", "layout", "lifetime", "range", "cluster"]
    case (.postgres, .table): known = ["partition_by", "inherits", "unlogged"]
    case (.postgres, .view), (.postgres, .materializedView): known = ["from"]
    case (.mongoDb, .collection): known = ["capped", "size", "max", "validation", "timeseries", "expire_after"]
    case (.mongoDb, .view): known = ["from", "pipeline"]
    default: known = []
    }
    for o in t.options where !known.contains(o.key) {
        diags.append(
            .warning("unknown-setting", o.span, "unknown setting `\(o.key)` for a \(engine.name) \(t.kind.keyword)"))
    }
}

private func column(_ defined: DefinedTypes, _ engine: Engine, _ t: Table, _ c: Column, _ diags: inout [Diagnostic]) {
    let known: [String]
    switch engine {
    case .postgres: known = ["check"]
    case .clickHouse: known = ["codec", "materialized", "alias", "ttl", "ephemeral"]
    case .mongoDb: known = []
    }
    for o in c.options where !known.contains(o.key) {
        diags.append(.warning("unknown-setting", o.span, "unknown column setting `\(o.key)` for \(engine.name)"))
    }
    if c.ty.name.isEmpty || c.embed != nil || c.enumType != nil { return }
    checkType(defined, engine, t, c.ty, &diags)
}

private func checkType(_ defined: DefinedTypes, _ engine: Engine, _ t: Table, _ ty: TypeExpr, _ diags: inout [Diagnostic]) {
    let name = ty.name
    let known: Bool
    switch engine {
    case .postgres: known = isPostgresType(name)
    case .mongoDb: known = isMongoType(name)
    case .clickHouse: known = isClickhouseType(name)
    }
    // A type defined elsewhere in the schema (enum or embed by full id) is fine.
    if !known && !defined.contains(name, database: t.database) {
        diags.append(.warning("unknown-type", ty.span, "unknown \(engine.name) type `\(name)`"))
    }
    if engine == .clickHouse {
        for arg in ty.args {
            if case .type(let inner) = arg, takesTypeArgs(name) {
                checkType(defined, engine, t, inner, &diags)
            }
        }
    }
}

private func index(_ engine: Engine, _ t: Table, _ i: Index, _ diags: inout [Diagnostic]) {
    let known: [String]
    switch engine {
    case .postgres: known = ["where", "include", "using"]
    case .mongoDb: known = ["sparse", "ttl", "expire_after", "partial"]
    case .clickHouse: known = ["granularity"]
    }
    for o in i.options where !known.contains(o.key) {
        diags.append(.warning("unknown-setting", o.span, "unknown index setting `\(o.key)` for \(engine.name)"))
    }
    for p in i.columns {
        if !p.isExpression && t.column(p.expr) == nil {
            diags.append(.error("unresolved", p.span, "table `\(t.id)` has no column `\(p.expr)`"))
        }
        if let order = p.order, !["asc", "desc", "text", "hashed", "2dsphere", "2d"].contains(order) {
            diags.append(.error("invalid-value", p.span, "unknown index order `\(order)`"))
        }
    }
}

private func clickhouseEngine(_ t: Table, _ diags: inout [Diagnostic]) {
    if t.kind != .table { return }
    guard let engine = t.option("engine") else {
        diags.append(.warning("engine", t.nameSpan, "clickhouse table `\(t.id)` has no `engine`"))
        return
    }
    let name = engine.value.text
    if name.contains("MergeTree"), t.option("order_by") == nil, t.option("primary_key") == nil {
        diags.append(
            .warning("engine", engine.span, "a \(name) table needs `order_by` (use `order_by: tuple()` for no sorting)"))
    }
}

private let postgresTypes: Set<String> = [
        "smallint", "integer", "int", "int2", "int4", "int8", "bigint", "smallserial", "serial", "serial2",
        "serial4", "serial8", "bigserial", "decimal", "numeric", "real", "float4", "float8", "float",
        "double precision", "money", "text", "varchar", "character varying", "char", "character", "bpchar",
        "name", "citext", "bytea", "timestamp", "timestamptz", "timestamp with time zone",
        "timestamp without time zone", "date", "time", "timetz", "time with time zone",
        "time without time zone", "interval", "boolean", "bool", "uuid", "json", "jsonb", "xml", "inet",
        "cidr", "macaddr", "macaddr8", "point", "line", "lseg", "box", "path", "polygon", "circle", "bit",
        "varbit", "bit varying", "tsvector", "tsquery", "int4range", "int8range", "numrange", "tsrange",
        "tstzrange", "daterange", "int4multirange", "int8multirange", "nummultirange", "tsmultirange",
        "tstzmultirange", "datemultirange", "oid", "regclass", "hstore", "ltree", "geometry", "geography",
        "vector", "halfvec", "sparsevec", "pg_lsn", "txid_snapshot", "pg_snapshot",
]

private let mongoTypes: Set<String> = [
        "string", "number", "int", "int32", "integer", "long", "int64", "double", "float", "decimal",
        "decimal128", "boolean", "bool", "date", "timestamp", "objectid", "object", "array", "mixed", "any",
        "buffer", "bindata", "binary", "map", "uuid", "null", "regex", "javascript", "minkey", "maxkey",
]

private let clickhouseTypes: Set<String> = [
        "UInt8", "UInt16", "UInt32", "UInt64", "UInt128", "UInt256", "Int8", "Int16", "Int32", "Int64",
        "Int128", "Int256", "Float32", "Float64", "BFloat16", "Decimal", "Decimal32", "Decimal64",
        "Decimal128", "Decimal256", "Bool", "Boolean", "String", "FixedString", "UUID", "Date", "Date32",
        "DateTime", "DateTime64", "Time", "Time64", "Enum", "Enum8", "Enum16", "Array", "Tuple", "Map",
        "Nullable", "LowCardinality", "IPv4", "IPv6", "JSON", "Object", "Nested", "AggregateFunction",
        "SimpleAggregateFunction", "Point", "Ring", "LineString", "MultiLineString", "Polygon", "MultiPolygon",
        "Variant", "Dynamic", "Nothing", "IntervalSecond", "IntervalMinute", "IntervalHour", "IntervalDay",
        "IntervalWeek", "IntervalMonth", "IntervalQuarter", "IntervalYear",
]

private func isPostgresType(_ name: String) -> Bool {
    postgresTypes.contains(name.asciiLowercased())
}

/// The engine's own types for a type picker, in the usual spelling.
public func typeNames(_ engine: Engine) -> [String] {
    switch engine {
    case .postgres: postgresTypes.sorted()
    case .mongoDb: mongoTypeNames
    case .clickHouse: clickhouseTypes.sorted()
    }
}

/// `mongoTypes` is lower case because the names are case-insensitive; these are the names people write.
private let mongoTypeNames = [
        "Any", "Array", "BinData", "Boolean", "Buffer", "Date", "Decimal128", "Double", "Int", "Int32", "Int64",
        "JavaScript", "Long", "Map", "MaxKey", "MinKey", "Mixed", "Null", "Number", "ObjectId", "Object", "Regex",
        "String", "Timestamp", "UUID",
]

func isMongoType(_ name: String) -> Bool {
    mongoTypes.contains(name.asciiLowercased())
}

private func takesTypeArgs(_ name: String) -> Bool {
    switch name {
    case "Nullable", "LowCardinality", "Array", "Map", "Tuple", "Nested", "Variant", "SimpleAggregateFunction": true
    default: false
    }
}

private func isClickhouseType(_ name: String) -> Bool {
    // ClickHouse type names are case-sensitive, but a few common aliases are not.
    if clickhouseTypes.contains(name) { return true }
    switch name.asciiLowercased() {
    case "int", "integer", "bigint", "float", "double", "text", "bool", "boolean": return true
    default: return false
    }
}
