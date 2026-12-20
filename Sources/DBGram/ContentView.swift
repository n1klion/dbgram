import AppKit
import DBGramCore
import SchmKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Binding var fileURL: URL?
    var initialPaste: String? = nil
    @State private var model = DocumentModel()
    @State private var search = ""
    @State private var showInspector = true
    @State private var showIssues = false
    @State private var windowID = UUID()
    @State private var actions = WindowActions()
    @FocusState private var searchFocused: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 360)
        } detail: {
            ZStack(alignment: .bottomLeading) {
                CanvasRepresentable(model: model)
                    .ignoresSafeArea()
                if !model.hasContent { EmptyStateView(open: openPanel, paste: pasteFromClipboard, openRecent: open) }
                if let error = model.loadError { banner(error, systemImage: "exclamationmark.triangle.fill", color: .red) }
                else if !model.schema.diagnostics.isEmpty { issuesButton }
                // Screenshots can't capture a popover, so DBGRAM_SHOW_ISSUES=1 pins the list on the canvas.
                if ProcessInfo.processInfo.environment["DBGRAM_SHOW_ISSUES"] != nil, !model.schema.diagnostics.isEmpty {
                    DiagnosticsList(diagnostics: model.schema.diagnostics, path: model.diagnosticsPath)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                        .padding(.bottom, 60).padding(.leading, 14)
                }
            }
        }
        .inspector(isPresented: $showInspector) {
            InspectorView(model: model)
                .inspectorColumnWidth(min: 240, ideal: 290, max: 420)
        }
        .navigationTitle(model.title)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .onAppear {
            Opener.register(openWindow)
            configureActions()
            DebugHooks.screenshotIfRequested(model)
            if let url = fileURL { DispatchQueue.main.async { model.open(url) } }
            else if let text = initialPaste { model.loadPasted(text) }
            else if let url = Opener.takePending() { fileURL = url }
            else { Opener.registerEmpty(windowID) { url in fileURL = url } }
        }
        .onDisappear { Opener.unregisterEmpty(windowID) }
        .onChange(of: fileURL) { _, url in
            if let url { Opener.unregisterEmpty(windowID); model.open(url) }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            _ = providers.first?.loadObject(ofClass: URL.self) { url, _ in
                if let url { DispatchQueue.main.async { open(url) } }
            }
            return true
        }
        .focusedSceneValue(\.windowActions, actions)
        .alert("The file was not changed", isPresented: Binding(get: { model.editProblem != nil }, set: { if !$0 { model.editProblem = nil } }),
               presenting: model.editProblem) { problem in
            if problem.offersReload {
                Button("Reload") { model.reload(initial: false) }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK") {}
            }
        } message: { Text($0.message) }
    }

    // MARK: sidebar

    private var subtitle: String {
        guard model.hasContent else { return "" }
        let counts = "\(model.schema.tables.count) tables · \(model.schema.refs.count) refs" + (model.canEdit ? " · Editing" : "")
        return model.view == .main ? counts : "\(model.title(of: model.view)) · \(counts)"
    }

    /// The sidebar content: tables of the current view that match the search, grouped by database.
    private var filteredSections: [(database: Database, tables: [SchmTable])] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        var sections = model.schema.tablesByDatabase
        // A database without tables is listed too, so its first table can be added.
        if q.isEmpty, model.canEdit, model.view == .main {
            for (i, d) in model.schema.databases.enumerated() where !sections.contains(where: { $0.database.name == d.name }) {
                sections.insert((d, []), at: min(i, sections.count))
            }
        }
        return sections.compactMap { section in
            let shown = q.isEmpty ? section.tables : section.tables.filter { t in
                t.displayName.lowercased().contains(q) || t.columns.contains { $0.name.lowercased().contains(q) }
            }
            return shown.isEmpty && !q.isEmpty ? nil : (section.database, shown)
        }
    }

    /// The enums of a database that match the search, shown under its tables.
    private func enums(of database: Database) -> [SchmEnum] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return model.schema.enums.filter { e in
            model.schema.file.databases.indices.contains(e.database) && model.schema.file.databases[e.database].name == database.name
                && (q.isEmpty || e.name.lowercased().contains(q) || e.values.contains { $0.name.lowercased().contains(q) })
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find table or column", text: $search)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit {
                        if let first = filteredSections.first?.tables.first { model.select(first.id, focus: true) }
                    }
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.6)))
            .padding(.horizontal, 10).padding(.vertical, 8)

            // A lazy stack instead of List: stays smooth with thousands of tables.
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1, pinnedViews: [.sectionHeaders]) {
                        ForEach(filteredSections, id: \.database.name) { section in
                            Section {
                                ForEach(section.tables, id: \.id) { t in
                                    SidebarRow(table: t, color: model.style?.headerColors[t.id] ?? Palette.neutral,
                                               selected: model.selectedTables.contains(t.id)) {
                                        // ⌘/⇧-click adds to the selection, like on the canvas.
                                        if !NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty { model.toggle(t.id) }
                                        else { model.select(t.id, focus: true) }
                                    }
                                    .id(t.id)
                                }
                                ForEach(enums(of: section.database), id: \.id) { e in
                                    EnumSidebarRow(item: e, selected: model.selectedEnum == e.id) { model.selectEnum(e.id) }
                                }
                            } header: {
                                HStack(spacing: 6) {
                                    EngineBadge(engine: section.database.engine)
                                    Text(section.database.name).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    Spacer()
                                    Text("\(section.tables.count)").font(.caption).monospacedDigit().foregroundStyle(.tertiary)
                                    if model.canEdit {
                                        FormButton(help: "Add a \(section.database.engine == .mongoDb ? "collection" : "table") to \(section.database.name)") { close in
                                            NewTableForm(database: section.database) { name in close(); model.addTable(name, to: section.database.name) }
                                        } label: { Image(systemName: "plus").font(.caption).foregroundStyle(.secondary) }
                                    }
                                }
                                .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
                                .background(.bar)
                            }
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 8)
                }
                .onChange(of: model.selection) { _, id in
                    if let id { withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) } }
                }
            }
        }
    }

    // MARK: toolbar & banners

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            if model.views.count > 1 {
                Picker("Diagram", selection: Binding(get: { model.view.storageKey }, set: { key in
                    if let v = DiagramView(storageKey: key) { model.selectView(v) }
                })) {
                    ForEach(model.diagramViews, id: \.storageKey) { v in
                        Text("\(model.title(of: v))  (\(model.tableCount(of: v)))").tag(v.storageKey)
                    }
                    if !model.groupViews.isEmpty {
                        Divider()
                        ForEach(model.groupViews, id: \.storageKey) { v in
                            Text("\(model.title(of: v))  (\(model.tableCount(of: v)))").tag(v.storageKey)
                        }
                    }
                }
                .pickerStyle(.menu)
                .frame(minWidth: 180)
                .help("Show a diagram or group (⌘[ and ⌘] switch)")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Toggle(isOn: Binding(get: { model.canEdit }, set: { model.isEditing = $0 })) {
                Label("Edit", systemImage: "pencil").labelStyle(.titleAndIcon)
            }
            .toggleStyle(.button)
            .disabled(!model.isEditable)
            .help(model.isEditable ? "Edit tables, fields and relationships on the diagram (⌘E)" : "Only a .schm file without syntax errors can be edited")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.canvas?.zoom(by: 0.8, animated: true) } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
            Button { model.canvas?.zoom(by: 1.25, animated: true) } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
            Button { model.canvas?.zoomToFit() } label: { Label("Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass") }
                .help("Zoom to fit (⌘0)")
            Menu {
                Picker("Style", selection: Binding(get: { model.layoutStyle }, set: { model.arrange($0) })) {
                    ForEach(LayoutStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Label("Arrange", systemImage: "rectangle.3.group")
            } primaryAction: {
                model.arrange()
            }
            // The toolbar keeps its menu once built; a new identity rebuilds it with the right checkmark.
            .id(model.layoutStyle)
            .help("Auto-arrange tables (\(model.layoutStyle.title), ⌘⇧L). Use the arrow to pick a style.")
            Menu {
                Button("Open…", action: openPanel)
                Button("Paste Schema from Clipboard", action: pasteFromClipboard)
                Divider()
                Button("Export PNG…") { model.exportPNG() }
                Button("Export Visible Area as PNG…") { model.exportPNG(visibleOnly: true) }
            } label: { Label("More", systemImage: "ellipsis.circle") }
            Button { showInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.right") }
        }
    }

    private var issuesButton: some View {
        let diagnostics = model.schema.diagnostics
        let hasErrors = diagnostics.contains { $0.severity == .error }
        return Button { showIssues.toggle() } label: {
            Label(DiagnosticFormat.summary(diagnostics), systemImage: hasErrors ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .font(.callout.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(.regularMaterial, in: Capsule())
                .foregroundStyle(hasErrors ? .red : .orange)
        }
        .buttonStyle(.plain)
        .padding(14)
        .popover(isPresented: $showIssues) {
            DiagnosticsList(diagnostics: diagnostics, path: model.diagnosticsPath)
        }
    }

    private func banner(_ text: String, systemImage: String, color: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(.callout)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .foregroundStyle(color)
            .padding(14)
    }

    // MARK: actions

    private func configureActions() {
        let model = model
        actions.open = openPanel
        actions.paste = pasteFromClipboard
        actions.export = { model.exportPNG() }
        actions.exportVisible = { model.exportPNG(visibleOnly: true) }
        actions.arrange = { model.arrange($0) }
        actions.nextView = { model.selectView(offset: 1) }
        actions.previousView = { model.selectView(offset: -1) }
        actions.find = { searchFocused = true }
        actions.zoomIn = { model.canvas?.zoom(by: 1.25, animated: true) }
        actions.zoomOut = { model.canvas?.zoom(by: 0.8, animated: true) }
        actions.zoomFit = { model.canvas?.zoomToFit() }
        actions.zoomActual = { model.canvas?.zoom(by: 1 / (model.canvas?.zoom ?? 1), animated: true) }
        actions.toggleEditing = { if model.isEditable { model.isEditing.toggle() } }
        actions.toggleInspector = { showInspector.toggle() }
    }

    private func open(_ url: URL) {
        if fileURL == nil && !model.isPasted { fileURL = url } else { openWindow(value: url) }
    }

    private func openPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType("dev.n1klion.schm") ?? UTType(filenameExtension: "schm") ?? .plainText, .plainText]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { open(url) }
    }

    private func pasteFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        if model.hasContent {
            Opener.pendingPaste = text
            openWindow(id: "paste")
        } else {
            Opener.unregisterEmpty(windowID)
            model.loadPasted(text)
        }
    }
}

