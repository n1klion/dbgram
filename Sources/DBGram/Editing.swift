import AppKit
import DBGramCore
import SchmKit
import SwiftUI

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

    /// Why a table can't get a name: an inline document is named like a field.
    func nameProblem(_ name: String, of table: SchmTable) -> String? {
        if table.isInlineEmbed, let owner = table.owner {
            return fieldNameProblem(name, in: tables[owner.table].id, renaming: tables[owner.table].columns[owner.column].name)
        }
        return newTableProblem(name, in: databases[table.database].name, renaming: table.id)
    }

    /// Why a table or collection called `name` can't be in `database`: the rules of its engine, or another one has it.
    func newTableProblem(_ name: String, in database: String, renaming old: String? = nil) -> String? {
        guard let d = databases.firstIndex(where: { $0.name == database }) else { return nil }
        if let problem = tableNameProblem(name, engine: databases[d].engine) { return problem }
        let taken = tables.first { t in
            t.database == d && t.owner == nil && t.id != old && (t.name == name || t.schema.map { "\($0).\(t.name)" } == name)
        }
        guard let taken else { return nil }
        return "There is already a \(taken.kind == .collection ? "collection" : "table") `\(name)` in \(database)."
    }

    /// Why a field of `table` can't be called `name`: the rules of its engine, or another field has it.
    func fieldNameProblem(_ name: String, in table: String, renaming old: String? = nil) -> String? {
        let engine = engine(ofTable: table)
        if let problem = NameStyles.problem(name, engine: engine) { return problem }
        guard name != old, let t = self.table(table), t.column(name) != nil else { return nil }
        return "There is already a \(engine == .mongoDb ? "field" : "column") `\(name)` here."
    }

    /// The type of a column as the editor names it: a field with an inline document is an `Object`.
    func elementType(of column: SchmColumn, engine: Engine) -> ElementType {
        if inlineDocument(of: column) != nil { return ElementType(name: "Object", isArray: column.ty.arrayDims > 0) }
        return ElementType(column.ty.text, engine: engine)
    }

    private func inlineDocument(of column: SchmColumn) -> SchmTable? {
        column.embed.flatMap { tables[$0].owner != nil ? tables[$0] : nil }
    }

    /// Whether a field holds a document with fields of its own, which another type would lose.
    func isFilledDocument(_ column: SchmColumn) -> Bool { inlineDocument(of: column)?.columns.isEmpty == false }

    /// The document a field holds. One that only says `Object` has none yet; this is the id it would get.
    func documentID(of field: FieldID) -> String? {
        guard let column = column(field) else { return nil }
        if let document = inlineDocument(of: column) { return document.id }
        let isObject = engine(ofTable: field.table) == .mongoDb && column.embed == nil && ["object", "object[]"].contains(column.ty.text.lowercased())
        return isObject ? "\(field.table).\(field.column)" : nil
    }
}

/// Changes the type of a field. An array stays an array.
struct TypePicker: View {
    let engine: Engine
    let choices: [String]
    let isFilled: Bool
    let onPick: (String) -> Void
    private let isArray: Bool
    private let current: String
    @State private var name: String

    init(file: SchmKit.Schema, field: FieldID, onPick: @escaping (String) -> Void) {
        let engine = file.engine(ofTable: field.table), element = file.column(field).map { file.elementType(of: $0, engine: engine) }
        self.engine = engine
        choices = file.typeChoices(forTable: field.table, types: TypeMenus.menu(engine).shown)
        isFilled = file.column(field).map(file.isFilledDocument) ?? false
        isArray = element?.isArray ?? false
        current = element?.name ?? ""
        self.onPick = onPick
        _name = State(initialValue: current)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isFilled {
                Text("This is an object with fields. Delete its fields to give it another type.").font(.callout).fixedSize(horizontal: false, vertical: true)
            } else {
                SearchList(title: "Type, like varchar(50)", text: $name, current: current, choices: choices, height: 220, takesFocus: true, onPick: pick, onSubmit: { pick(name) })
            }
        }
        .padding(12)
        .frame(width: 240)
    }

    private func pick(_ name: String) {
        let typed = ElementType(name, engine: engine)
        onPick(ElementType(name: typed.name, isArray: typed.isArray || isArray).text(engine: engine))
    }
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
    /// Why a typed name can't be used.
    var check: (String) -> String? = { _ in nil }
    let onDone: (String) -> Void
    @State private var name: String
    @FocusState private var focused: Bool

    private var problem: String? {
        let new = name.trimmingCharacters(in: .whitespaces)
        return new.isEmpty ? nil : check(new)
    }

    init(title: String, name: String, check: @escaping (String) -> String? = { _ in nil }, onDone: @escaping (String) -> Void) {
        self.title = title
        self.check = check
        self.onDone = onDone
        _name = State(initialValue: name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).focused($focused).onSubmit(done)
            if let problem { Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Rename", action: done).buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || problem != nil)
            }
        }
        .padding(12)
        .frame(width: 260)
        .onAppear { focused = true }
    }

    private func done() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty, problem == nil else { return }
        onDone(name)
    }
}

