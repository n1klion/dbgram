import DBGramCore
import SchmKit
import SwiftUI

/// Above the diagram while editing is on: what can be added, and what can be done with the selected relationship.
/// Tables and fields are edited in the inspector.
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
            if selectedRef != nil {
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
            NewTableForm(file: file, selected: selected.map { file.databases[$0.database].name } ?? file.databases.first?.name ?? "") { database, name in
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
        selectedRef.map { "\(RelationText.endpoint($0.from, model: model.schema)) → \(RelationText.endpoint($0.to, model: model.schema))" } ?? ""
    }

    @ViewBuilder private var selectionButtons: some View {
        if let ref = selectedRef {
            if ref.kind == .reference {
                BarButton("Change", "pencil", help: "Change what the relationship connects and its kind") { close in
                    RefForm(file: model.file, changing: ref.spec) { spec in close(); model.changeRef(ref, to: spec) }
                }
                deleteButton("Delete the relationship (⌫)")
            }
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