/// Window for a schema pasted from the clipboard.
struct PasteWindowView: View {
    @State private var url: URL?
    @State private var text = Opener.takePaste()
    var body: some View {
        ContentView(fileURL: $url, initialPaste: text)
    }
}

/// An enum in the sidebar, under the tables of its database.
private struct EnumSidebarRow: View {
    let item: SchmEnum
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "list.bullet.rectangle").font(.system(size: 10))
                .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(Color(nsColor: Theme.current(NSApp.effectiveAppearance).enumType)))
                .frame(width: 10)
            Text(item.name).lineLimit(1).truncationMode(.middle)
            Text("enum").font(.caption2).foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.tertiary))
            Spacer(minLength: 4)
            Text("\(item.values.count)").font(.caption).monospacedDigit()
                .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.tertiary))
        }
        .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(hovering ? Color.primary.opacity(0.06) : .clear)))
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .onHover { hovering = $0 }
    }
}

private struct SidebarRow: View {
    let table: SchmTable
    let color: NSColor
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            if table.kind == .embed {
                RoundedRectangle(cornerRadius: 3).fill(Color(nsColor: color).opacity(0.25))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color(nsColor: color), style: StrokeStyle(lineWidth: 1, dash: [2, 1.5])))
                    .frame(width: 10, height: 10)
            } else {
                RoundedRectangle(cornerRadius: 3).fill(Color(nsColor: color)).frame(width: 10, height: 10)
            }
            (table.schema.map { Text($0 + ".").foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.65)) : AnyShapeStyle(.secondary)) } ?? Text(""))
                + Text(table.schema == nil ? table.displayName : table.name)
            Spacer(minLength: 4)
            Text("\(table.columns.count)").font(.caption).monospacedDigit()
                .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.tertiary))
        }
        .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(hovering ? Color.primary.opacity(0.06) : .clear)))
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .onHover { hovering = $0 }
    }
}

