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
            return "data lineage" + (ref.crossDatabase ? ", across databases" : "")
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
        [sentenceWithoutActions, deleteSentence, updateSentence].compactMap { $0 }.joined(separator: " ")
    }

    /// `sentence` without the `on delete` / `on update` explanations, for the inspector that lists them under "Actions".
    public var sentenceWithoutActions: String {
        switch ref.kind {
        case .embedding: return embeddingSentence
        case .lineage: return lineageSentence
        case .reference: break
        }
        var notes: [String] = []
        if let composite = compositeNote { notes.append(composite) }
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

    // MARK: composite keys and actions

    /// "The key has 2 columns (order_id, line_no); they are matched together." Nil for a single column.
    public var compositeNote: String? {
        guard ref.kind == .reference, ref.from.columns.count > 1 else { return nil }
        return "The key has \(ref.from.columns.count) columns (\(ref.from.columns.joined(separator: ", "))) that are matched together with (\(ref.to.columns.joined(separator: ", ")))."
    }

    /// What happens to the rows that point at a row that is deleted, from `on delete`.
    public var deleteSentence: String? { ref.onDelete.map { Self.action($0, deleting: true, parent: parentText, child: childText, childNoun: childNoun) } }
    /// What happens when the key of the pointed-at row changes, from `on update`.
    public var updateSentence: String? { ref.onUpdate.map { Self.action($0, deleting: false, parent: parentText, child: childText, childNoun: childNoun) } }

    private var parentText: String { name(ref.parent.table) }
    private var childText: String { name(ref.child.table) }
    private var childNoun: String { noun(ref.child.table) }

    /// The action as a plain sentence: `cascade` -> "Deleting a row of users also deletes its rows in sessions."
    static func action(_ raw: String, deleting: Bool, parent: String, child: String, childNoun: String) -> String {
        let kind = raw.lowercased().replacingOccurrences(of: "_", with: " ").split(separator: " ").joined(separator: " ")
        let verb = deleting ? "Deleting a row of \(parent)" : "Changing the key of a row of \(parent)"
        let rows = "\(childNoun)s in \(child)"
        switch kind {
        case "cascade":
            return deleting ? "\(verb) also deletes its \(rows)." : "\(verb) updates the key in its \(rows) too."
        case "set null":
            return "\(verb) sets the key of its \(rows) to null."
        case "set default":
            return "\(verb) resets the key of its \(rows) to the default."
        case "restrict":
            return deleting ? "A row of \(parent) can't be deleted while \(childNoun)s in \(child) point to it."
                : "The key of a row of \(parent) can't change while \(childNoun)s in \(child) point to it."
        case "no action":
            return "\(verb) fails if \(childNoun)s in \(child) still point to it (checked at the end of the statement)."
        default:
            return "\(deleting ? "On delete" : "On update"): \(raw)."
        }
    }

    // MARK: lineage

    /// How a lineage line reads: the view reads from the source (`from:`) or writes into the target (`to:`).
    public enum LineageRole: Equatable, Sendable { case reads, writes }

    private func mentions(_ viewTable: SchmKit.Table?, _ key: String, _ other: SchmKit.Table?) -> Bool {
        guard let viewTable, let other,
              let text = viewTable.options.first(where: { $0.key == key })?.value.text else { return false }
        let words = text.split(whereSeparator: { "(), ".contains($0) }).map(String.init)
        return words.contains(other.id) || words.contains(other.localName) || words.contains(other.name)
    }

    /// For a lineage line: whether it is the view's `from` (the view reads) or `to` (the view writes).
    public var lineageRole: LineageRole? {
        guard ref.kind == .lineage, let model else { return nil }
        let a = model.file.table(ref.from.table), b = model.file.table(ref.to.table)
        if mentions(b, "from", a) { return .reads }
        if mentions(a, "to", b) { return .writes }
        return nil
    }

    /// The view a lineage line belongs to: the end that is not a plain source or target.
    public var lineageView: String? {
        switch lineageRole {
        case .reads: ref.to.table
        case .writes: ref.from.table
        case nil: nil
        }
    }

    /// What a table has to do with a lineage line, from its side: "Reads from x", "Writes to y", "Read by v", "Filled by v".
    public func lineageSummary(for table: String) -> String? {
        guard ref.kind == .lineage, let role = lineageRole else { return nil }
        switch (role, table == lineageView) {
        case (.reads, true): return "Reads from \(name(ref.from.table))"
        case (.reads, false): return "Read by \(name(ref.to.table))"
        case (.writes, true): return "Writes to \(name(ref.to.table))"
        case (.writes, false): return "Filled by \(name(ref.from.table))"
        }
    }

    /// "daily_views_mv reads from page_views and writes to daily_views." The whole flow of the view, not just this line.
    private var lineageSentence: String {
        guard let model, let view = lineageView else {
            return "Data flows from \(name(ref.from.table)) into \(name(ref.to.table))."
        }
        let file = model.file
        var reads: [String] = [], writes: [String] = []
        for r in file.refs where r.kind == .lineage {
            guard file.tables.indices.contains(r.from.table), file.tables.indices.contains(r.to.table) else { continue }
            let a = file.tables[r.from.table], b = file.tables[r.to.table]
            if b.id == view, mentions(b, "from", a) { reads.append(name(a.id)) }
            else if a.id == view, mentions(a, "to", b) { writes.append(name(b.id)) }
        }
        var parts: [String] = []
        if !reads.isEmpty { parts.append("reads from \(Self.list(reads))") }
        if !writes.isEmpty { parts.append("writes to \(Self.list(writes))") }
        return "\(name(view)) \(parts.joined(separator: " and "))."
    }

    /// `a`, `a and b`, `a, b and c`.
    static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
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
