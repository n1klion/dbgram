// Port of schematic-core `model.rs`: the schema model, what a `.schm` file means.
// Built by `Lower.swift`; its JSON encoding is identical to Rust's serde output:
// `Option::None` is `null` (never omitted), `Value`/`TypeArg` are adjacently tagged
// (`{"kind": ..., "value": ...}`), `Table.owner` is a two-element array, field names are snake_case.

public struct Schema: Equatable, Sendable, Codable {
    public var project: Project?
    public var databases: [Database]
    /// Every table-like object of every database: tables, collections, embeds (named and inline), views,
    /// materialized views, dictionaries. Other parts of the model point here by index.
    public var tables: [Table]
    public var refs: [Ref]
    public var enums: [Enum]
    public var groups: [Group]
    public var diagrams: [Diagram]
    public var diagnostics: [Diagnostic]

    public init(
        project: Project? = nil, databases: [Database] = [], tables: [Table] = [], refs: [Ref] = [],
        enums: [Enum] = [], groups: [Group] = [], diagrams: [Diagram] = [], diagnostics: [Diagnostic] = []
    ) {
        self.project = project
        self.databases = databases
        self.tables = tables
        self.refs = refs
        self.enums = enums
        self.groups = groups
        self.diagrams = diagrams
        self.diagnostics = diagnostics
    }

    enum CodingKeys: String, CodingKey {
        case project, databases, tables, refs, enums, groups, diagrams, diagnostics
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(project, forKey: .project)
        try c.encode(databases, forKey: .databases)
        try c.encode(tables, forKey: .tables)
        try c.encode(refs, forKey: .refs)
        try c.encode(enums, forKey: .enums)
        try c.encode(groups, forKey: .groups)
        try c.encode(diagrams, forKey: .diagrams)
        try c.encode(diagnostics, forKey: .diagnostics)
    }

    public var hasErrors: Bool {
        diagnostics.contains { $0.severity == .error }
    }

    public func table(_ id: String) -> Table? {
        tables.first { $0.id == id }
    }

    public func tableIndex(_ id: String) -> Int? {
        tables.firstIndex { $0.id == id }
    }

    public func database(_ name: String) -> Database? {
        databases.first { $0.name == name }
    }

    /// `db.table.column` for a column, the id used to anchor comments.
    public func columnId(table: Int, column: Int) -> String {
        "\(tables[table].id).\(tables[table].columns[column].name)"
    }
}

public struct Project: Equatable, Sendable, Codable {
    public var name: String?
    public var note: String?
    public var options: [Opt]
    public var span: Span

    public init(name: String?, note: String?, options: [Opt], span: Span) {
        self.name = name
        self.note = note
        self.options = options
        self.span = span
    }

    enum CodingKeys: String, CodingKey { case name, note, options, span }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(note, forKey: .note)
        try c.encode(options, forKey: .options)
        try c.encode(span, forKey: .span)
    }
}

/// The database engine; the raw value is the JSON value and the canonical keyword.
public enum Engine: String, Equatable, Sendable, Codable {
    case postgres
    case mongoDb = "mongodb"
    case clickHouse = "clickhouse"

    public static func fromKeyword(_ kw: String) -> Engine? {
        switch kw.asciiLowercased() {
        case "postgres", "postgresql": .postgres
        case "mongodb", "mongo": .mongoDb
        case "clickhouse": .clickHouse
        default: nil
        }
    }

    public var name: String { rawValue }
}

public struct Database: Equatable, Sendable, Codable {
    public var name: String
    public var engine: Engine
    public var note: String?
    public var options: [Opt]
    public var span: Span
    public var nameSpan: Span

    public init(name: String, engine: Engine, note: String?, options: [Opt], span: Span, nameSpan: Span) {
        self.name = name
        self.engine = engine
        self.note = note
        self.options = options
        self.span = span
        self.nameSpan = nameSpan
    }

    enum CodingKeys: String, CodingKey {
        case name, engine, note, options, span
        case nameSpan = "name_span"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(engine, forKey: .engine)
        try c.encode(note, forKey: .note)
        try c.encode(options, forKey: .options)
        try c.encode(span, forKey: .span)
        try c.encode(nameSpan, forKey: .nameSpan)
    }
}

public enum TableKind: String, Equatable, Sendable, Codable {
    case table
    case collection
    /// An embedded document type (MongoDB), named or inline.
    case embed
    case view
    case materializedView = "materialized_view"
    case dictionary