struct CanvasRepresentable: NSViewRepresentable {
    let model: DocumentModel

    func makeNSView(context: Context) -> DiagramCanvas {
        let canvas = DiagramCanvas(frame: .zero)
        canvas.onSelect = { [weak model] id, tables in
            if id != nil, model?.selectedEnum != nil { model?.selectedEnum = nil }
            if model?.selection != id { model?.selection = id }
            if model?.selectedTables != tables { model?.selectedTables = tables }
        }
        canvas.onSelectRef = { [weak model] i in
            if i != nil, model?.selectedEnum != nil { model?.selectedEnum = nil }
            if model?.selectedRef != i { model?.selectedRef = i }
        }
        canvas.onClear = { [weak model] in if model?.selectedEnum != nil { model?.selectedEnum = nil } }
        canvas.onTablesMoved = { [weak model] old, new, isNudge in model?.tablesMoved(old: old, new: new, isNudge: isNudge) }
        canvas.onViewportChanged = { [weak model] z, o in model?.viewportChanged(zoom: z, offset: o) }
        canvas.canEdit = { [weak model] in model?.canEdit ?? false }
        canvas.onRenameTable = { [weak model] table, name in model?.renameTable(table, to: name) }
        canvas.onRenameColumn = { [weak model] table, column, name in model?.renameColumn(column, of: table, to: name) }
        canvas.onConnect = { [weak model] spec in model?.addRef(spec) }
        canvas.onRemoveSelection = { [weak model] in model?.removeSelection() }
        canvas.onChangeType = { [weak model] table, column, type in model?.changeType(of: column, in: table, to: type) }
        model.canvas = canvas
        model.push(to: canvas, fit: true)
        return canvas
    }

    func updateNSView(_ canvas: DiagramCanvas, context: Context) {}
}

struct EmptyStateView: View {
    let open: () -> Void
    let paste: () -> Void
    let openRecent: (URL) -> Void

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "tablecells.badge.ellipsis")
                .font(.system(size: 54, weight: .light))
                .foregroundStyle(.secondary)
            VStack(spacing: 6) {
                Text("Open a Schematic schema").font(.title2.weight(.semibold))
                Text("Drop a .schm file here, open one, or paste schema text from the clipboard.\nThe diagram reloads automatically when the file changes.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button("Open File…", action: open).keyboardShortcut("o").controlSize(.large).buttonStyle(.borderedProminent)
                Button("Paste Schema", action: paste).controlSize(.large)
            }
            let recents = RecentFiles.all
            if !recents.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Recent").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 8)
                    ForEach(recents.prefix(6), id: \.self) { url in
                        Button {
                            openRecent(url)
                        } label: {
                            HStack {
                                Image(systemName: "doc.text").foregroundStyle(.secondary)
                                Text(url.lastPathComponent)
                                Text(url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                    .foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
                                Spacer()
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(width: 440)
                .padding(.top, 8)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: diagnostics

/// `line:col severity[code] message`, one row each. Clicking a row copies `path:line:col`.
struct DiagnosticsList: View {
    let diagnostics: [Diagnostic]
    let path: String
    @State private var copied: Int?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(diagnostics.enumerated()), id: \.offset) { i, d in
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(DiagnosticFormat.location(d, path: path), forType: .string)
                        copied = i
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(d.line):\(d.col)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .frame(width: 52, alignment: .trailing)
                            Text("\(d.severity.rawValue)[\(d.code)]").font(.caption.monospaced().weight(.semibold))
                                .foregroundStyle(d.severity == .error ? Color.red : Color.orange)
                            Text(d.message).font(.callout).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            if copied == i { Text("copied").font(.caption).foregroundStyle(.secondary) }
                        }
                        .padding(.vertical, 3).padding(.horizontal, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Copy \(DiagnosticFormat.location(d, path: path))")
                }
            }
            .padding(10)
        }
        .frame(width: 560, height: min(320, CGFloat(diagnostics.count) * 26 + 24))
    }
}

/// The engine of a database as a small pill: PG, Mongo, CH.
struct EngineBadge: View {
    let engine: Engine

    var body: some View {
        Text(engine.badge)
            .font(.system(size: 9.5, weight: .bold))
            .padding(.horizontal, 5).padding(.vertical, 1.5)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: Palette.engine(engine))))
            .foregroundStyle(.white)
            .help(engine.title)
    }
}

