import DBGramCore
import SchmKit

/// Human-readable pieces of a relationship, shared by the canvas tooltip and the inspector.
struct RelationText {
    let ref: DiagramRef

    init(_ ref: DiagramRef) { self.ref = ref }

    var from: String { Self.endpoint(ref.from) }
    var to: String { Self.endpoint(ref.to) }

    var kind: String {
        switch ref.kind {
        case .embedding: return "embedded document"
        case .lineage: return "data lineage"
        case .reference: break
        }
        let base: String
        switch (ref.from.cardinality, ref.to.cardinality) {
        case (.many, .one): base = "many-to-one"
        case (.one, .many): base = "one-to-many"
        case (.one, .one): base = "one-to-one"
        case (.many, .many): base = "many-to-many"
        }
        var text = ref.from.isOptional || ref.to.isOptional ? base + ", optional" : base
        if ref.crossDatabase { text += ", across databases" }
        return text
    }

    /// "one", "many", "zero or one", "zero or many".
    static func side(_ e: RefEnd) -> String {
        let base = e.cardinality == .many ? "many" : "one"
        return e.isOptional ? "zero or \(base)" : base
    }

    /// The operator as written in a `ref`: `>`, `<`, `-` or `<>`.
    var op: String {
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
    var sentence: String {
        switch ref.kind {
        case .embedding:
            return "\(Self.endpoint(ref.from)) holds \(ref.from.cardinality == .many ? "an array of " : "a ")document of type \(ref.to.table). The document is stored inside its parent, not in a collection of its own."
        case .lineage:
            return "Data flows from \(ref.from.table) into \(ref.to.table)."
        case .reference:
            break
        }
        var notes: [String] = []
        // The side that is pointed at is optional: a row on the other side may have no match.
        if ref.to.isOptional { notes.append("A row of \(ref.from.table) may have no matching \(ref.to.table).") }
        if ref.from.isOptional { notes.append("A row of \(ref.to.table) may have no matching \(ref.from.table).") }
        if ref.crossDatabase {
            notes.append("The two tables are in different databases, so no database enforces this relationship.")
        }
        return ([baseSentence] + notes).joined(separator: " ")
    }

    private var baseSentence: String {
        let child = ref.child, parent = ref.parent
        switch (ref.from.cardinality, ref.to.cardinality) {
        case (.one, .one):
            return "Each row of \(ref.from.table) matches at most one row of \(ref.to.table), and the other way round."
        case (.many, .many):
            return "Rows of \(ref.from.table) and \(ref.to.table) can be linked in any combination."
        default:
            return "Each row of \(child.table) points to one row of \(parent.table); a row of \(parent.table) can have many rows of \(child.table)."
        }
    }

    static func endpoint(_ e: RefEnd) -> String {
        if e.columns.isEmpty { return e.table }
        return e.columns.count == 1 ? "\(e.table).\(e.columns[0])" : "\(e.table).(\(e.columns.joined(separator: ", ")))"
    }
}
