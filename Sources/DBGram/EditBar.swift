import DBGramCore
import SchmKit
import SwiftUI

/// Every edit in one place above the diagram while editing is on: what can be added, and what can be done
/// with the selected table, field or relationship.
struct EditBar: View {
    let model: DocumentModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            content(showsTitles: true)
            content(showsTitles: false)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
        .padding(12)
    }

    private func content(showsTitles: Bool) -> some View {
        HStack(spacing: 12) {
            addButtons
            if model.selectedRef != nil || !model.selectedTables.isEmpty {
                Divider().frame(height: 18)
                Text(selectionText).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle).frame(maxWidth: showsTitles ? 240 : 90).fixedSize()
                selectionButtons
            }
        }
        .labelStyle(EditLabelStyle(showsTitle: showsTitles))
    }

    // MARK: adding

    @ViewBuilder private var addButtons: some View {
        let file = model.file
        let selected = model.selection.flatMap(file.table)
        BarButton("Table", "plus.rectangle", help: "Add a table or collection") { close in
            NewTableForm(databases: file.databases, selected: selected.map { file.databases[$0.database].name } ?? file.databases.first?.name ?? "") { database, name in
                close()
                model.addTable(name, to: database)
            }
        }
        .disabled(file.databases.isEmpty)
        BarButton("Field", "plus", help: "Add a field to the selected table or object") { close in
            if let place = model.editedTable, let card = model.selection {
                NewColumnForm(model: model, places: model.places(in: card), selected: place, onClose: close)
            }
        }
        .disabled(model.editedTable == nil || model.selectedTables.count != 1)
        Button { model.toggleConnecting() } label: { Label("Relationship", systemImage: "arrow.triangle.branch").contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .foregroundStyle(model.isConnecting ? Color.accentColor : .primary)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(model.isConnecting ? 0.2 : 0)))
            .padding(.horizontal, -5)
            .help("Connect two fields: click one, then the other. The header of a table stands for its key.")
            .disabled(model.schema.tables.isEmpty)
    }

    // MARK: the selection

    private var selectedRef: DiagramRef? {
        model.selectedRef.flatMap { model.schema.refs.indices.contains($0) ? model.schema.refs[$0] : nil }
    }

    private var selectionText: String {
        if let ref = selectedRef { return "\(RelationText.endpoint(ref.from, model: model.schema)) → \(RelationText.endpoint(ref.to, model: model.schema))" }
        if model.selectedTables.count > 1 { return "\(model.selectedTables.count) tables" }
        let table = (model.selectedField?.table ?? model.selection).flatMap(model.file.table)?.displayName ?? ""
        return model.selectedField.map { "\(table).\($0.column)" } ?? table
    }

    @ViewBuilder private var selectionButtons: some View {
        if let ref = selectedRef {
            if ref.kind == .reference {
                BarButton("Change", "pencil", help: "Change what the relationship connects and its kind") { close in
                    RefForm(file: model.file, changing: ref.spec) { spec in close(); model.changeRef(ref, to: spec) }
                }
                deleteButton("Delete the relationship (⌫)")
            }
        } else if let field = model.selectedField {
            let isFixed = model.file.isFixed(field)
            BarButton("Rename", "pencil", help: isFixed ? "The _id of a collection is fixed" : "Rename the field") { close in
                RenameForm(title: "Rename \(field.column)", name: field.column, check: { [engine = model.file.engine(ofTable: field.table)] in NameStyles.problem($0, engine: engine) }) { name in close(); model.renameColumn(field.column, of: field.table, to: name) }
            }
            .disabled(isFixed)
            BarButton("Type", "textformat", help: isFixed ? "The _id of a collection is fixed" : "Change the type") { close in
                TypePicker(file: model.file, field: field) { type in close(); model.changeType(of: field.column, in: field.table, to: type) }
            }
            .disabled(isFixed)
            if let column = model.file.column(field) {
                let isArray = model.file.elementType(of: column, engine: model.file.engine(ofTable: field.table)).isArray
                Group {
                    Toggle("Array", isOn: Binding(get: { isArray }, set: { model.setArray($0, of: field) })).help("Many values of this type in one field")
                    Toggle("Required", isOn: Binding(get: { column.notNull || column.pk }, set: { model.setRequired($0, of: field) })).help("The field always has a value")
                        .disabled(column.pk)
                }
                .toggleStyle(.checkbox).font(.callout).fixedSize().disabled(isFixed)
            }
            deleteButton(isFixed ? "The _id of a collection is fixed" : "Delete the field (⌫)").disabled(isFixed)
        } else {
            if model.selectedTables.count == 1, let table = model.selection.flatMap(model.file.table) {
                BarButton("Rename", "pencil", help: "Rename the table") { close in
                    let name = model.schema.editableName(of: table)
                    RenameForm(title: "Rename \(name)", name: name, check: { [file = model.file] in file.nameProblem($0, of: table) }) { new in close(); model.renameTable(table.id, to: new) }
                }
                if !table.isInlineEmbed {
                    BarButton("Color", "paintpalette", help: "Change the header color") { close in
                        ColorForm(current: table.color) { color in close(); model.setColor(color, of: table.id) }
                    }
                }
            }
            deleteButton("Delete the selected tables (⌫)")
        }
    }

    private func deleteButton(_ help: String) -> some View {
        Button { model.removeSelection() } label: { Label("Delete", systemImage: "trash").contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help(help)
    }
}

/// Icon and title, or the icon alone when there is no room.
private struct EditLabelStyle: LabelStyle {
    let showsTitle: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.frame(minWidth: 16)
            if showsTitle { configuration.title }
        }
        .font(.callout)
        .fixedSize()
        .padding(.vertical, 2)
    }
}

/// A button of the bar that opens a form; the form closes it when it is done.
private struct BarButton<Form: View>: View {
    let title: String
    let symbol: String
    let help: String
    @ViewBuilder let form: (_ close: @escaping () -> Void) -> Form
    @State private var isOpen = false

    init(_ title: String, _ symbol: String, help: String, @ViewBuilder form: @escaping (_ close: @escaping () -> Void) -> Form) {
        self.title = title
        self.symbol = symbol
        self.help = help
        self.form = form
    }

    var body: some View {
        Button { isOpen = true } label: { Label(title, systemImage: symbol).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help(help)
            .popover(isPresented: $isOpen, arrowEdge: .bottom) { form { isOpen = false } }
    }
}