// MARK: inspector

struct InspectorView: View {
    let model: DocumentModel

    var body: some View {
        if let id = model.selectedEnum, let e = model.schema.enumType(id: id) {
            EnumInspector(model: model, item: e)
        } else if let i = model.selectedRef, i < model.schema.refs.count {
            RelationInspector(model: model, index: i, ref: model.schema.refs[i])
        } else if model.selectedTables.count > 1 {
            MultiTableInspector(model: model)
        } else if let id = model.selection, let table = model.schema.table(id: id) {
            TableInspector(model: model, table: table)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let p = model.schema.project {
                        Text(p.name ?? "Project").font(.title3.weight(.semibold))
                        if let note = p.note { Text(note).textSelection(.enabled).font(.callout) }
                        Divider()
                    }
                    ForEach(model.schema.tablesByDatabase, id: \.database.name) { section in
                        HStack(spacing: 8) {
                            EngineBadge(engine: section.database.engine)
                            Text(section.database.name).fontWeight(.medium)
                            Spacer()
                            Text("\(section.tables.count) \(section.tables.count == 1 ? "table" : "tables")").font(.caption).foregroundStyle(.secondary)
                        }
                        if let note = section.database.note { Text(note).font(.callout).foregroundStyle(.secondary) }
                    }
                    if !model.schema.tables.isEmpty { Divider() }
                    Text("Select a table to see its columns, notes and relationships.")
                        .foregroundStyle(.secondary).font(.callout)
                    VStack(alignment: .leading, spacing: 6) {
                        shortcut("Pan", "two-finger scroll / space + drag / right-drag")
                        shortcut("Zoom", "pinch / ⌘ + scroll / mouse wheel")
                        shortcut("Fit", "⌘0 or F")
                        shortcut("Find", "⌘F")
                        shortcut("Diagrams", "⌘[ and ⌘] switch")
                        shortcut("Focus table", model.canEdit ? "double-click its empty part" : "double-click it")
                        if model.canEdit {
                            shortcut("Edit", "double-click a name or a type")
                            shortcut("Connect", "drag a dot at the end of a field to another field")
                            shortcut("Delete", "⌫ deletes the selected tables or line")
                        } else {
                            shortcut("Edit", "⌘E turns editing on and off")
                        }
                        shortcut("Select", "drag a rectangle; ⌘/⇧-click; ⌘A")
                        shortcut("Move", "drag, or arrow keys (⇧ = 10 pt)")
                        shortcut("Relationship", "click a line; double-click to show both ends")
                    }
                    .font(.caption)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func shortcut(_ a: String, _ b: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(a).fontWeight(.medium).frame(width: 74, alignment: .leading)
            Text(b).foregroundStyle(.secondary)
        }
    }
}

/// Several tables selected: their names and the relationships between them.
private struct MultiTableInspector: View {
    let model: DocumentModel

