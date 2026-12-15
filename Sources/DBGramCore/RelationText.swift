import SchmKit

/// Human-readable pieces of a relationship, shared by the canvas tooltip and the inspector.
/// With the `model` it drops the database prefix from names (when the file has one database) and knows
/// whether a table holds documents or rows.
public struct RelationText {
    public let ref: DiagramRef
    let model: DiagramModel?

    public init(_ ref: DiagramRef, model: DiagramModel? = nil) {
        self.ref = ref
        self.model = model
    }

    public var from: String { Self.endpoint(ref.from, model: model) }
    public var to: String { Self.endpoint(ref.to, model: model) }

    /// A table as written in text: `orders.items` when the file has one database, `app.orders.items` when it has several.
    public static func name(_ id: String, model: DiagramModel?) -> String {
        guard let model, !model.showsDatabase, let t = model.table(id: id) else { return id }
        return t.displayName
    }

    /// `orders.items.productId`, `main.users.id`, `a.(x, y)`.
    public static func endpoint(_ e: RefEnd, model: DiagramModel? = nil) -> String {
        let table = name(e.table, model: model)
        if e.columns.isEmpty { return table }
        return e.columns.count == 1 ? "\(table).\(e.columns[0])" : "\(table).(\(e.columns.joined(separator: ", ")))"
    }

    private func name(_ id: String) -> String { Self.name(id, model: model) }

    private func engine(_ id: String) -> Engine? {
        model?.table(id: id).flatMap { model?.database(of: $0)?.engine }
    }

    /// What an entry of this table is called: "document" in MongoDB, "subdocument" in an embed, else "row".
    private func noun(_ id: String) -> String {
        if model?.table(id: id)?.kind == .embed { return "subdocument" }
        return engine(id) == .mongoDb ? "document" : "row"
    }

    private var isArrayEmbedding: Bool { ref.kind == .embedding && ref.to.cardinality == .many }
    private var isOptional: Bool { ref.from.isOptional || ref.to.isOptional }

    /// Short explanation of what the relationship is: "array of subdocuments", "one embedded document",
    /// "optional reference", "many-to-one".
    public var kind: String {
        switch ref.kind {
        case .embedding:
            return (isArrayEmbedding ? "array of subdocuments" : "one embedded document") + (isOptional ? ", optional" : "")
        case .lineage:
            return "data lineage"
        case .reference:
            break
        }
        var text: String
        if engine(ref.from.table) == .mongoDb {
            text = isOptional ? "optional reference" : "reference"
        } else {
            switch (ref.from.cardinality, ref.to.cardinality) {
            case (.many, .one): text = "many-to-one"
            case (.one, .many): text = "one-to-many"
            case (.one, .one): text = "one-to-one"
            case (.many, .many): text = "many-to-many"
            }
            if isOptional { text += ", optional" }
        }
        if ref.crossDatabase { text += ", across databases" }
        return text
    }

    /// "one", "many", "zero or one", "zero or many".
    public static func side(_ e: RefEnd) -> String {
        let base = e.cardinality == .many ? "many" : "one"
        return e.isOptional ? "zero or \(base)" : base
    }

    /// The operator as written in a `ref`: `>`, `<`, `-` or `<>`; `⊃` for an embedded document.
    public var op: String {
        switch ref.kind {
        case .embedding: return "⊃"
        case .lineage: return "⇢"
        case .reference: break
        }
        switch (ref.from.cardinality, ref.to.cardinality) {
        case (.many, .one): return ">"
        case (.one, .many): return "<"
        case (.one, .one): return "-"
        case (.many, .many): return "<>"
        }
    }

    /// A plain-language explanation, e.g. "Each row of sessions points to one row of users;
    /// a row of users can have many rows of sessions."
    public var sentence: String {
        switch ref.kind {
        case .embedding: return embeddingSentence
        case .lineage: return "Data flows from \(name(ref.from.table)) into \(name(ref.to.table))."
        case .reference: break
        }
        var notes: [String] = []
        // The side that is pointed at is optional: an entry on the other side may have no match.
        if ref.to.isOptional {
            notes.append("A \(noun(ref.from.table)) of \(name(ref.from.table)) may have no matching \(noun(ref.to.table)) in \(name(ref.to.table)).")
        }
        if ref.from.isOptional {
            notes.append("A \(noun(ref.to.table)) of \(name(ref.to.table)) may have no matching \(noun(ref.from.table)) in \(name(ref.from.table)).")
        }
        if ref.crossDatabase {
            notes.append("The two sides are in different databases, so no database enforces this relationship.")
        }
        return ([baseSentence] + notes).joined(separator: " ")
    }

    private var embeddingSentence: String {
        let field = ref.from.columns.first ?? "?"
        let named = model?.table(id: ref.to.table).map { !$0.isInlineEmbed } ?? false
        var text = "Each \(noun(ref.from.table)) of \(name(ref.from.table)) holds "
        text += isArrayEmbedding ? "an array of subdocuments" : "one embedded document"
        text += " in \(field)"
        if named { text += " (type \(name(ref.to.table)))" }
        text += isArrayEmbedding
            ? ". They are stored inside the parent, not in a collection of their own."
            : ". It is stored inside the parent, not in a collection of its own."
        if isOptional { text += " The field may be absent." }
        return text
    }

    private var baseSentence: String {
        let child = ref.child.table, parent = ref.parent.table
        switch (ref.from.cardinality, ref.to.cardinality) {
        case (.one, .one):
            return "Each \(noun(ref.from.table)) of \(name(ref.from.table)) matches at most one \(noun(ref.to.table)) of \(name(ref.to.table)), and the other way round."
        case (.many, .many):
            return "\(noun(ref.from.table).capitalized)s of \(name(ref.from.table)) and \(name(ref.to.table)) can be linked in any combination."
        default:
            return "Each \(noun(child)) of \(name(child)) points to one \(noun(parent)) of \(name(parent)); a \(noun(parent)) of \(name(parent)) can have many \(noun(child))s of \(name(child))."
        }
    }
}