    public var keyword: String {
        switch self {
        case .table: "table"
        case .collection: "collection"
        case .embed: "embed"
        case .view: "view"
        case .materializedView: "materialized view"
        case .dictionary: "dictionary"
        }
    }
}

/// `(table, column)` of the column an inline embed is written in. Encoded as `[table, column]`.
public struct Owner: Equatable, Sendable, Codable {
    public var table: Int
    public var column: Int

    public init(table: Int, column: Int) {
        self.table = table
        self.column = column
    }

    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        table = try c.decode(Int.self)
        column = try c.decode(Int.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(table)
        try c.encode(column)
    }
}

public struct Table: Equatable, Sendable, Codable {
    /// `db.name`, `db.schema.name`, or `db.collection.field` for an inline embed. Layouts and comments are keyed by it.
    public var id: String
    public var database: Int
    public var kind: TableKind
    /// PostgreSQL schema (`billing` in `billing.invoices`); `nil` means `public`.
    public var schema: String?
    /// The name inside the database: `invoices`, or `orders.shipping` for an inline embed.
    public var name: String
    public var columns: [Column]
    public var indexes: [Index]
    public var color: String?
    public var note: String?
    /// `as:` of a view.
    public var query: String?
    /// For an inline embed: the table and column it is written in.
    public var owner: Owner?
    /// Engine-specific settings (`engine`, `order_by`, `to`, ...) and unknown ones.
    public var options: [Opt]
    public var span: Span
    public var nameSpan: Span

    public init(
        id: String, database: Int, kind: TableKind, schema: String?, name: String, columns: [Column] = [],
        indexes: [Index] = [], color: String? = nil, note: String? = nil, query: String? = nil,
        owner: Owner? = nil, options: [Opt] = [], span: Span, nameSpan: Span
    ) {
        self.id = id
        self.database = database
        self.kind = kind
        self.schema = schema
        self.name = name
        self.columns = columns
        self.indexes = indexes
        self.color = color
        self.note = note
        self.query = query
        self.owner = owner
        self.options = options
        self.span = span
        self.nameSpan = nameSpan
    }

    enum CodingKeys: String, CodingKey {
        case id, database, kind, schema, name, columns, indexes, color, note, query, owner, options, span
        case nameSpan = "name_span"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(database, forKey: .database)
        try c.encode(kind, forKey: .kind)
        try c.encode(schema, forKey: .schema)
        try c.encode(name, forKey: .name)
        try c.encode(columns, forKey: .columns)
        try c.encode(indexes, forKey: .indexes)
        try c.encode(color, forKey: .color)
        try c.encode(note, forKey: .note)
        try c.encode(query, forKey: .query)
        try c.encode(owner, forKey: .owner)
        try c.encode(options, forKey: .options)
        try c.encode(span, forKey: .span)
        try c.encode(nameSpan, forKey: .nameSpan)
    }

    /// The name with its PostgreSQL schema: `billing.invoices`.
    public var localName: String {
        if let schema { return "\(schema).\(name)" }
        return name
    }

    public func column(_ name: String) -> Int? {
        columns.firstIndex { $0.name == name }
    }

    public func option(_ key: String) -> Opt? {
        options.first { $0.key == key }
    }

    public func primaryKey() -> [Int] {
        let cols = columns.indices.filter { columns[$0].pk }
        if !cols.isEmpty { return cols }
        guard let ix = indexes.first(where: { $0.pk }) else { return [] }
        return ix.columns.compactMap { $0.isExpression ? nil : column($0.expr) }
    }
}

public struct Column: Equatable, Sendable, Codable {
    public var name: String
    public var ty: TypeExpr
    public var pk: Bool
    public var notNull: Bool
    public var unique: Bool
    public var increment: Bool
    public var `default`: Value?
    public var note: String?
    /// Set when any relationship uses this column as its foreign key.
    public var fk: Bool
    /// The embedded document this field holds (MongoDB).
    public var embed: Int?
    /// The enum this column's type names.
    public var enumType: Int?
    /// Engine-specific settings (`check`, `codec`, ...) and unknown ones.
    public var options: [Opt]
    public var span: Span
    public var nameSpan: Span