    var body: some View {
        let tables = model.schema.tables.filter { model.selectedTables.contains($0.id) }
        let refs = model.schema.refs.enumerated().filter {
            model.selectedTables.contains($0.element.from.table) && model.selectedTables.contains($0.element.to.table)
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("\(tables.count) tables selected").font(.title3.weight(.semibold))
                Text("Drag any of them to move them together, or use the arrow keys. ⌘Z undoes a move.")
                    .font(.callout).foregroundStyle(.secondary)
                if model.canEdit {
                    Button(role: .destructive) { model.removeTables(model.selectedTables) } label: { Label("Delete \(tables.count) Tables", systemImage: "trash") }
                }

                section("Tables")
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(tables, id: \.id) { t in
                        Button { model.canvas?.center(on: t.id) } label: {
                            HStack(spacing: 8) {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(Color(nsColor: model.style?.headerColors[t.id] ?? Palette.neutral))
                                    .frame(width: 10, height: 10)
                                Text(t.id).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text("\(t.columns.count)").font(.caption).monospacedDigit().foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Show \(t.id)")
                    }
                }

                if !refs.isEmpty {
                    section("Relationships between them")
                    ForEach(refs, id: \.offset) { index, r in
                        Button { model.selectRef(index, reveal: true) } label: {
                            Text("\(RelationText(r, model: model.schema).from) \(RelationText(r).op) \(RelationText(r, model: model.schema).to)")
                                .font(.system(.callout, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
        }
    }

    private func section(_ title: String) -> some View {
        Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
    }
}

private struct TableInspector: View {
    let model: DocumentModel
    let table: SchmTable

    var body: some View {
        let refs = model.schema.refs.enumerated().filter { $0.element.from.table == table.id || $0.element.to.table == table.id }
        let database = model.schema.database(of: table)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    let swatch = RoundedRectangle(cornerRadius: 4)
                        .fill(Color(nsColor: model.style?.headerColors[table.id] ?? Palette.neutral))
                        .frame(width: 14, height: 14)
                    if model.canEdit, !table.isInlineEmbed {
                        FormButton(help: "Change the header color") { close in
                            ColorForm(current: table.color) { color in close(); model.setColor(color, of: table.id) }
                        } label: { swatch }
                    } else {
                        swatch
                    }
                    RenamableName(id: table.id, name: model.schema.editableName(of: table), showsPencil: model.canEdit, onRename: { model.renameTable(table.id, to: $0) }) {
                        (table.schema.map { Text($0 + ".").foregroundStyle(.secondary) } ?? Text(""))
                            .font(.title3.weight(.semibold))
                            + Text(table.schema == nil ? table.localName : table.name).font(.title3.weight(.semibold))
                    }
                    Spacer(minLength: 0)
                    if model.canEdit { DeleteButton(help: "Delete \(table.displayName)") { model.removeTables([table.id]) } }
                }
                .textSelection(.enabled)
                if let database {
                    HStack(spacing: 6) {
                        if table.kind == .embed { Badge(text: "embedded") } else { EngineBadge(engine: database.engine) }
                        if SchemaText.isViewLike(table.kind) || table.kind == .dictionary { Badge(text: card?.badge ?? table.kind.keyword) }
                        Text("\(database.name) · \(kindText)").font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(Array(database.options.filter { $0.key != "color" && $0.key != "note" }.enumerated()), id: \.offset) { _, o in
                        settingRow(SchemaText.setting(o), suffix: "database")
                    }
                }
                if let groups = model.style?.groupsOf[table.id] {
                    Label(groups.joined(separator: ", "), systemImage: "square.dashed").font(.callout).foregroundStyle(.secondary)
                }
                if let note = table.note {
                    Text(note).font(.callout).textSelection(.enabled)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
                }

                if !uses.isEmpty {
                    section("Used in")
                    ForEach(Array(uses.enumerated()), id: \.offset) { _, u in
                        Button { model.select(u.parent, focus: true) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: u.isArray ? "square.stack.3d.up.fill" : "curlybraces").font(.caption).foregroundStyle(.teal)
                                Text("\(RelationText.name(u.parent, model: model.schema)).\(u.field)")
                                    .font(.system(.callout, design: .monospaced)).foregroundStyle(Color.accentColor)
                                Text(u.isArray ? "array of subdocuments" : "one embedded document").font(.caption).foregroundStyle(.secondary)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.schema.table(id: u.parent) == nil)
                    }
                } else if table.kind == .embed {
                    Text("Not used by any field.").font(.callout).foregroundStyle(.secondary)
                }

                let isMongo = database?.engine == .mongoDb
                if SchemaText.isViewLike(table.kind) { viewSection }
                else if !isMongo, !options.isEmpty {
                    section(SchemaText.settingsTitle(engine: database?.engine ?? .postgres, kind: table.kind))
                    ForEach(Array(options.enumerated()), id: \.offset) { _, o in settingRow(o) }
                }

                section(isMongo ? "Fields" : "Columns")
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(table.columns.enumerated()), id: \.offset) { _, c in
                        ColumnRow(id: "\(table.id).\(c.name)", column: c, typeText: model.schema.fieldType(c), enumType: model.schema.enumType(of: c),
                                  options: SchemaText.columnOptions(of: c), isMongo: isMongo, embed: c.embed.flatMap { model.schema.file.tables.indices.contains($0) ? model.schema.file.tables[$0] : nil },
                                  onSelect: { model.select($0, focus: true) }, onSelectEnum: { model.selectEnum($0) }, canSelect: { model.schema.table(id: $0) != nil },
                                  canEdit: model.canEdit && !model.file.isFixed(c, in: table), canChangeType: model.canEdit && model.schema.canChangeType(of: c, in: table),
                                  typeChoices: { model.file.typeChoices(forTable: table.id) },
                                  onRename: { model.renameColumn(c.name, of: table.id, to: $0) },
                                  onChangeType: { model.changeType(of: c.name, in: table.id, to: $0) },
                                  onRemove: { model.removeColumn(c.name, of: table.id) })
                        Divider().opacity(0.5)
                    }
                }
                if model.canEdit {
                    FormButton(help: "Add a \(isMongo ? "field" : "column") to \(table.displayName)") { close in
                        NewColumnForm(title: "New \(isMongo ? "field" : "column")", choices: model.file.typeChoices(forTable: table.id)) { name, type in
                            close()
                            model.addColumn(name, type: type, to: table.id)
                        }
                    } label: { addLabel("Add \(isMongo ? "Field" : "Column")…") }
                }

                let embedded = model.schema.embeds(in: table)
                if !embedded.isEmpty {
                    section("Embedded documents")
                    ForEach(Array(embedded.enumerated()), id: \.offset) { _, e in
                        Button { model.select(e.embed.id, focus: true) } label: {
                            HStack(spacing: 6) {
                                Text(table.columns[e.column].name).font(.system(.callout, design: .monospaced))
                                Text(table.columns[e.column].ty.arrayDims > 0 ? "array of subdocuments" : "one embedded document")
                                    .font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Text(e.embed.isInlineEmbed ? "\(e.embed.columns.count) fields" : e.embed.name)
                                    .font(.system(.callout, design: .monospaced)).foregroundStyle(Color.accentColor)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.schema.table(id: e.embed.id) == nil)
                    }
                }

                if isMongo, table.kind == .collection, !options.isEmpty {
                    section("Collection options")
                    ForEach(Array(options.enumerated()), id: \.offset) { _, o in settingRow(o) }
                }

                if !table.indexes.isEmpty {
                    section("Indexes")
                    ForEach(Array(table.indexes.enumerated()), id: \.offset) { _, idx in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(SchemaText.indexTitle(idx))
                                .font(.system(.callout, design: .monospaced))
                            ForEach(SchemaText.indexBadges(idx, engine: database?.engine ?? .postgres), id: \.self) { Badge(text: $0) }
                            Spacer()
                        }
                        if let n = idx.name { Text(n).font(.caption).foregroundStyle(.secondary) }
                        if let n = idx.note { Text(n).font(.caption).foregroundStyle(.secondary) }
                    }
                }

                if !refs.isEmpty || model.canEdit {
                    section("Relationships")
                    ForEach(refs, id: \.offset) { index, r in
                        let other = r.from.table == table.id ? r.to : r.from
                        let mine = r.from.table == table.id ? r.from : r.to
                        Button { model.selectRef(index, reveal: true) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(mine.columns.isEmpty ? "·" : mine.columns.joined(separator: ", ")).font(.system(.callout, design: .monospaced))
                                    Text(symbol(r, mine: mine, other: other)).foregroundStyle(.secondary)
                                    Text(RelationText.endpoint(other, model: model.schema))
                                        .font(.system(.callout, design: .monospaced))
                                        .foregroundStyle(r.crossDatabase ? Color(nsColor: Theme.current(NSApp.effectiveAppearance).crossEdge) : Color.accentColor)
                                    Spacer()
                                }
                                if isMongo || r.kind != .reference || isNotable(r) {
                                    Text(plainRelation(r)).font(.caption).foregroundStyle(.secondary)
                                }
                                if r.onDelete != nil || r.onUpdate != nil {
                                    Text([r.onDelete.map { "on delete \($0)" }, r.onUpdate.map { "on update \($0)" }].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.tertiary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if model.canEdit, !table.columns.isEmpty {
                        FormButton(help: "Connect a column of \(table.displayName) with another table") { close in
                            RefForm(file: model.file, table: table) { spec in close(); model.addRef(spec) }
                        } label: { addLabel("Add Relationship…") }
                    }
                }
            }
            .padding(16)
        }
    }

    private func addLabel(_ title: String) -> some View {
        Label(title, systemImage: "plus").font(.callout).foregroundStyle(Color.accentColor)
    }

    private var uses: [EmbedUse] { table.kind == .embed ? model.schema.embedUses(of: table.id) : [] }
    private var database: Database? { model.schema.database(of: table) }
    private var options: [SettingLine] { SchemaText.settings(of: table, engine: database?.engine ?? .postgres) }
    private var card: TableCard? { model.schema.table(id: table.id).map { model.schema.card($0) } }

    /// A relationship worth a sentence of its own: composite, many-to-many or one-to-one.
    private func isNotable(_ r: DiagramRef) -> Bool {
        r.from.columns.count > 1 || r.from.cardinality == r.to.cardinality
    }

    private var kindText: String {
        guard table.kind == .embed else { return table.kind.keyword }
        return table.isInlineEmbed ? "inline embed" : "named embed"
    }

    /// The relationship in plain words from this table's side: "array of subdocuments", "optional reference to products".
    private func plainRelation(_ r: DiagramRef) -> String {
        let text = RelationText(r, model: model.schema)
        let mineIsFrom = r.from.table == table.id
        switch r.kind {
        case .embedding:
            return mineIsFrom ? text.kind.prefix(1).uppercased() + text.kind.dropFirst() + " stored inside \(table.displayName)"
                : "Embedded in \(RelationText.name(r.from.table, model: model.schema)) as \(text.kind)"
        case .reference:
            return mineIsFrom ? text.kind.prefix(1).uppercased() + text.kind.dropFirst() + " to \(RelationText.name(r.to.table, model: model.schema))"
                : "Referenced by \(RelationText.endpoint(r.from, model: model.schema))"
        case .lineage:
            return text.lineageSummary(for: table.id) ?? text.sentence
        }
    }

    private func settingRow(_ o: SettingLine, suffix: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(o.name).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
            if let v = o.value { Text(v).font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(6) }
            if let suffix { Text(suffix).font(.caption).foregroundStyle(.tertiary) }
            Spacer(minLength: 0)
        }
    }

    /// A view: its settings, and the query (`as:`) or Mongo pipeline in a monospaced block.
    @ViewBuilder private var viewSection: some View {
        section(SchemaText.settingsTitle(engine: database?.engine ?? .postgres, kind: table.kind))
        ForEach(Array(options.enumerated()), id: \.offset) { _, o in
            if o.name == "pipeline", let v = o.value {
                codeBlock("pipeline", v)
            } else {
                settingRow(o)
            }
        }
        if let query = table.query { codeBlock(database?.engine == .mongoDb ? "query" : "SQL", query) }
    }

    private func codeBlock(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
        }
    }

    private func symbol(_ r: DiagramRef, mine: RefEnd, other: RefEnd) -> String {
        switch r.kind {
        case .embedding: return r.from.table == table.id ? "⊃" : "⊂"
        case .lineage: return r.from.table == table.id ? "⇢" : "⇠"
        case .reference: break
        }
        switch (mine.cardinality, other.cardinality) {
        case (.many, .one): return "→"
        case (.one, .many): return "←"
        case (.one, .one): return "—"
        case (.many, .many): return "⇄"
        }
    }

    private func section(_ title: String) -> some View {
        Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
    }
}

/// An enum: its values with notes, and the columns that use it.
private struct EnumInspector: View {
    let model: DocumentModel
    let item: SchmEnum

    var body: some View {
        let database = model.schema.file.databases.indices.contains(item.database) ? model.schema.file.databases[item.database] : nil
        let uses = model.schema.enumUses(of: item.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "list.bullet.rectangle").foregroundStyle(Color(nsColor: Theme.current(NSApp.effectiveAppearance).enumType))
                    Text(item.name).font(.title3.weight(.semibold)).textSelection(.enabled)
                }
                if let database {
                    HStack(spacing: 6) {
                        EngineBadge(engine: database.engine)
                        Text("\(database.name) · enum · \(item.values.count) values").font(.callout).foregroundStyle(.secondary)
                    }
                }
                if let note = item.note {
                    Text(note).font(.callout).textSelection(.enabled)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
                }
                section("Values")
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(item.values.enumerated()), id: \.offset) { i, v in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text("\(i + 1)").font(.caption).monospacedDigit().foregroundStyle(.tertiary).frame(width: 18, alignment: .trailing)
                                Text(v.name).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                            }
                            if let n = v.note { Text(n).font(.caption).foregroundStyle(.secondary).padding(.leading, 26) }
                        }
                        .padding(.vertical, 5)
                        Divider().opacity(0.5)
                    }
                }
                section("Used by")
                if uses.isEmpty {
                    Text("No column has this type.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(Array(uses.enumerated()), id: \.offset) { _, u in
                    Button { model.select(u.table, focus: true) } label: {
                        HStack(spacing: 6) {
                            Text("\(RelationText.name(u.table, model: model.schema)).\(u.columnName)")
                                .font(.system(.callout, design: .monospaced)).foregroundStyle(Color.accentColor)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.schema.table(id: u.table) == nil)
                }
            }
            .padding(16)
        }
    }

    private func section(_ title: String) -> some View {
        Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
    }
}

