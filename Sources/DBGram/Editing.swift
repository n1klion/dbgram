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

/// Picks a column type: a list of the types valid for the engine, and a field for types with parameters.
struct TypePicker: View {
    let current: String
    let choices: [String]
    let onPick: (String) -> Void
    @State private var text: String

    init(current: String, choices: [String], onPick: @escaping (String) -> Void) {
        self.current = current
        self.choices = choices
        self.onPick = onPick
        _text = State(initialValue: current)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SearchList(title: "Type", text: $text, current: current, choices: choices, height: 220, takesFocus: true, onPick: onPick) { onPick(text) }
            Text("Return applies the text, also with parameters: varchar(50)").font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 280)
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

/// A name in the inspector with a pencil that turns it into a text field.
struct RenamableName<Label: View>: View {
    /// What the name belongs to. The inspector reuses its rows for another table, so editing is tied to it.
    let id: String
    let name: String
    let showsPencil: Bool
    let onRename: (String) -> Void
    @ViewBuilder let label: Label
    @State private var edited: String?

    var body: some View {
        if edited == id {
            NameField(name: name) { text in
                edited = nil
                if let text { onRename(text) }
            }
            .id(id)
        } else {
            label
            if showsPencil {
                Button { edited = id } label: { Image(systemName: "pencil").font(.caption) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Rename \(name)")
            }
        }
    }
}

/// Return or a click elsewhere finishes with the text, Esc with nil.
private struct NameField: View {
    let onFinish: (String?) -> Void
    @State private var text: String
    @State private var isDone = false
    @FocusState private var focused: Bool

    init(name: String, onFinish: @escaping (String?) -> Void) {
        self.onFinish = onFinish
        _text = State(initialValue: name)
    }

    var body: some View {
        TextField("Name", text: $text)
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onAppear { focused = true }
            .onSubmit { finish(text) }
            .onExitCommand { finish(nil) }
            .onChange(of: focused) { _, isFocused in if !isFocused { finish(text) } }
    }

    private func finish(_ text: String?) {
        guard !isDone else { return }
        isDone = true
        onFinish(text)
    }
}

/// A column's type in the inspector as a button that opens the type picker.
struct EditableType: View {
    let column: SchmColumn
    let typeText: String
    let choices: () -> [String]
    @Binding var isPicking: Bool
    let onChange: (String) -> Void

    var body: some View {
        Button { isPicking = true } label: {
            Text(typeText).font(.system(.caption, design: .monospaced)).foregroundStyle(Color.accentColor).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Change the type of \(column.name)")
        .popover(isPresented: $isPicking) {
            TypePicker(current: column.ty.text, choices: choices()) { type in
                isPicking = false
                onChange(type)
            }
        }
    }
}

/// A small button that deletes what it stands next to. ⌘Z brings it back, so it doesn't ask.
struct DeleteButton: View {
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: "trash").font(.caption) }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .help(help)
    }
}

/// A button that opens a form in a popover; the form closes it when it is done.
struct FormButton<Label: View, Form: View>: View {
    let help: String
    @ViewBuilder let form: (_ close: @escaping () -> Void) -> Form
    @ViewBuilder let label: Label
    @State private var isOpen = false

    var body: some View {
        Button { isOpen = true } label: { label.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help(help)
            .popover(isPresented: $isOpen) { form { isOpen = false } }
    }
}

struct NewTableForm: View {
    let database: Database
    let onAdd: (String) -> Void
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        let what = database.engine == .mongoDb ? "collection" : "table"
        VStack(alignment: .leading, spacing: 8) {
            Text("New \(what) in \(database.name)").font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).focused($focused).onSubmit { onAdd(name) }
            HStack {
                Spacer()
                Button("Add") { onAdd(name) }.buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
        .frame(width: 260)
        .onAppear { focused = true }
    }
}

struct NewColumnForm: View {
    let title: String
    let choices: [String]
    let onAdd: (_ name: String, _ type: String) -> Void
    @State private var name = ""
    @State private var type = ""
    @FocusState private var focused: Bool

    private var isComplete: Bool { ![name, type].contains { $0.trimmingCharacters(in: .whitespaces).isEmpty } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).focused($focused).onSubmit(add)
            SearchList(title: "Type", text: $type, current: choices.contains(type) ? type : "", choices: choices, height: 180, onPick: { type = $0 }, onSubmit: add)
            HStack {
                Spacer()
                Button("Add", action: add).buttonStyle(.borderedProminent).disabled(!isComplete)
            }
        }
        .padding(12)
        .frame(width: 280)
        .onAppear { focused = true }
    }

    private func add() { if isComplete { onAdd(name, type) } }
}

/// Makes or changes a relationship of one table: its column, the kind, and the column on the other side.
struct RefForm: View {
    let file: SchmKit.Schema
    let isNew: Bool
    let onDone: (RefSpec) -> Void
    @State private var spec: RefSpec
    @State private var search: String

    /// A new relationship that starts at `table`.
    init(file: SchmKit.Schema, table: SchmTable, onDone: @escaping (RefSpec) -> Void) {
        let column = table.columns.first { !$0.pk && !$0.fk } ?? table.columns.first
        self.init(file: file, isNew: true, spec: RefSpec(from: .init(table: table.id, columns: [column?.name ?? ""]), op: .gt, to: .init(table: "", columns: [])), onDone)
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
