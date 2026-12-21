import AppKit
import DBGramCore
import SchmKit
import SwiftUI

/// A text field that writes its text on Return or when it loses focus. Esc brings the old text back.
struct CommitField: View {
    let title: String
    let value: String
    var axis: Axis = .horizontal
    var onFocus: () -> Void = {}
    /// A name can't be empty: clearing it brings the old one back.
    var isName = false
    /// Why the text can't be written: checked when it is committed. An old name that breaks the rules is outlined too.
    var check: (String) -> String? = { _ in nil }
    /// Gets the reason when a commit is refused, and nil once the text changes again.
    var onProblem: (String?) -> Void = { _ in }
    /// Drawn as text until it is clicked: a lazy list makes and drops its rows while the window is resized,
    /// and a text field per row makes that slow.
    var isDrawn = false
    /// False when nothing was written.
    let onCommit: (String) -> Bool
    @State private var text: String
    /// Why the last commit was refused; cleared by typing.
    @State private var refused: String?
    @State private var isTyping = false
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled

    init(
        _ title: String, value: String, axis: Axis = .horizontal, onFocus: @escaping () -> Void = {}, isName: Bool = false,
        check: @escaping (String) -> String? = { _ in nil }, onProblem: @escaping (String?) -> Void = { _ in },
        isDrawn: Bool = false, onCommit: @escaping (String) -> Bool
    ) {
        self.title = title
        self.value = value
        self.axis = axis
        self.onFocus = onFocus
        self.isName = isName
        self.check = check
        self.onProblem = onProblem
        self.isDrawn = isDrawn
        self.onCommit = onCommit
        _text = State(initialValue: value)
    }

    var body: some View {
        if isDrawn, !isTyping, refused == nil {
            drawnField
        } else {
            field
                .focused($focused)
                .onSubmit(commit)
                .onExitCommand { text = value; clearProblem(); focused = false }
                .onChange(of: focused) { _, isFocused in
                    if isFocused { isTyping = true; onFocus() } else { commit(); isTyping = false }
                }
                .onChange(of: value) { _, new in text = new }
                .onChange(of: text) { clearProblem() }
                .onAppear { if isTyping { focused = true } }
                .onDisappear { if isTyping || !isDrawn { commit() }; clearProblem() }
        }
    }

    private var drawnField: some View {
        let problem = self.problem
        return Text(value.isEmpty ? title : value)
            .foregroundStyle(value.isEmpty ? .tertiary : .primary)
            .lineLimit(1).truncationMode(.tail)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 19, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(problem == nil ? Color(nsColor: .separatorColor) : .red, lineWidth: problem == nil ? 1 : 1.5)
            }
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(Rectangle())
            .onTapGesture { if isEnabled { text = value; isTyping = true } }
            .help(problem ?? "")
    }

    private func clearProblem() {
        guard refused != nil else { return }
        refused = nil
        onProblem(nil)
    }

    /// The bordered style keeps its text on one line.
    @ViewBuilder private var field: some View {
        if axis == .vertical {
            TextField(title, text: $text, axis: .vertical).textFieldStyle(.plain)
                .padding(.horizontal, 7).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 5).fill(.quaternary.opacity(0.5)))
        } else {
            let problem = self.problem
            TextField(title, text: $text).textFieldStyle(.roundedBorder)
                .overlay { if problem != nil { RoundedRectangle(cornerRadius: 5).stroke(.red, lineWidth: 1.5) } }
                .help(problem ?? "")
        }
    }

    private var problem: String? { refused ?? (text == value && !value.isEmpty ? check(value) : nil) }

    private func commit() {
        let new = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isName, new.isEmpty { text = value; return }
        guard new != value else { return }
        if let problem = check(new) {
            refused = problem
            onProblem(problem)
            return
        }
        // The edit reloads the diagram, which must not happen while the window is still switching focus.
        DispatchQueue.main.async { if !onCommit(new) { text = value } }
    }
}