    public init(
        name: String, ty: TypeExpr, pk: Bool = false, notNull: Bool = false, unique: Bool = false,
        increment: Bool = false, default: Value? = nil, note: String? = nil, fk: Bool = false,
        embed: Int? = nil, enumType: Int? = nil, options: [Opt] = [], span: Span, nameSpan: Span
    ) {
        self.name = name
        self.ty = ty
        self.pk = pk
        self.notNull = notNull
        self.unique = unique
        self.increment = increment
        self.default = `default`
        self.note = note
        self.fk = fk
        self.embed = embed
        self.enumType = enumType
        self.options = options
        self.span = span
        self.nameSpan = nameSpan
    }

    enum CodingKeys: String, CodingKey {
        case name, ty, pk, unique, increment, note, fk, embed, options, span
        case notNull = "not_null"
        case `default`
        case enumType = "enum_type"
        case nameSpan = "name_span"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(ty, forKey: .ty)
        try c.encode(pk, forKey: .pk)
        try c.encode(notNull, forKey: .notNull)
        try c.encode(unique, forKey: .unique)
        try c.encode(increment, forKey: .increment)
        try c.encode(`default`, forKey: .default)
        try c.encode(note, forKey: .note)
        try c.encode(fk, forKey: .fk)
        try c.encode(embed, forKey: .embed)
        try c.encode(enumType, forKey: .enumType)
        try c.encode(options, forKey: .options)
        try c.encode(span, forKey: .span)
        try c.encode(nameSpan, forKey: .nameSpan)
    }

    public var nullable: Bool { !notNull && !pk }
}

public struct TypeExpr: Equatable, Sendable, Codable {
    /// The type as written, with whitespace collapsed: `varchar(255)`, `LowCardinality(Nullable(String))`, `int[]`.
    public var text: String
    /// The name without arguments and array suffixes: `varchar`, `LowCardinality`, `timestamp with time zone`.
    public var name: String
    public var args: [TypeArg]
    /// Number of `[]` suffixes.
    public var arrayDims: UInt8
    public var span: Span

    public init(text: String, name: String, args: [TypeArg], arrayDims: UInt8, span: Span) {
        self.text = text
        self.name = name
        self.args = args
        self.arrayDims = arrayDims
        self.span = span
    }

    enum CodingKeys: String, CodingKey {
        case text, name, args, span
        case arrayDims = "array_dims"
    }
}

/// Encoded as `{"kind": "type" | "literal", "value": ...}`.
public enum TypeArg: Equatable, Sendable, Codable {
    case type(TypeExpr)
    /// A number, string or anything else, as written: `255`, `'UTC'`, `'a' = 1`.
    case literal(String)

    enum CodingKeys: String, CodingKey { case kind, value }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "type": self = .type(try c.decode(TypeExpr.self, forKey: .value))
        case "literal": self = .literal(try c.decode(String.self, forKey: .value))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown kind \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .type(let t):
            try c.encode("type", forKey: .kind)
            try c.encode(t, forKey: .value)
        case .literal(let s):
            try c.encode("literal", forKey: .kind)
            try c.encode(s, forKey: .value)
        }
    }
}

public struct Index: Equatable, Sendable, Codable {
    public var columns: [IndexPart]
    public var pk: Bool
    public var unique: Bool
    public var name: String?
    /// `type:` (btree, gin, minmax, ...).
    public var kind: String?
    public var note: String?
    public var options: [Opt]
    public var span: Span

    public init(
        columns: [IndexPart], pk: Bool = false, unique: Bool = false, name: String? = nil, kind: String? = nil,
        note: String? = nil, options: [Opt] = [], span: Span
    ) {
        self.columns = columns
        self.pk = pk
        self.unique = unique
        self.name = name
        self.kind = kind
        self.note = note
        self.options = options
        self.span = span
    }

    enum CodingKeys: String, CodingKey { case columns, pk, unique, name, kind, note, options, span }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(columns, forKey: .columns)
        try c.encode(pk, forKey: .pk)
        try c.encode(unique, forKey: .unique)
        try c.encode(name, forKey: .name)
        try c.encode(kind, forKey: .kind)
        try c.encode(note, forKey: .note)
        try c.encode(options, forKey: .options)
        try c.encode(span, forKey: .span)
    }
}

public struct IndexPart: Equatable, Sendable, Codable {
    /// A column name, or the expression text when `isExpression`.
    public var expr: String
    public var isExpression: Bool
    /// `asc`, `desc`, `text`, `hashed`, `2dsphere`.
    public var order: String?
    public var span: Span

