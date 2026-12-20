import AppKit
import DBGramCore
import SchmKit
import SwiftUI

/// The text field that appears over a name on the canvas. Return or a click elsewhere commits, Esc cancels.
final class NameEditor: NSTextField, NSTextFieldDelegate {
    /// Where the name is drawn, in world coordinates.
    let worldRect: CGRect
    private let commit: (String) -> Void
    private var isDone = false

    init(text: String, worldRect: CGRect, font: NSFont, commit: @escaping (String) -> Void) {
        self.worldRect = worldRect
        self.commit = commit
        super.init(frame: .zero)
        stringValue = text
        self.font = font
        delegate = self
        isBordered = true
        drawsBackground = true
        focusRingType = .exterior
        usesSingleLineMode = true
        cell?.isScrollable = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): finish(commits: true)
        case #selector(NSResponder.cancelOperation(_:)): finish(commits: false)
        default: return false
        }
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) { finish(commits: true) }

    func finish(commits: Bool) {
        guard !isDone else { return }
        isDone = true
        let text = stringValue, canvas = superview
        if currentEditor() != nil { window?.makeFirstResponder(canvas) }
        removeFromSuperview()
        // The commit reloads the canvas, which must not happen while the window is still switching focus.
        if commits { DispatchQueue.main.async { [commit] in commit(text) } }
    }
}

/// A field by the table or inline document it is written in.
struct FieldID: Hashable {
    var table: String
    var column: String
}

extension SchmKit.Schema {
    func column(_ field: FieldID) -> SchmColumn? {
        table(field.table).flatMap { t in t.column(field.column).map { t.columns[$0] } }
    }

    func isFixed(_ field: FieldID) -> Bool {
        guard let table = table(field.table), let column = column(field) else { return true }
        return isFixed(column, in: table)
    }

    func engine(ofTable id: String) -> Engine { table(id).map { databases[$0.database].engine } ?? .postgres }
}

/// A type with a list of the ones valid for the engine, and whether there are many of it.
private struct TypeFields: View {
    @Binding var type: ElementType
    let choices: [String]
    var takesFocus = false
    let onSubmit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Array", isOn: $type.isArray).toggleStyle(.checkbox)
                .help("Many values of this type in one field")
            SearchList(title: "Type", text: $type.name, current: choices.contains(type.name) ? type.name : "", choices: choices, height: 180,
                       takesFocus: takesFocus, onPick: { type.name = $0 }, onSubmit: onSubmit)
        }
    }
}

/// Changes the type of a field.
struct TypePicker: View {
    let engine: Engine
    let choices: [String]
    let onPick: (String) -> Void
    @State private var type: ElementType

    init(file: SchmKit.Schema, field: FieldID, onPick: @escaping (String) -> Void) {
        engine = file.engine(ofTable: field.table)
        let column = file.column(field)
        let isDocument = column?.embed.map { file.tables[$0].owner != nil } ?? false
        // The fields of a document would have no place in another type.
        choices = isDocument ? ["Object"] : file.typeChoices(forTable: field.table)
        self.onPick = onPick
        var type = ElementType(column?.ty.text ?? "", engine: engine)
        if isDocument { type.name = "Object" }
        _type = State(initialValue: type)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TypeFields(type: $type, choices: choices, takesFocus: true, onSubmit: apply)
            HStack {
                Text("Parameters: varchar(50)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Apply", action: apply).buttonStyle(.borderedProminent).disabled(type.name.isEmpty)
            }
        }
        .padding(12)
        .frame(width: 280)
    }

    private func apply() { onPick(type.text(engine: engine)) }
}

/// A text field with the choices that contain its text.
struct SearchList: View {
    let title: String
    @Binding var text: String
    let current: String
    let choices: [String]
    let height: CGFloat
    var takesFocus = false
    let onPick: (String) -> Void
    let onSubmit: () -> Void
    @FocusState private var focused: Bool

    private var shown: [String] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty || text == current ? choices : choices.filter { $0.lowercased().contains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(title, text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.system(.callout, design: .monospaced))
                .focused($focused)
                .onSubmit(onSubmit)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown, id: \.self) { type in
                        Button { onPick(type) } label: {
                            HStack {
                                Text(type).font(.system(.callout, design: .monospaced))
                                Spacer()
                                if type == current { Image(systemName: "checkmark").font(.caption) }
                            }
                            .padding(.vertical, 3).padding(.horizontal, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(height: height)
        }
        .onAppear { if takesFocus { focused = true } }
    }
}

/// A new name for a table or field.
struct RenameForm: View {
    let title: String
    let onDone: (String) -> Void
    @State private var name: String
    @FocusState private var focused: Bool