/// The name, note and color of the selected table while editing is on.
struct TableHeaderForm: View {
    let model: DocumentModel
    let table: SchmTable
    @State private var picksColor = false

    var body: some View {
        let id = table.id
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow {
                Text("Name").foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    CommitField("Name", value: model.schema.editableName(of: table), isName: true, check: { [file = model.file, table] in file.nameProblem($0, of: table) }, onProblem: model.showProblem) { [model] name in
                        model.file.table(id) != nil && model.renameTable(id, to: name)
                    }
                    if !table.isInlineEmbed {
                        Button { picksColor = true } label: {
                            RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: model.style?.headerColors[id] ?? Palette.neutral))
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.plain)
                        .help("Change the header color")
                        .popover(isPresented: $picksColor) {
                            ColorForm(current: table.color) { color in picksColor = false; model.setColor(color, of: id) }
                        }
                        Button { model.removeTables([id]) } label: { Image(systemName: "trash").frame(width: 18, height: 18).contentShape(Rectangle()) }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .help("Delete \(table.displayName)")
                    }
                }
            }
            if !table.isInlineEmbed {
                GridRow {
                    Text("Note").foregroundStyle(.secondary)
                    CommitField("What it is for", value: table.note ?? "", axis: .vertical) { [model] note in
                        model.file.table(id) != nil && model.setNote(note, of: id)
                    }
                    .lineLimit(1...6).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.callout)
        .id(id)
    }
}

/// The fields of a table as a list that is edited in place: a line to add one, then one line per field.
/// Fields of an object follow it, moved to the right.
struct FieldList: View {
    let model: DocumentModel
    let table: SchmTable
    @State private var openNotes: Set<FieldID> = []
    @State private var drag = FieldDrag()
    /// The object that has a new, still unnamed field.
    @State private var draft: String?

    fileprivate enum Width {
        static let type: CGFloat = 92
        static let check: CGFloat = 22
        static let icon: CGFloat = 18
        static let gap: CGFloat = 4
    }
    fileprivate static let rowHeight: CGFloat = 24

    var body: some View {
        let file = model.file
        let engine = file.engine(ofTable: table.id)
        let choices = file.typeChoices(forTable: table.id, types: TypeMenus.menu(engine).shown)
        VStack(alignment: .leading, spacing: 8) {
            NewFieldLine(model: model, places: model.places(in: table.id), engine: engine, choices: choices)
            VStack(alignment: .leading, spacing: 0) {
                FieldListHeader(leading: 22).padding(.bottom, 4)
                LazyVStack(spacing: 0) {
                    let lines = self.lines, draftAfter = draftAnchor(in: lines)
                    ForEach(lines) { line in
                        FieldLine(model: model, line: line, engine: engine, choices: choices, isOpen: openNotes.contains(line.id),
                                  onToggleNote: { openNotes.formSymmetricDifference([line.id]) },
                                  onAddField: { addDraft(in: $0, from: line) },
                                  onDrag: { move(line.row, by: $0) }, onDrop: drop, onCancel: cancelDrag)
                            .modifier(MovingRow(row: line.row, drag: drag))
                        if let draft, line.id == draftAfter?.id {
                            DraftFieldLine(model: model, place: draft, depth: draftAfter!.depth, engine: engine, choices: choices) { self.draft = nil }
                        }
                    }
                }
                .coordinateSpace(name: FieldLine.space)
            }
        }
        // The rows are others now: after an edit of the file, or when an object opens or closes.
        .onChange(of: lines.map(\.id)) { drag.stop() }
    }

    /// A row is known by its field, not by its number: otherwise it keeps showing the field that was there before.
    private var lines: [FieldRow] {
        var seen: Set<FieldID> = []
        return table.columns.enumerated().map { i, column in
            let field = model.schema.field(i, of: table)
            var id = FieldID(table: field.table, column: column.name)
            // Two fields with one name are a mistake in the file, but both are shown.
            while !seen.insert(id).inserted { id.column += "\u{200B}" }
            return FieldRow(id: id, row: i, column: column, field: field)
        }
    }