private struct RelationInspector: View {
    let model: DocumentModel
    let index: Int
    let ref: DiagramRef

    var body: some View {
        let text = RelationText(ref, model: model.schema)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(Color.accentColor)
                    Text(ref.name ?? "Relationship").font(.title3.weight(.semibold))
                }
                HStack(spacing: 6) {
                    Badge(text: text.kind)
                    Text(text.op).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    Spacer()
                    if let line = model.schema.line(of: ref.span) { Text("line \(line)").font(.caption).foregroundStyle(.tertiary) }
                }
                Text(text.sentenceWithoutActions).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let note = ref.note {
                    Text(note).font(.callout).textSelection(.enabled)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
                }

                EndpointCard(model: model, end: ref.from, showsCardinality: ref.kind == .reference)
                HStack {
                    Spacer()
                    Image(systemName: ref.kind != .reference ? "arrow.down" : ref.from.cardinality == .many && ref.to.cardinality == .one ? "arrow.down" :
                            ref.from.cardinality == .one && ref.to.cardinality == .many ? "arrow.up" : "arrow.up.arrow.down")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                EndpointCard(model: model, end: ref.to, showsCardinality: ref.kind == .reference)

                if ref.onDelete != nil || ref.onUpdate != nil {
                    Text("ACTIONS").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                    if let d = ref.onDelete {
                        Label("on delete: \(d)", systemImage: "trash").font(.callout)
                        if let t = text.deleteSentence { Text(t).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }
                    if let u = ref.onUpdate {
                        Label("on update: \(u)", systemImage: "arrow.triangle.2.circlepath").font(.callout)
                        if let t = text.updateSentence { Text(t).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }
                }

                Button { model.selectRef(index, reveal: true) } label: {
                    Label("Show Both Tables", systemImage: "arrow.up.left.and.down.right.magnifyingglass")
                }
                .padding(.top, 4)
                if model.canEdit, ref.kind == .reference {
                    HStack {
                        FormButton(help: "Change the columns or the kind") { close in
                            RefForm(file: model.file, changing: ref.spec) { spec in close(); model.changeRef(ref, to: spec) }
                        } label: { Label("Change…", systemImage: "pencil").foregroundStyle(Color.accentColor) }
                        Spacer()
                        Button(role: .destructive) { model.removeRef(ref) } label: { Label("Delete", systemImage: "trash") }
                    }
                }
            }
            .padding(16)
        }
    }
}