    public init(expr: String, isExpression: Bool, order: String?, span: Span) {
        self.expr = expr
        self.isExpression = isExpression
        self.order = order
        self.span = span
    }

    enum CodingKeys: String, CodingKey {
        case expr, order, span
        case isExpression = "is_expression"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(expr, forKey: .expr)
        try c.encode(isExpression, forKey: .isExpression)
        try c.encode(order, forKey: .order)
        try c.encode(span, forKey: .span)
    }
}

public enum RefKind: String, Equatable, Sendable, Codable {
    /// A foreign key written with `ref`.
    case reference
    /// A field holding an embedded document: `from` is the field, `to` the embed.
    case embedding
    /// Data flow of a view: `from` is the source, `to` the view (or the view and its `to:` target).
    case lineage
}

public enum Cardinality: String, Equatable, Sendable, Codable {
    case one
    case many
}

public struct Endpoint: Equatable, Sendable, Codable {
    public var table: Int
    /// Empty when the relationship attaches to the table itself (embed side of an embedding, lineage).
    public var columns: [Int]
    public var cardinality: Cardinality

    public init(table: Int, columns: [Int], cardinality: Cardinality) {
        self.table = table
        self.columns = columns
        self.cardinality = cardinality
    }
}

public struct Ref: Equatable, Sendable, Codable {
    public var kind: RefKind
    public var name: String?
    public var from: Endpoint
    public var to: Endpoint
    public var onDelete: String?
    public var onUpdate: String?
    public var color: String?
    public var note: String?
    /// The two tables are in different databases.
    public var crossDatabase: Bool
    /// The foreign key columns are nullable, so a row doesn't need a match.
    public var optional: Bool
    public var span: Span

    public init(
        kind: RefKind, name: String?, from: Endpoint, to: Endpoint, onDelete: String? = nil,
        onUpdate: String? = nil, color: String? = nil, note: String? = nil, crossDatabase: Bool = false,
        optional: Bool = false, span: Span
    ) {
        self.kind = kind
        self.name = name
        self.from = from
        self.to = to
        self.onDelete = onDelete
        self.onUpdate = onUpdate
        self.color = color
        self.note = note
        self.crossDatabase = crossDatabase
        self.optional = optional
        self.span = span
    }

    enum CodingKeys: String, CodingKey {
        case kind, name, from, to, color, note, optional, span
        case onDelete = "on_delete"
        case onUpdate = "on_update"
        case crossDatabase = "cross_database"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(name, forKey: .name)
        try c.encode(from, forKey: .from)
        try c.encode(to, forKey: .to)
        try c.encode(onDelete, forKey: .onDelete)
        try c.encode(onUpdate, forKey: .onUpdate)
        try c.encode(color, forKey: .color)
        try c.encode(note, forKey: .note)
        try c.encode(crossDatabase, forKey: .crossDatabase)
        try c.encode(optional, forKey: .optional)
        try c.encode(span, forKey: .span)
    }

    private var fromIsParent: Bool { from.cardinality == .one && to.cardinality == .many }

    /// The side holding the foreign key (the "many" side, or the left side of a one-to-one).
    public var child: Endpoint { fromIsParent ? to : from }

    /// The side being pointed at.
    public var parent: Endpoint { fromIsParent ? from : to }
}

public struct Enum: Equatable, Sendable, Codable {
    /// `db.name`.
    public var id: String
    public var database: Int
    public var name: String
    public var values: [EnumValue]
    public var note: String?
    public var span: Span

    public init(id: String, database: Int, name: String, values: [EnumValue] = [], note: String? = nil, span: Span) {
        self.id = id
        self.database = database
        self.name = name
        self.values = values
        self.note = note
        self.span = span
    }

    enum CodingKeys: String, CodingKey { case id, database, name, values, note, span }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(database, forKey: .database)
        try c.encode(name, forKey: .name)
        try c.encode(values, forKey: .values)
        try c.encode(note, forKey: .note)
        try c.encode(span, forKey: .span)
    }
}

public struct EnumValue: Equatable, Sendable, Codable {
    public var name: String
    public var note: String?
    public var span: Span

    public init(name: String, note: String? = nil, span: Span) {
        self.name = name
        self.note = note
        self.span = span
    }