    private func addDraft(in document: String, from line: FieldRow) {
        if !line.field.isOpen { model.toggleDocument(document) }
        draft = document
    }

    /// The row the new field follows: the last row inside its object, or the object itself.
    private func draftAnchor(in lines: [FieldRow]) -> (id: FieldID, depth: Int)? {
        guard let draft, let object = lines.first(where: { $0.field.document == draft }) else { return nil }
        let inside = lines.last { $0.field.table == draft || $0.field.table.hasPrefix(draft + ".") }
        return ((inside ?? object).id, object.field.depth + 1)
    }

    private func move(_ row: Int, by distance: CGFloat) {
        if drag.move == nil {
            guard let move = model.schema.fieldMove(ofRow: row, in: table) else { return }
            drag.start(move, heights: lines.map { openNotes.contains($0.id) ? Self.rowHeight * 2 : Self.rowHeight })
        }
        drag.update(distance)
    }

    private func drop() {
        guard let move = drag.move else { return }
        let place = drag.place, id = lines.first { $0.row == move.blocks[move.moved].lowerBound }?.id
        // The rows already stand where the file will put them, so nothing has to slide.
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            drag.stop()
            if let id, place != move.moved { model.moveColumn(id, before: move.next(at: place)) }
        }
    }

    private func cancelDrag() { if drag.move != nil { drag.stop() } }
}

private struct FieldRow: Identifiable {
    var id: FieldID
    var row: Int
    var column: SchmColumn
    var field: CardField
}

/// The field that is being dragged. Only the rows watch it, so the list is not made again on every step.
@Observable
private final class FieldDrag {
    private(set) var move: FieldMove?
    private(set) var place = 0
    private var distance: CGFloat = 0
    private var heights: [CGFloat] = []

    func start(_ move: FieldMove, heights: [CGFloat]) {
        self.heights = heights
        place = move.moved
        distance = 0
        self.move = move
    }

    func update(_ distance: CGFloat) {
        guard let move else { return }
        let limits = move.limits(heights: heights)
        self.distance = min(max(distance, limits.lowerBound), limits.upperBound)
        let new = move.place(movedBy: self.distance, heights: heights)
        if new != place { place = new }
    }

    func stop() { move = nil }

    func isMoved(_ row: Int) -> Bool { move.map { $0.blocks[$0.moved].contains(row) } ?? false }
    func offset(_ row: Int) -> CGFloat {
        guard let move else { return 0 }
        return isMoved(row) ? distance : move.offset(ofRow: row, at: place, movedBy: 0, heights: heights)
    }
}

/// Lifts the rows of the dragged field and makes room for them between the others.
private struct MovingRow: ViewModifier {
    let row: Int
    let drag: FieldDrag

    func body(content: Content) -> some View {
        let isMoved = drag.isMoved(row)
        content
            .background {
                if isMoved {
                    Rectangle().fill(Color(nsColor: .controlBackgroundColor)).overlay(Color.accentColor.opacity(0.25)).padding(.horizontal, -4)
                }
            }
            .offset(y: drag.offset(row))
            .zIndex(isMoved ? 1 : 0)
            .animation(isMoved ? nil : .easeOut(duration: 0.15), value: drag.offset(row))
    }
}

private struct FieldListHeader: View {
    let leading: CGFloat

    var body: some View {
        HStack(spacing: FieldList.Width.gap) {
            Text("NAME").frame(maxWidth: .infinity, alignment: .leading).padding(.leading, leading)
            Text("TYPE").frame(width: FieldList.Width.type, alignment: .leading)
            Text("ARR").frame(width: FieldList.Width.check).help("Array: many values in one field")
            Text("REQ").frame(width: FieldList.Width.check).help("Required: the field always has a value")
            Color.clear.frame(width: FieldList.Width.icon * 2 + FieldList.Width.gap, height: 1)
        }
        .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
    }
}

