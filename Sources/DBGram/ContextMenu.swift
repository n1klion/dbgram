import AppKit
import DBGramCore
import SchmConvert
import SchmKit
import SwiftUI

/// What was right-clicked on the diagram.
enum MenuTarget {
    case table(String)
    case field(FieldID)
    case ref(Int)
    case background
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, isOn: Bool = false, isEnabled: Bool = true, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(runAction), keyEquivalent: "")
        target = self
        state = isOn ? .on : .off
        self.isEnabled = isEnabled
    }

    required init(coder: NSCoder) { fatalError() }

    @objc func runAction() { run() }
}

extension DocumentModel {
    /// What can be done with a part of the diagram. `rect` is where a form opens, in the canvas.
    func contextMenu(for target: MenuTarget, at rect: CGRect) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        switch target {
        case .table(let id):
            if selectedTables.count > 1 {
                let tables = selectedTables
                addClipItems(to: menu, copy: "Copy \(tables.count) Tables", isEnabled: true, { [weak self] in self?.copy(tables: tables) }, paste: { [weak self] in self?.paste(in: id) }, pasteField: id)
                if canEdit {
                    menu.addItem(.separator())
                    menu.addItem(ActionItem("Delete \(selectedTables.count) Tables") { [weak self] in self?.removeSelection() })
                }
            } else {
                addTableItems(to: menu, id, rect)
            }
        case .field(let field): addFieldItems(to: menu, field, rect)
        case .ref(let i): addRefItems(to: menu, i, rect)
        case .background: addBackgroundItems(to: menu, rect)
        }
        if !canEdit, isEditable {
            menu.addItem(.separator())
            menu.addItem(ActionItem("Turn On Editing") { [weak self] in self?.isEditing = true })
        }
        return menu
    }

    private func form<Form: View>(_ rect: CGRect, @ViewBuilder _ form: @escaping (_ close: @escaping () -> Void) -> Form) -> () -> Void {
        { [weak self] in self?.canvas?.present(at: rect, form) }
    }

    private func addTableItems(to menu: NSMenu, _ id: String, _ rect: CGRect) {
        guard let table = file.table(id) else { return }
        if canEdit {
            menu.addItem(newFieldItem(in: id, rect))
            addRefItems(to: menu, from: table, nil, rect)
            menu.addItem(.separator())
            menu.addItem(ActionItem("Rename…", form(rect) { [weak self] close in
                let name = self?.schema.editableName(of: table) ?? ""
                RenameForm(title: "Rename \(name)", name: name, check: { [file = self?.file] in file?.nameProblem($0, of: table) }) { new in close(); self?.renameTable(id, to: new) }
            }))
            if !table.isInlineEmbed {
                menu.addItem(ActionItem("Header Color…", form(rect) { [weak self] close in
                    ColorForm(current: table.color) { color in close(); self?.setColor(color, of: id) }
                }))
            }
            menu.addItem(.separator())
        }
        addClipItems(to: menu, copy: "Copy", isEnabled: true, { [weak self] in self?.copy(tables: [id]) }, paste: { [weak self] in self?.paste(in: id) }, pasteField: id)
        menu.addItem(.separator())
        menu.addItem(ActionItem("Zoom to \(table.displayName)") { [weak self] in self?.canvas?.focus(table: id) })
        if table.kind == .collection, !MongooseExport.isExisting(table) { menu.addItem(ActionItem("Copy as Mongoose Schema") { [weak self] in self?.copyMongoose(of: id) }) }
        if canEdit {
            menu.addItem(.separator())
            menu.addItem(ActionItem("Delete \(table.displayName)") { [weak self] in self?.removeTables([id]) })
        }
    }

    private func addFieldItems(to menu: NSMenu, _ id: FieldID, _ rect: CGRect) {
        guard let column = file.column(id), let table = file.table(id.table) else { return }
        let document = file.documentID(of: id), isShown = document.map { file.table($0) != nil } ?? false
        if canEdit {
            let isFixed = file.isFixed(id), engine = file.engine(ofTable: id.table), element = file.elementType(of: column, engine: engine)
            if let document { menu.addItem(newFieldItem(in: document, rect)) }
            menu.addItem(newFieldItem(in: id.table, rect))
            addRefItems(to: menu, from: table, id.column, rect)
            menu.addItem(.separator())
            menu.addItem(ActionItem("Rename…", isEnabled: !isFixed, form(rect) { [weak self] close in
                RenameForm(title: "Rename \(id.column)", name: id.column, check: { [file = self?.file] in file?.fieldNameProblem($0, in: id.table, renaming: id.column) }) { name in close(); self?.renameColumn(id.column, of: id.table, to: name) }
            }))
            menu.addItem(typeItem(id, column, element, engine, rect, isEnabled: !isFixed))
            menu.addItem(ActionItem("Array", isOn: element.isArray, isEnabled: !isFixed) { [weak self] in self?.setArray(!element.isArray, of: id) })
            menu.addItem(ActionItem("Required", isOn: column.notNull || column.pk, isEnabled: !isFixed && !column.pk) { [weak self] in
                self?.setRequired(!column.notNull, of: id)
            })
            menu.addItem(.separator())
            menu.addItem(ActionItem("Move Up", isEnabled: canMove(id, by: -1)) { [weak self] in self?.moveColumn(id, by: -1) })
            menu.addItem(ActionItem("Move Down", isEnabled: canMove(id, by: 1)) { [weak self] in self?.moveColumn(id, by: 1) })
            menu.addItem(.separator())
        }
        if isShown, let document, schema.card(holding: document) != document {
            menu.addItem(ActionItem("Show or Hide Its Fields") { [weak self] in self?.toggleDocument(document) })
        }
        addClipItems(to: menu, copy: "Copy", isEnabled: !file.isFixed(id), { [weak self] in self?.copy(field: id) }, paste: { [weak self] in self?.paste(near: id) }, pasteField: id.table)
        menu.addItem(.separator())
        let card = schema.card(holding: id.table)
        menu.addItem(ActionItem("Zoom to \(file.table(card)?.displayName ?? card)") { [weak self] in self?.canvas?.focus(table: card) })
        if canEdit {
            menu.addItem(.separator())
            menu.addItem(ActionItem("Delete \(id.column)", isEnabled: !file.isFixed(id)) { [weak self] in self?.removeColumn(id.column, of: id.table) })
        }
    }

    private func typeItem(_ id: FieldID, _ column: SchmColumn, _ element: ElementType, _ engine: Engine, _ rect: CGRect, isEnabled: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: "Type", action: nil, keyEquivalent: ""), types = NSMenu()
        types.autoenablesItems = false
        item.isEnabled = isEnabled
        item.submenu = types
        for name in file.typeChoices(forTable: id.table, types: TypeMenus.menu(engine).shown) {
            types.addItem(ActionItem(name, isOn: name.lowercased() == element.name.lowercased()) { [weak self] in
                self?.changeType(of: id.column, in: id.table, to: ElementType(name: name, isArray: element.isArray).text(engine: engine))
            })
        }
        types.addItem(.separator())
        types.addItem(ActionItem("Other…", form(rect) { [weak self] close in
            if let self { TypePicker(file: self.file, field: id) { type in close(); self.changeType(of: id.column, in: id.table, to: type) } }
        }))
        return item
    }

    private func addRefItems(to menu: NSMenu, _ i: Int, _ rect: CGRect) {
        guard schema.refs.indices.contains(i) else { return }
        let ref = schema.refs[i]
        if canEdit, ref.kind == .reference {
            menu.addItem(ActionItem("Change Relationship…", form(rect) { [weak self] close in
                if let self { RefForm(file: self.file, changing: ref.spec) { spec in close(); self.changeRef(ref, to: spec) } }
            }))
        }
        menu.addItem(ActionItem("Zoom to Both Ends") { [weak self] in self?.canvas?.selectRef(i, reveal: true) })
        if canEdit, ref.kind == .reference {
            menu.addItem(.separator())
            menu.addItem(ActionItem("Delete Relationship") { [weak self] in self?.removeRef(ref) })
        }
    }

    private func addBackgroundItems(to menu: NSMenu, _ rect: CGRect) {
        if canEdit, let first = file.databases.first {
            menu.addItem(ActionItem("Add Table…", form(rect) { [weak self] close in
                if let self {
                    let point = self.canvas?.toWorld(CGPoint(x: rect.midX, y: rect.midY))
                    NewTableForm(file: self.file, selected: first.name) { database, name in close(); self.addTable(name, to: database, at: point) }
                }
            }))
            menu.addItem(.separator())
        }
        if canEdit, clip?.kind == .tables {
            let point = canvas?.toWorld(CGPoint(x: rect.midX, y: rect.midY))
            addClipItems(to: menu, copy: nil, isEnabled: false, {}, paste: { [weak self] in self?.paste(at: point) }, pasteField: nil)
            menu.addItem(.separator())
        }
        menu.addItem(ActionItem("Zoom to Fit") { [weak self] in self?.canvas?.zoomToFit() })
        menu.addItem(ActionItem("Auto-Arrange Tables") { [weak self] in self?.arrange() })
        menu.addItem(ActionItem("Select All") { [weak self] in self?.canvas?.selectAll(nil) })
    }

    /// Copy, and Paste with what it would paste. A copied field goes into `pasteField`; without it only tables are pasted.
    private func addClipItems(
        to menu: NSMenu, copy title: String?, isEnabled: Bool, _ copy: @escaping () -> Void, paste: @escaping () -> Void, pasteField place: String?
    ) {
        if let title {
            let item = ActionItem(title, isEnabled: isEnabled, copy)
            item.keyEquivalent = "c"
            menu.addItem(item)
        }
        guard canEdit else { return }
        let clip = self.clip
        let what: String? = switch clip?.kind {
            case .field: place == nil ? nil : clip?.items.first.map { "Paste \($0.name)" }
            case .tables: clip.map { $0.items.count == 1 ? "Paste \($0.items[0].name)" : "Paste \($0.items.count) Tables" }
            case nil: nil
            }
        let item = ActionItem(what ?? "Paste", isEnabled: what != nil, paste)
        item.keyEquivalent = "v"
        menu.addItem(item)
    }

    private func newFieldItem(in place: String, _ rect: CGRect) -> NSMenuItem {
        ActionItem("Add Field to \(placeName(place))…", form(rect) { [weak self] close in
            if let self { NewColumnForm(model: self, places: self.places(in: self.selection ?? self.schema.card(holding: place)), selected: place, onClose: close) }
        })
    }

    /// A relationship from here: to what is clicked next, or to a field from a list.
    private func addRefItems(to menu: NSMenu, from table: SchmTable, _ column: String?, _ rect: CGRect) {
        menu.addItem(ActionItem("Add Relationship") { [weak self] in
            if let column { self?.canvas?.startConnecting(from: FieldID(table: table.id, column: column)) } else { self?.canvas?.startConnecting(table: table.id) }
        })
        menu.addItem(ActionItem("Add Relationship from List…", form(rect) { [weak self] close in
            if let self { RefForm(file: self.file, table: table, column: column) { spec in close(); self.addRef(spec) } }
        }))
    }
}