    init(title: String, name: String, onDone: @escaping (String) -> Void) {
        self.title = title
        self.onDone = onDone
        _name = State(initialValue: name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).focused($focused).onSubmit { onDone(name) }
            HStack {
                Spacer()
                Button("Rename") { onDone(name) }.buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
        .frame(width: 260)
        .onAppear { focused = true }
    }
}

struct NewTableForm: View {
    let databases: [Database]
    let onAdd: (_ database: String, _ name: String) -> Void
    @State private var database: String
    @State private var name = ""
    @FocusState private var focused: Bool

    init(databases: [Database], selected: String, onAdd: @escaping (_ database: String, _ name: String) -> Void) {
        self.databases = databases
        self.onAdd = onAdd
        _database = State(initialValue: selected)
    }

    var body: some View {
        let isMongo = databases.first { $0.name == database }?.engine == .mongoDb
        VStack(alignment: .leading, spacing: 8) {
            Text(isMongo ? "New collection" : "New table").font(.headline)
            if databases.count > 1 {
                Picker("In", selection: $database) { ForEach(databases, id: \.name) { Text($0.name).tag($0.name) } }
            }
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).focused($focused).onSubmit { onAdd(database, name) }
            HStack {
                Spacer()
                Button("Add") { onAdd(database, name) }.buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
        .frame(width: 260)
        .onAppear { focused = true }
    }
}

struct NewColumnForm: View {
    let file: SchmKit.Schema
    /// The table, and the documents in it, that can get the field.
    let places: [String]
    let onAdd: (_ table: String, _ name: String, _ type: String) -> Void
    @State private var place: String
    @State private var name = ""
    @State private var type = ElementType(name: "", isArray: false)
    @FocusState private var focused: Bool

    init(file: SchmKit.Schema, places: [String], selected: String, onAdd: @escaping (_ table: String, _ name: String, _ type: String) -> Void) {
        self.file = file
        self.places = places
        self.onAdd = onAdd
        _place = State(initialValue: selected)
    }

    private var engine: Engine { file.engine(ofTable: places.first ?? place) }
    private var isComplete: Bool { ![name, type.name].contains { $0.trimmingCharacters(in: .whitespaces).isEmpty } }

    var body: some View {
        let isMongo = engine == .mongoDb
        VStack(alignment: .leading, spacing: 8) {
            Text(isMongo ? "New field" : "New column").font(.headline)
            if places.count > 1 {
                Picker("In", selection: $place) { ForEach(places, id: \.self) { Text(file.table($0)?.displayName ?? $0).tag($0) } }
            } else {
                Text("In \(file.table(place)?.displayName ?? place)").font(.callout).foregroundStyle(.secondary)
            }
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).focused($focused).onSubmit(add)
            TypeFields(type: $type, choices: file.typeChoices(forTable: places.first ?? place), onSubmit: add)
            if isMongo, type.name.lowercased() == "object" {
                Text("Its fields go inside: add them while it is selected.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Add", action: add).buttonStyle(.borderedProminent).disabled(!isComplete)
            }
        }
        .padding(12)
        .frame(width: 280)
        .onAppear { focused = true }
    }

    private func add() { if isComplete { onAdd(place, name, type.text(engine: engine)) } }
}

/// Makes or changes a relationship of one table: its column, the kind, and the column on the other side.
struct RefForm: View {
    let file: SchmKit.Schema
    let isNew: Bool
    let onDone: (RefSpec) -> Void
    @State private var spec: RefSpec
    @State private var search: String

    /// A new relationship that starts at `table`.
    init(file: SchmKit.Schema, table: SchmTable, column: String? = nil, onDone: @escaping (RefSpec) -> Void) {
        let column = column ?? (table.columns.first { !$0.pk && !$0.fk } ?? table.columns.first)?.name
        self.init(file: file, isNew: true, spec: RefSpec(from: .init(table: table.id, columns: [column ?? ""]), op: .gt, to: .init(table: "", columns: [])), onDone)
    }

    init(file: SchmKit.Schema, changing spec: RefSpec, onDone: @escaping (RefSpec) -> Void) {
        self.init(file: file, isNew: false, spec: spec, onDone)
    }