/// Adds a field: to the table, or to the object that is selected in it.
private struct NewFieldLine: View {
    let model: DocumentModel
    let places: [String]
    let engine: Engine
    let choices: [String]
    @State private var place: String?
    @State private var name = ""
    @State private var type = ""
    @State private var isArray = false
    @State private var isRequired = false
    /// Why the last add was refused; cleared by typing.
    @State private var refused: String?
    @FocusState private var focused: Bool

    private var shownPlace: String { [place, model.editedTable].compactMap { $0 }.first(where: places.contains) ?? places.first ?? "" }
    private var shownType: String { type.isEmpty ? choices.first { $0.lowercased() == "string" } ?? choices.first ?? "" : type }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    private var isComplete: Bool { !trimmedName.isEmpty && !shownType.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if places.count > 1 {
                Picker("Add to", selection: Binding(get: { shownPlace }, set: { place = $0 })) {
                    ForEach(places, id: \.self) { Text(model.placeName($0)).tag($0) }
                }
                .controlSize(.small)
            }
            FieldListHeader(leading: 2)
            HStack(spacing: FieldList.Width.gap) {
                TextField("New field", text: $name).textFieldStyle(.roundedBorder).focused($focused).onSubmit(add)
                    .overlay { if refused != nil { RoundedRectangle(cornerRadius: 5).stroke(.red, lineWidth: 1.5) } }
                TypeButton(text: shownType, choices: choices) { type = $0 }.frame(width: FieldList.Width.type)
                CheckBox("Array", isOn: $isArray)
                CheckBox("Required", isOn: $isRequired)
                Button("Add", action: add).controlSize(.small).disabled(!isComplete).frame(width: FieldList.Width.icon * 2 + FieldList.Width.gap)
            }
        }
        .font(.callout)
        .padding(8)
        .onChange(of: name) { if refused != nil { refused = nil; model.showProblem(nil) } }
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.4)))
        // A field chosen on the diagram or in the list says where the next one goes.
        .onChange(of: model.editedTable) { _, new in place = new }
    }

    private func add() {
        guard isComplete else { return }
        if let problem = model.file.fieldNameProblem(trimmedName, in: shownPlace) {
            refused = problem
            model.showProblem(problem)
            focused = true
            return
        }
        let text = ElementType(name: shownType, isArray: isArray).text(engine: engine)
        if model.addColumn(name, type: text, required: isRequired, to: shownPlace) {
            name = ""
            isArray = false
            isRequired = false
        }
        focused = true
    }
}

/// One field: its name, type and flags, a handle to move it, and its note below when it is open.
private struct FieldLine: View {
    static let space = "fields"

    let model: DocumentModel
    let line: FieldRow
    let engine: Engine
    let choices: [String]
    let isOpen: Bool
    let onToggleNote: () -> Void
    let onAddField: (_ document: String) -> Void
    let onDrag: (CGFloat) -> Void
    let onDrop: () -> Void
    let onCancel: () -> Void
    @GestureState private var isDragging = false

    private var id: FieldID { line.id }
    private var column: SchmColumn { line.column }
    private var field: CardField { line.field }