    enum CodingKeys: String, CodingKey { case name, note, span }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(note, forKey: .note)
        try c.encode(span, forKey: .span)
    }
}

public struct Group: Equatable, Sendable, Codable {
    public var name: String
    public var color: String?
    public var note: String?
    public var tables: [Int]
    public var span: Span

    public init(name: String, color: String? = nil, note: String? = nil, tables: [Int] = [], span: Span) {
        self.name = name
        self.color = color
        self.note = note
        self.tables = tables
        self.span = span
    }

    enum CodingKeys: String, CodingKey { case name, color, note, tables, span }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(color, forKey: .color)
        try c.encode(note, forKey: .note)
        try c.encode(tables, forKey: .tables)
        try c.encode(span, forKey: .span)
    }
}

public struct Diagram: Equatable, Sendable, Codable {
    public var name: String
    public var note: String?
    public var tables: [Int]
    public var span: Span

    public init(name: String, note: String? = nil, tables: [Int] = [], span: Span) {
        self.name = name
        self.note = note
        self.tables = tables
        self.span = span
    }

    enum CodingKeys: String, CodingKey { case name, note, tables, span }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(note, forKey: .note)
        try c.encode(tables, forKey: .tables)
        try c.encode(span, forKey: .span)
    }
}

/// A setting kept as data: engine options, unknown settings.
public struct Opt: Equatable, Sendable, Codable {
    /// Lower-case key with words joined by `_`: `order_by`, `on_delete`.
    public var key: String
    public var value: Value
    public var span: Span

    public init(key: String, value: Value, span: Span) {
        self.key = key
        self.value = value
        self.span = span
    }
}

/// Encoded as `{"kind": "flag" | "str" | ..., "value": ...}`; `flag` and `null` have no `value`.
public enum Value: Equatable, Sendable, Codable {
    /// A setting without `:`.
    case flag
    case str(String)
    case num(String)
    case bool(Bool)
    case null
    case expr(String)
    case color(String)
    /// A name or path: `MergeTree`, `events.page_views`, `cascade`.
    case name(String)
    /// `(a, b)`: a list of values.
    case list([Value])
    /// Anything else, as written: `no action`, `toYYYYMM(ts)`.
    case raw(String)

    enum CodingKeys: String, CodingKey { case kind, value }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        switch kind {
        case "flag": self = .flag
        case "null": self = .null
        case "str": self = .str(try c.decode(String.self, forKey: .value))
        case "num": self = .num(try c.decode(String.self, forKey: .value))
        case "bool": self = .bool(try c.decode(Bool.self, forKey: .value))
        case "expr": self = .expr(try c.decode(String.self, forKey: .value))
        case "color": self = .color(try c.decode(String.self, forKey: .value))
        case "name": self = .name(try c.decode(String.self, forKey: .value))
        case "list": self = .list(try c.decode([Value].self, forKey: .value))
        case "raw": self = .raw(try c.decode(String.self, forKey: .value))
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown kind \(kind)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .flag: try c.encode("flag", forKey: .kind)
        case .null: try c.encode("null", forKey: .kind)
        case .str(let s): try c.encode("str", forKey: .kind); try c.encode(s, forKey: .value)
        case .num(let s): try c.encode("num", forKey: .kind); try c.encode(s, forKey: .value)
        case .bool(let b): try c.encode("bool", forKey: .kind); try c.encode(b, forKey: .value)
        case .expr(let s): try c.encode("expr", forKey: .kind); try c.encode(s, forKey: .value)
        case .color(let s): try c.encode("color", forKey: .kind); try c.encode(s, forKey: .value)
        case .name(let s): try c.encode("name", forKey: .kind); try c.encode(s, forKey: .value)
        case .list(let v): try c.encode("list", forKey: .kind); try c.encode(v, forKey: .value)
        case .raw(let s): try c.encode("raw", forKey: .kind); try c.encode(s, forKey: .value)
        }
    }

    /// The value as plain text, for display and for SQL generation.
    public var text: String {
        switch self {
        case .flag: "true"
        case .str(let s), .num(let s), .expr(let s), .color(let s), .name(let s), .raw(let s): s
        case .bool(let b): b ? "true" : "false"
        case .null: "null"
        case .list(let items): "(" + items.map(\.text).joined(separator: ", ") + ")"
        }
    }
}