/// One side of a relationship: its table (click to jump there), cardinality and column details.
private struct EndpointCard: View {
    let model: DocumentModel
    let end: RefEnd
    let showsCardinality: Bool

    var body: some View {
        let table = model.schema.table(id: end.table)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(nsColor: model.style?.headerColors[end.table] ?? Palette.neutral))
                    .frame(width: 10, height: 10)
                Button { model.select(end.table, focus: true) } label: {
                    Text(RelationText.name(end.table, model: model.schema)).fontWeight(.semibold).foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .help("Go to table")
                Spacer()
                if showsCardinality { Text(RelationText.side(end)).font(.caption.weight(.medium)).foregroundStyle(.secondary) }
            }
            ForEach(Array(end.columnIndexes.enumerated()), id: \.offset) { _, i in
                let column = table.flatMap { $0.columns.indices.contains(i) ? $0.columns[i] : nil }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if column?.pk == true { Image(systemName: "key.fill").font(.caption2).foregroundStyle(.orange) }
                        else if column?.fk == true { Image(systemName: "link").font(.caption2).foregroundStyle(.blue) }
                        Text(column?.name ?? "?").font(.system(.callout, design: .monospaced))
                        Spacer()
                        Text(column?.ty.text ?? "missing column").font(.system(.caption, design: .monospaced))
                            .foregroundStyle(column == nil ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    }
                    if let c = column {
                        let flags = [c.notNull || c.pk ? "not null" : "nullable", c.unique ? "unique" : nil].compactMap { $0 }
                        Text(flags.joined(separator: " · ")).font(.caption).foregroundStyle(.tertiary)
                        if let note = c.note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
    }
}

private func optionSymbol(_ name: String) -> String {
    switch name {
    case "ttl": "clock"
    case "materialized", "alias", "ephemeral": "function"
    case "codec": "archivebox"
    case "check": "checkmark.circle"
    default: "gearshape"
    }
}

private struct ColumnRow: View {
    /// `table.column`, so an edit that was started doesn't move to another table.
    let id: String
    let column: SchmColumn
    let typeText: String
    let enumType: SchmEnum?
    /// Engine-specific column options: `check`, `codec`, `materialized`, `alias`, `ttl`.
    let options: [SettingLine]
    let isMongo: Bool
    /// The embedded document this field holds.
    let embed: SchmTable?
    let onSelect: (String) -> Void
    let onSelectEnum: (String) -> Void
    let canSelect: (String) -> Bool
    let canEdit: Bool
    let canChangeType: Bool
    let typeChoices: () -> [String]
    let onRename: (String) -> Void
    let onChangeType: (String) -> Void
    let onRemove: () -> Void
    /// The edit controls exist only in the row under the pointer: in every row they made selecting a table slow.
    @State private var isHovered = false
    @State private var isPicking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if column.pk { Image(systemName: "key.fill").font(.caption2).foregroundStyle(.orange) }
                else if column.fk { Image(systemName: "link").font(.caption2).foregroundStyle(.blue) }
                else if embed != nil { Image(systemName: column.ty.arrayDims > 0 ? "square.stack.3d.up.fill" : "curlybraces").font(.caption2).foregroundStyle(.teal) }
                RenamableName(id: id, name: column.name, showsPencil: canEdit && isHovered, onRename: onRename) {
                    Text(column.name).fontWeight(column.pk ? .semibold : .regular).textSelection(.enabled)
                }
                if canEdit, isHovered { DeleteButton(help: "Delete \(column.name)", action: onRemove) }
                if isMongo, column.notNull, !column.pk { Text("*").fontWeight(.bold).foregroundStyle(.orange).help("required") }
                Spacer()
                if canChangeType, isHovered || isPicking {
                    EditableType(column: column, typeText: typeText, choices: typeChoices, isPicking: $isPicking, onChange: onChangeType)
                } else {
                    Text(typeText).font(.system(.caption, design: .monospaced)).foregroundStyle(embed != nil ? AnyShapeStyle(.teal) : AnyShapeStyle(.secondary))
                }
            }
            let flags = [column.notNull && !column.pk ? (isMongo ? "required" : "not null") : nil,
                         isMongo && column.ty.arrayDims > 0 ? "array" : nil, column.unique ? "unique" : nil,
                         column.increment ? "increment" : nil, column.default.map { "default \($0.text)" }].compactMap { $0 }
            if !flags.isEmpty {
                Text(flags.joined(separator: " · ")).font(.caption).foregroundStyle(.tertiary)
            }
            if let embed {
                Button { onSelect(embed.id) } label: {
                    Label(embed.isInlineEmbed
                          ? "\(column.ty.arrayDims > 0 ? "Array of subdocuments" : "One embedded document") (\(embed.displayName))"
                          : "\(column.ty.arrayDims > 0 ? "Array of \(embed.name) subdocuments" : "One \(embed.name) document")",
                          systemImage: "arrow.turn.down.right")
                        .font(.caption)
                }
                .buttonStyle(.plain).foregroundStyle(canSelect(embed.id) ? Color.accentColor : Color.secondary)
                .disabled(!canSelect(embed.id))
            }
            if isMongo, canChangeType, embed == nil, ["object", "object[]"].contains(column.ty.text.lowercased()) {
                Button { onChangeType(column.ty.text) } label: { Label("Add fields…", systemImage: "plus").font(.caption) }
                    .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                    .help("Make \(column.name) a document with its own fields")
            }
            if let enumType {
                Button { onSelectEnum(enumType.id) } label: {
                    Label("enum \(enumType.name)", systemImage: "list.bullet.rectangle").font(.caption)
                }
                .buttonStyle(.plain).foregroundStyle(Color(nsColor: Theme.current(NSApp.effectiveAppearance).enumType))
                .help("Show the values of \(enumType.name)")
                Text(enumType.values.map(\.name).joined(separator: " | ")).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            ForEach(Array(options.enumerated()), id: \.offset) { _, o in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: optionSymbol(o.name)).font(.caption2).foregroundStyle(.secondary).frame(width: 12)
                    Text(o.name).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    if let v = o.value { Text(v).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                }
            }
            if let note = column.note {
                Text(note).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

/// Small pill label. A struct, not a `badge(_:)` function: inside a View that name resolves to
/// SwiftUI's `.badge` modifier on `self`, which nests the view in itself until the stack overflows.
private struct Badge: View {
    let text: String

    var body: some View {
        Text(text).font(.caption2.weight(.semibold))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(.quaternary))
    }
}