    var body: some View {
        let file = model.file
        let isFixed = file.isFixed(id)
        let element = file.elementType(of: column, engine: engine)
        let document = file.documentID(of: id)
        VStack(spacing: 0) {
            HStack(spacing: FieldList.Width.gap) {
                HStack(spacing: 4) {
                    ZStack { Color.clear; leading }.frame(width: 16)
                    CommitField("Name", value: column.name, onFocus: select, isName: true, check: { [file, id] in file.fieldNameProblem($0, in: id.table, renaming: id.column) }, onProblem: model.showProblem, isDrawn: true) { [model, id] name in
                        model.file.column(id) != nil && model.renameColumn(id.column, of: id.table, to: name)
                    }
                    .disabled(isFixed)
                    if let document {
                        icon("plus.circle", "Add a field to \(column.name)") { select(); onAddField(document) }
                    }
                }
                .padding(.leading, CGFloat(field.depth) * 14)
                TypeButton(text: element.name, choices: choices) { name in
                    model.changeType(of: id.column, in: id.table, to: ElementType(name: name, isArray: element.isArray).text(engine: engine))
                }
                .frame(width: FieldList.Width.type)
                .disabled(isFixed)
                CheckBox("Array", isOn: Binding(get: { element.isArray }, set: { model.setArray($0, of: id) })).disabled(isFixed)
                CheckBox("Required", isOn: Binding(get: { column.notNull || column.pk }, set: { model.setRequired($0, of: id) })).disabled(isFixed || column.pk)
                icon(column.note == nil ? "text.bubble" : "text.bubble.fill", column.note ?? "Add a note", action: onToggleNote)
                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right").foregroundStyle(isFixed ? .quaternary : .secondary)
                    .frame(width: FieldList.Width.icon, height: 20).contentShape(Rectangle())
                    .help(isFixed ? "The _id is always first" : "Drag to move the field")
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
                        .updating($isDragging) { _, isDragging, _ in isDragging = true }
                        .onChanged { onDrag($0.translation.height) }
                        .onEnded { _ in onDrop() }, including: isFixed ? .none : .all)
                    // Ends without a drop, as when another window comes to the front.
                    .onChange(of: isDragging) { _, isDragging in if !isDragging { DispatchQueue.main.async(execute: onCancel) } }
            }
            .frame(height: FieldList.rowHeight)
            if isOpen {
                CommitField("Note", value: column.note ?? "") { [model, id] note in
                    model.file.column(id) != nil && model.setNote(note, of: id.table, column: id.column)
                }
                .padding(.leading, 20 + CGFloat(field.depth) * 14)
                .frame(height: FieldList.rowHeight)
            }
        }
        .font(.callout)
        .controlSize(.small)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(model.selectedField == id ? 0.18 : 0)).padding(.horizontal, -4))
        .contentShape(Rectangle())
        .onTapGesture(perform: pick)
        .contextMenu {
            Button("Copy") { model.copy(field: id) }.disabled(isFixed)
            Button("Paste") { model.paste(near: id) }
            Divider()
            Button("Delete \(column.name)") { model.removeColumn(id.column, of: id.table) }.disabled(isFixed)
        }
    }

    @ViewBuilder private var leading: some View {
        if let document = field.document {
            icon(field.isOpen ? "chevron.down" : "chevron.right", field.isOpen ? "Hide its fields" : "Show its fields") { model.toggleDocument(document) }
        } else if column.pk {
            Image(systemName: "key.fill").font(.caption2).foregroundStyle(Color(nsColor: Theme.light.pk))
        } else if column.fk {
            Image(systemName: "link").font(.caption2).foregroundStyle(Color(nsColor: Theme.light.fk))
        }
    }

    private func icon(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: FieldList.Width.icon, height: 20).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.secondary).help(help)
    }

    private func select() { model.canvas?.selectField(id) }

    /// A click on the row, not in its name: the diagram takes the keys, so ⌫ deletes the field and ⌥↑ / ⌥↓ move it.
    private func pick() {
        select()
        if let canvas = model.canvas { canvas.window?.makeFirstResponder(canvas) }
    }
}