struct NewTableForm: View {
    let file: SchmKit.Schema
    let onAdd: (_ database: String, _ name: String) -> Void
    @State private var database: String
    @State private var name = ""
    @FocusState private var focused: Bool

    private var databases: [Database] { file.databases }
    private var problem: String? {
        let new = name.trimmingCharacters(in: .whitespaces)
        return new.isEmpty ? nil : file.newTableProblem(new, in: database)
    }

    init(file: SchmKit.Schema, selected: String, onAdd: @escaping (_ database: String, _ name: String) -> Void) {
        self.file = file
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
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).focused($focused).onSubmit(add)
            if let problem { Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Add", action: add).buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || problem != nil)
            }
        }
        .padding(12)
        .frame(width: 260)
        .onAppear { focused = true }
    }

    private func add() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty, problem == nil else { return }
        onAdd(database, name)
    }
}

struct NewColumnForm: View {
    let model: DocumentModel
    /// The table, and the documents in it, that can get the field.
    let places: [String]
    let onClose: () -> Void
    @State private var place: String
    @State private var name = ""
    @State private var type = ElementType(name: "", isArray: false)
    @State private var isRequired = false
    @FocusState private var focused: Bool

    init(model: DocumentModel, places: [String], selected: String, onClose: @escaping () -> Void) {
        self.model = model
        self.places = places
        self.onClose = onClose
        _place = State(initialValue: selected)
    }

    private var engine: Engine { model.file.engine(ofTable: places.first ?? place) }
    private var problem: String? {
        let new = name.trimmingCharacters(in: .whitespaces)
        return new.isEmpty ? nil : model.file.fieldNameProblem(new, in: place)
    }
    private var isComplete: Bool { problem == nil && ![name, type.name].contains { $0.trimmingCharacters(in: .whitespaces).isEmpty } }

    var body: some View {
        let choices = model.file.typeChoices(forTable: places.first ?? place, types: TypeMenus.menu(engine).shown)
        VStack(alignment: .leading, spacing: 8) {
            Text(engine == .mongoDb ? "New field" : "New column").font(.headline)
            if places.count > 1 {
                Picker("In", selection: $place) { ForEach(places, id: \.self) { Text(model.placeName($0)).tag($0) } }
            } else {
                Text("In \(model.placeName(place))").font(.callout).foregroundStyle(.secondary)
            }
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).focused($focused).onSubmit { add(closes: true) }
            if let problem { Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 16) {
                Toggle("Array", isOn: $type.isArray).help("Many values of this type in one field")
                Toggle("Required", isOn: $isRequired).help("The field always has a value")
            }
            .toggleStyle(.checkbox)
            SearchList(title: "Type", text: $type.name, current: choices.contains(type.name) ? type.name : "", choices: choices, height: 180,
                       onPick: { type.name = $0 }, onSubmit: { add(closes: true) })
            HStack {
                Spacer()
                Button("Add Another") { add(closes: false) }.help("Add this field and stay here for the next one")
                Button("Add") { add(closes: true) }.buttonStyle(.borderedProminent)
            }
            .disabled(!isComplete)
        }
        .padding(12)
        .frame(width: 280)
        .onAppear { focused = true }
    }

    private func add(closes: Bool) {
        guard isComplete, model.addColumn(name, type: type.text(engine: engine), required: isRequired, to: place) else { return }
        if closes { onClose(); return }
        name = ""
        isRequired = false
        type = ElementType(name: "", isArray: false)
        focused = true
    }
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
                    let fill = NSColor(hex: color) ?? .gray, text = Color(nsColor: TableRenderer.headerTextColor(fill))
                    Button { onPick(color) } label: {
                        RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: fill)).frame(width: 24, height: 24)
                            .overlay {
                                if color == current?.lowercased() { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(text) }
                                else { Text("Aa").font(.caption2.bold()).foregroundStyle(text) }
                            }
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