    private init(file: SchmKit.Schema, isNew: Bool, spec: RefSpec, _ onDone: @escaping (RefSpec) -> Void) {
        self.file = file
        self.isNew = isNew
        self.onDone = onDone
        _spec = State(initialValue: spec)
        _search = State(initialValue: spec.to.table)
    }

    /// The columns of a relationship over several columns stay; only its kind can change.
    private var isComposite: Bool { spec.from.columns.count > 1 }
    private var isComplete: Bool { !spec.from.columns.contains("") && !spec.to.columns.isEmpty && file.table(spec.to.table) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(isNew ? "New relationship" : "Change relationship").font(.headline)
            if isComposite {
                Text("\(spec.from.table) (\(spec.from.columns.joined(separator: ", ")))").font(.system(.callout, design: .monospaced))
            } else {
                columnPicker("From \(spec.from.table)", $spec.from)
            }
            Picker("Kind", selection: $spec.op) {
                Text("Many to one  >").tag(Op.gt)
                Text("One to many  <").tag(Op.lt)
                Text("One to one  -").tag(Op.minus)
                Text("Many to many  <>").tag(Op.ltGt)
            }
            if isComposite {
                Text("\(spec.to.table) (\(spec.to.columns.joined(separator: ", ")))").font(.system(.callout, design: .monospaced))
            } else {
                SearchList(title: "To table", text: $search, current: spec.to.table, choices: file.tables.map(\.id), height: 150, onPick: pick) {
                    if let id = match { pick(id) }
                }
                if !spec.to.table.isEmpty { columnPicker("To \(spec.to.table)", $spec.to) }
            }
            if isComplete {
                Text("\(text(spec.from)) → \(text(spec.to))").font(.system(.callout, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(isNew ? "Add" : "Apply") { onDone(spec) }.buttonStyle(.borderedProminent).disabled(!isComplete)
            }
        }
        .padding(12)
        .frame(width: 320)
    }

    private func text(_ end: RefSpec.End) -> String { "\(end.table).\(end.columns.joined(separator: ", "))" }

    /// The table that Return picks: the one with this name, else the first one in the list.
    private var match: String? {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return nil }
        let ids = file.tables.map(\.id)
        return ids.first { $0.lowercased() == q } ?? ids.first { $0.lowercased().hasSuffix("." + q) } ?? ids.first { $0.lowercased().contains(q) }
    }

    private func pick(_ id: String) {
        guard let table = file.table(id) else { return }
        let column = table.primaryKey().first ?? (table.columns.isEmpty ? nil : 0)
        spec.to = .init(table: id, columns: column.map { [table.columns[$0].name] } ?? [])
        search = id
    }

    private func columnPicker(_ title: String, _ end: Binding<RefSpec.End>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Picker(title, selection: Binding(get: { end.wrappedValue.columns.first ?? "" }, set: { end.wrappedValue.columns = [$0] })) {
                ForEach(file.table(end.wrappedValue.table)?.columns ?? [], id: \.name) { Text("\($0.name)  \($0.ty.text)").tag($0.name) }
            }
            .labelsHidden()
        }
    }
}

/// The header color of a table: ready colors, any color by its code, or the default one.
struct ColorForm: View {
    let current: String?
    let onPick: (String?) -> Void
    @State private var text: String

    private static let colors = [
        "#3b82f6", "#0ea5e9", "#14b8a6", "#22c55e", "#84cc16", "#eab308",
        "#f97316", "#ef4444", "#ec4899", "#a855f7", "#6366f1", "#64748b",
    ]

    init(current: String?, onPick: @escaping (String?) -> Void) {
        self.current = current
        self.onPick = onPick
        _text = State(initialValue: current ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 8), count: 6), spacing: 8) {
                ForEach(Self.colors, id: \.self) { color in
                    Button { onPick(color) } label: {
                        RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: NSColor(hex: color) ?? .gray)).frame(width: 24, height: 24)
                            .overlay { if color == current?.lowercased() { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white) } }
                    }
                    .buttonStyle(.plain)
                    .help(color)
                }
            }
            HStack {
                TextField("#3b82f6", text: $text).textFieldStyle(.roundedBorder).font(.system(.callout, design: .monospaced))
                    .onSubmit { onPick(text) }
                Button("Default") { onPick(nil) }.disabled(current == nil)
            }
        }
        .padding(12)
        .frame(width: 210)
    }
}