/// A new field in an object, shown where it will go. Return or leaving it adds it; leaving it without a name, or Esc, drops it.
private struct DraftFieldLine: View {
    let model: DocumentModel
    let place: String
    let depth: Int
    let engine: Engine
    let choices: [String]
    let onClose: () -> Void
    @State private var name = ""
    @State private var type = ""
    @State private var isArray = false
    @State private var isRequired = false
    /// Why the last add was refused; cleared by typing.
    @State private var refused: String?
    @FocusState private var focused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
    private var shownType: String { type.isEmpty ? choices.first { $0.lowercased() == "string" } ?? choices.first ?? "" : type }

    var body: some View {
        row
        .onAppear { focused = true }
        .onChange(of: name) { if refused != nil { refused = nil; model.showProblem(nil) } }
        .onExitCommand { if refused != nil { model.showProblem(nil) }; onClose() }
        .onChange(of: focused) { _, isFocused in
            guard !isFocused else { return }
            if trimmed.isEmpty { onClose() } else { add() }
        }
    }

    private var row: some View {
        HStack(spacing: FieldList.Width.gap) {
            HStack(spacing: 4) {
                Color.clear.frame(width: 16)
                TextField("New field", text: $name).textFieldStyle(.roundedBorder).focused($focused)
                    .overlay { if refused != nil { RoundedRectangle(cornerRadius: 5).stroke(.red, lineWidth: 1.5) } }
                    .help("Return adds the field; Esc drops it")
                    .onSubmit(add)
            }
            .padding(.leading, CGFloat(depth) * 14)
            TypeButton(text: shownType, choices: choices) { type = $0 }.frame(width: FieldList.Width.type)
            CheckBox("Array", isOn: $isArray)
            CheckBox("Required", isOn: $isRequired)
            Spacer(minLength: 0)
            Button(action: onClose) { Image(systemName: "xmark").frame(width: FieldList.Width.icon, height: 20).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Drop the new field")
        }
        .frame(height: FieldList.rowHeight)
        .font(.callout)
        .controlSize(.small)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.12)).padding(.horizontal, -4))
    }

    private func add() {
        guard !trimmed.isEmpty else { return }
        if let problem = model.file.fieldNameProblem(trimmed, in: place) {
            refused = problem
            model.showProblem(problem)
            return
        }
        let text = ElementType(name: shownType, isArray: isArray).text(engine: engine)
        if model.addColumn(trimmed, type: text, required: isRequired, to: place) { onClose() }
    }
}

private struct CheckBox: View {
    let title: String
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        // Drawn: two native checkboxes per field make long tables slow to open.
        Button { isOn.toggle() } label: {
            RoundedRectangle(cornerRadius: 3.5).fill(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary))
                .overlay { if isOn { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white) } }
                .frame(width: 14, height: 14)
                .frame(width: FieldList.Width.check, height: 20)
                .opacity(isEnabled ? 1 : 0.5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title).accessibilityValue(isOn ? "on" : "off").accessibilityAddTraits(.isToggle)
        .help(title)
    }
}

/// A menu with the types chosen in Settings; any other type can be typed.
private struct TypeButton: View {
    let text: String
    let choices: [String]
    let onPick: (String) -> Void
    @State private var isTyping = false
    @State private var typed = ""
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        // A native menu made on click: a pop-up button per field would make long tables slow to open.
        Button(action: showMenu) {
            HStack(spacing: 4) {
                Text(text).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 7).frame(height: 19)
            .background(RoundedRectangle(cornerRadius: 5).fill(.quaternary.opacity(isEnabled ? 0.9 : 0.4)))
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Type \(text)")
        .help(text)
        .popover(isPresented: $isTyping) {
            TextField("Type, like varchar(50)", text: $typed).textFieldStyle(.roundedBorder).frame(width: 200).padding(12)
                .onSubmit { isTyping = false; onPick(typed) }
        }
    }

    private func showMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for type in choices { menu.addItem(ActionItem(type, isOn: type.lowercased() == text.lowercased()) { onPick(type) }) }
        menu.addItem(.separator())
        menu.addItem(ActionItem("Other…") { typed = text; isTyping = true })
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}
