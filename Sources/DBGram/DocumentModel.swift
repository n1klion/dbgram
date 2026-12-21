import AppKit
import DBGramCore
import Observation
import SchmConvert
import SchmKit
import UniformTypeIdentifiers

/// State of one window: the open file, its parsed schema, the view on screen, table positions and selection.
@Observable
final class DocumentModel {
    var url: URL?
    /// Everything in the file.
    private(set) var file = SchmKit.Schema()
    /// What's on screen: the tables of the current view with the refs and groups between them.
    private(set) var schema = DiagramModel(file: SchmKit.Schema())!
    /// The diagram (or group) on screen; `.main` shows every table. Each diagram has its own layout.
    private(set) var view: DiagramView = .main
    /// The primary selected table (inspector, sidebar scrolling); always in `selectedTables` when set.
    var selection: String?
    var selectedTables: Set<String> = []
    /// Index into `schema.refs` of the selected relationship. Mutually exclusive with `selection`.
    var selectedRef: Int?
    /// Id of the enum shown in the inspector (`db.name`). Enums have no card on the canvas, so they are picked
    /// in the sidebar or from a column; mutually exclusive with a table or relationship selection.
    var selectedEnum: String?
    /// The field the edit bar works on; set only while editing.
    var selectedField: FieldID?
    /// The next clicks on the diagram pick the ends of a new relationship.
    private(set) var isConnecting = false
    var loadError: String?
    /// The auto-arrange style of the layout on screen (each diagram has its own): the last one used on it,
    /// else the last one used on this file, else the last one used anywhere.
    var layoutStyle = DocumentModel.defaultLayoutStyle
    var isPasted = false
    /// Bumped on every new scene so the canvas knows to reload.
    private(set) var revision = 0
    /// Colors for the sidebar and inspector. Changes only when the schema changes.
    private(set) var style: SceneStyle?
    /// Not observed: table positions change on every drag and must not re-render SwiftUI views.
    @ObservationIgnored private(set) var scene: DiagramScene?
    /// The whole file as one diagram, also when a smaller view is on screen.
    @ObservationIgnored private var fileModel: DiagramModel?
    /// Measured sizes of every table in the file, also those hidden by the current view.
    @ObservationIgnored private var fileSizes: [String: CGSize] = [:]
    @ObservationIgnored private var fileStyle: SceneStyle?

    @ObservationIgnored weak var canvas: DiagramCanvas?
    @ObservationIgnored private var watcher: FileWatcher?
    @ObservationIgnored private var store: LayoutStore?
    @ObservationIgnored private var pendingViewport: LayoutStore.Viewport?
    /// Source of the schema on screen, to skip reloads when the file content didn't change.
    @ObservationIgnored private var lastSource: String?
    /// Every table position seen this session by layout key (`DiagramView.layoutKey`), including tables
    /// that are currently missing, so a table that disappears mid-edit comes back where it was.
    @ObservationIgnored private var rememberedPositions: [String: [String: CGPoint]] = [:]
    @ObservationIgnored private var emptyRecheck: DispatchWorkItem?
    /// Styles chosen this session by layout key; the saved ones are in `store`.
    @ObservationIgnored private var sessionStyles: [String: LayoutStyle] = [:]
    /// Bumped by every arrange, so a slow background layout that was overtaken is dropped.
    @ObservationIgnored private var arrangeSerial = 0
    /// Counts undo registrations, so a nudge only merges into the step registered just before it.
    @ObservationIgnored private var undoSerial = 0
    /// The undo step of the last arrow-key nudge while it can still absorb more presses.
    @ObservationIgnored private weak var lastNudge: MoveStep?
    /// A group/table/relationship to show once the file is on the canvas (from `dbgram open --table …`).
    @ObservationIgnored private var pendingReveal: OpenRequest?

    var title: String {
        if let url { return url.lastPathComponent }
        return isPasted ? "Pasted Schema" : "DBGram"
    }

    var hasContent: Bool { url != nil || isPasted }

    /// Where diagnostics point: the file path, or a name for pasted text.
    var diagnosticsPath: String { url?.path ?? "pasted" }

    /// Every view the picker offers: the main diagram, the diagrams, then the groups.
    var views: [DiagramView] { DiagramView.all(in: file) }

    var diagramViews: [DiagramView] { views.filter { if case .group = $0 { false } else { true } } }
    var groupViews: [DiagramView] { views.filter { if case .group = $0 { true } else { false } } }

    func title(of view: DiagramView) -> String {
        switch view {
        case .main: "All Tables"
        case .diagram(let n): n
        case .group(let n): "Group: \(n)"
        }
    }

    /// Tables in a view, for the picker.
    func tableCount(of view: DiagramView) -> Int {
        switch view {
        case .main: count(Array(file.tables.indices))
        case .diagram(let n): count(file.diagrams.first { $0.name == n }?.tables ?? [])
        case .group(let n): count(file.groups.first { $0.name == n }?.tables ?? [])
        }
    }

    private func count(_ tables: [Int]) -> Int {
        Self.nestsDocuments ? tables.filter { file.tables[$0].owner == nil }.count : tables.count
    }

    // MARK: documents as rows

    private static let nestsDocumentsKey = "NestsDocuments"
    /// Inline documents are rows of their collection's card; off: cards beside it.
    private(set) static var nestsDocuments: Bool {
        get { UserDefaults.standard.object(forKey: nestsDocumentsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: nestsDocumentsKey) }
    }
    /// The inline documents whose fields are hidden.
    @ObservationIgnored private var closedDocuments: Set<String> = []

    private func diagram(_ view: DiagramView, of file: SchmKit.Schema, source: String? = nil) -> DiagramModel? {
        DiagramModel(file: file, view: view, source: source, nested: Self.nestsDocuments, closed: closedDocuments)
    }

    func toggleNesting() {
        Self.nestsDocuments.toggle()
        refresh()
    }

    func toggleDocument(_ id: String) {
        closedDocuments.formSymmetricDifference([id])
        store?.save(closedDocuments: closedDocuments)
        refresh()
    }

    private func refresh() {
        guard let source = lastSource else { return }
        apply(file, source: source, initial: false)
        store?.save(positions: rememberedPositions[view.layoutKey] ?? [:], for: view.layoutKey)
    }

    // MARK: loading

    func open(_ url: URL) {
        if url != self.url { undoManager?.removeAllActions(withTarget: self) }
        self.url = url
        isPasted = false
        store = LayoutStore(for: url)
        rememberedPositions = [:]
        sessionStyles = [:]
        closedDocuments = store?.closedDocuments ?? []
        fileSizes = [:]
        view = store?.lastView ?? .main
        layoutStyle = style(for: view)
        pendingViewport = store?.viewport(for: view.storageKey)
        lastSource = nil
        RecentFiles.add(url)
        pendingReveal = MainActor.assumeIsolated {
            Opener.track(self)
            return Opener.takeReveal(for: url)
        }
        reload(initial: true)
        watcher = FileWatcher(url: url) { [weak self] in self?.reload(initial: false) }
    }

    func loadPasted(_ source: String) {
        undoManager?.removeAllActions(withTarget: self)
        url = nil
        watcher = nil
        store = nil
        isPasted = true
        rememberedPositions = [:]
        sessionStyles = [:]
        layoutStyle = Self.defaultLayoutStyle
        view = .main
        lastSource = source
        apply(SchmKit.parse(source), source: source, initial: true)
    }

    static func debugLog(_ s: String) {
        guard ProcessInfo.processInfo.environment["DBGRAM_DEBUG"] != nil else { return }
        FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
    }

    /// Reads the file and shows it. Keeps the current diagram when the file is missing, unchanged,
    /// or suddenly empty (an editor mid-save), so a hot reload never flashes or loses positions.
    func reload(initial: Bool, confirmEmpty: Bool = false) {
        guard let url else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            loadError = "\(url.lastPathComponent) was moved or deleted. Waiting for it to come back…"
            return
        }
        let t0 = CACurrentMediaTime()
        guard let source = try? String(contentsOf: url, encoding: .utf8) else {
            loadError = "Can't read \(url.lastPathComponent) as UTF-8 text"
            return
        }
        loadError = nil
        if !initial, source == lastSource { return }
        if !initial, !confirmEmpty, source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           lastSource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            // Probably truncated before being rewritten; look again shortly before believing it.
            emptyRecheck?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.reload(initial: false, confirmEmpty: true) }
            emptyRecheck = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
            return
        }
        lastSource = source
        let t1 = CACurrentMediaTime()
        let parsed = SchmKit.parse(source)
        let t2 = CACurrentMediaTime()
        apply(parsed, source: source, initial: initial)
        Self.debugLog(String(format: "reload %@ tables=%d: read %.1fms, parse %.1fms, model+layout+scene %.1fms, total %.1fms", url.lastPathComponent,
                             file.tables.count, (t1 - t0) * 1000, (t2 - t1) * 1000, (CACurrentMediaTime() - t2) * 1000, (CACurrentMediaTime() - t0) * 1000))
    }

    /// Lays out the whole view's layout (so new tables never land on tables hidden by the view), then shows the view.
    private func apply(_ parsed: SchmKit.Schema, source: String, initial: Bool) {
        guard let model = diagram(.main, of: parsed, source: source) else { return }
        let full = DiagramScene(schema: model, positions: [:])
        let grown = model.tables.filter { t in
            if let old = fileSizes[t.id] { return canEdit && full.sizes[t.id]!.height > old.height }
            return model.hasDocuments(t)
        }
        file = parsed
        fileModel = model
        fileSizes = full.sizes
        fileStyle = full.style
        if view != .main, diagram(view, of: parsed) == nil { view = .main }
        ensurePositions(for: view)
        if !grown.isEmpty {
            rememberedPositions[view.layoutKey] = SchemaLayout.makeRoom(for: grown.map(\.id), positions: layoutPositions, sizes: fileSizes)
                .merging(rememberedPositions[view.layoutKey] ?? [:]) { new, _ in new }
        }
        rebuild(fit: initial)
    }

    /// The diagram whose tables share the layout of `view`: the main diagram for groups, the diagram itself otherwise.
    private func layoutModel(for view: DiagramView) -> DiagramModel? {
        view.layoutKey == "main" ? fileModel : diagram(view, of: file)
    }

    /// Gives every table of the layout of `view` a position: saved ones stay, new tables go next to their neighbors.
    private func ensurePositions(for view: DiagramView) {
        guard let model = layoutModel(for: view) else { return }
        let key = view.layoutKey
        let saved = rememberedPositions[key] ?? store?.positions(for: key) ?? [:]
        let graph = model.layoutGraph
        let positions = saved.isEmpty
            ? SchemaLayout.compute(graph: graph, sizes: fileSizes, style: style(for: view))
            : SchemaLayout.placeNew(graph: graph, sizes: fileSizes, existing: saved, style: style(for: view))
        rememberedPositions[key] = saved.merging(positions) { _, new in new }
    }

    /// Builds the scene of the current view from the file and the positions of its layout.
    private func rebuild(fit: Bool) {
        guard let fileStyle, let fileModel else { return }
        let visible = view == .main ? fileModel : (diagram(view, of: file, source: lastSource) ?? fileModel)
        let scene = DiagramScene(schema: visible, style: fileStyle, sizes: fileSizes, positions: rememberedPositions[view.layoutKey] ?? [:])
        let oldRef = selectedRef.flatMap { $0 < schema.refs.count ? schema.refs[$0] : nil }
        schema = visible
        self.scene = scene
        style = scene.style
        selectedTables = selectedTables.filter { schema.table(id: $0) != nil }
        if let s = selection, schema.table(id: s) == nil { selection = nil }
        selectedRef = oldRef.flatMap { old in schema.refs.firstIndex { $0.from.isSame(as: old.from) && $0.to.isSame(as: old.to) && $0.kind == old.kind } }
        revision += 1
        if let canvas { push(to: canvas, fit: fit) }
    }

    /// Shows a diagram or group and zooms to fit it (or to where it was last left).
    func selectView(_ new: DiagramView) {
        guard new != view, diagram(new, of: file) != nil else { return }
        view = new
        layoutStyle = style(for: new)
        store?.save(view: new)
        selection = nil
        selectedTables = []
        selectedRef = nil
        selectedEnum = nil
        pendingViewport = store?.viewport(for: new.storageKey)
        ensurePositions(for: new)
        rebuild(fit: true)
    }

    /// ⌘] / ⌘[: the next or previous view, in picker order.
    func selectView(offset: Int) {
        let all = views
        guard all.count > 1, let i = all.firstIndex(of: view) else { return }
        selectView(all[(i + offset + all.count) % all.count])
    }

    /// Called by the canvas wrapper when it appears or the revision changes.
    func push(to canvas: DiagramCanvas, fit: Bool) {
        guard let scene else { return }
        let t0 = CACurrentMediaTime()
        // Set the viewport first so new table layers rasterize once, at the right resolution.
        var fitLater = false
        if fit {
            if let v = pendingViewport {
                pendingViewport = nil
                canvas.setViewport(zoom: v.zoom, offset: CGPoint(x: v.x, y: v.y))
            } else if canvas.bounds.width > 0 {
                canvas.fit(scene.contentBounds, maxZoom: 1.2, animated: false)
            } else {
                fitLater = true
            }
        }
        canvas.load(scene)
        Self.debugLog(String(format: "canvas load: %.1fms (%d tables)", (CACurrentMediaTime() - t0) * 1000, scene.schema.tables.count))
        if fitLater {
            // The view has no size yet; fit once it's laid out.
            DispatchQueue.main.async { canvas.zoomToFit(animated: false) }
        }
        if let request = pendingReveal {
            pendingReveal = nil
            // After the initial fit (and window layout), so centering on a table isn't undone by it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.reveal(request) }
        }
        if let path = ProcessInfo.processInfo.environment["DBGRAM_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak canvas] in canvas?.snapshot(to: URL(fileURLWithPath: path)) }
        }
        if ProcessInfo.processInfo.environment["DBGRAM_BENCH"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak canvas] in
                guard let canvas else { return }
                Self.debugLog(String(format: "hover: %.2fms per change; windows: %d", canvas.benchmarkHover(count: 30), NSApp.windows.filter(\.isVisible).count) + " " + NSApp.windows.filter(\.isVisible).map { "\(type(of: $0)):\($0.title)" }.joined(separator: ", "))
            }
        }
    }

    /// Positions of every table in the current layout, including those hidden by a group view.
    private var layoutPositions: [String: CGPoint] {
        rememberedPositions[view.layoutKey, default: [:]].filter { fileSizes[$0.key] != nil }
    }

    /// Re-arranges every table of the current layout in `style` (default: this file's style) and remembers the choice.
    /// In a group view the whole main layout changes too, since they share it.
    func arrange(_ style: LayoutStyle? = nil) {
        guard canvas != nil, let model = layoutModel(for: view) else { return }
        let style = style ?? layoutStyle
        let graph = model.layoutGraph, sizes = fileSizes, target = view
        arrangeSerial += 1
        let serial = arrangeSerial
        if graph.tableIDs.count < Self.backgroundLayoutThreshold {
            finishArrange(SchemaLayout.compute(graph: graph, sizes: sizes, style: style), style: style)
            return
        }
        // A big schema: compute off the main thread and apply when done, if nothing else happened meanwhile.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let new = SchemaLayout.compute(graph: graph, sizes: sizes, style: style)
            DispatchQueue.main.async {
                guard let self, self.arrangeSerial == serial, self.view == target else { return }
                self.finishArrange(new, style: style)
            }
        }
    }

    /// Tables above this count are arranged in the background.
    private static let backgroundLayoutThreshold = 400

    private func finishArrange(_ new: [String: CGPoint], style: LayoutStyle) {
        guard let canvas else { return }
        let old = layoutPositions
        let oldViewport = (canvas.zoom, canvas.offset)
        let oldStyle = layoutStyle
        setStyle(style)
        setPositions(new, animated: true)
        // Fit to where the tables end up, not where the slide starts.
        if let arranged = self.scene { canvas.fit(arranged.contentBounds, maxZoom: 1.2, animated: true) }
        // Arranging again in the same style changes nothing: an undo step for it would look like ⌘Z doing nothing.
        if new != old || style != oldStyle { registerArrangeUndo(restoring: old, viewport: oldViewport, style: oldStyle, view: view) }
    }

    private static let defaultStyleKey = "DefaultLayoutStyle"
    private static var defaultLayoutStyle: LayoutStyle {
        UserDefaults.standard.string(forKey: defaultStyleKey).flatMap(LayoutStyle.init(rawValue:)) ?? .leftRight
    }

    /// The style of the layout a view shows.
    private func style(for view: DiagramView) -> LayoutStyle {
        let key = view.layoutKey
        return sessionStyles[key] ?? store?.style(for: key) ?? Self.defaultLayoutStyle
    }

    private func setStyle(_ style: LayoutStyle) {
        layoutStyle = style
        sessionStyles[view.layoutKey] = style
        store?.save(style: style, for: view.layoutKey)
        UserDefaults.standard.set(style.rawValue, forKey: Self.defaultStyleKey)
    }

    // MARK: moving tables & undo

    /// The window's undo manager, so Edit → Undo / Redo (⌘Z / ⌘⇧Z) reach it.
    private var undoManager: UndoManager? { canvas?.window?.undoManager }

    /// Arrow-key presses less than a second apart, on the same tables, are one undo step.
    func tablesMoved(old: [String: CGPoint], new: [String: CGPoint], isNudge: Bool = false) {
        remember(new)
        if isNudge, let last = lastNudge, last.serial == undoSerial, last.view == view, Set(last.new.keys) == Set(new.keys),
           CACurrentMediaTime() - last.time < 1 {
            last.new = new
            last.time = CACurrentMediaTime()
            return
        }
        let step = MoveStep(old: old, new: new, view: view)
        registerMoveUndo(step)
        lastNudge = isNudge ? step : nil
    }

    /// Applies positions to the scene, the saved layout and the canvas.
    /// Tables that aren't in the schema right now (removed by an edit) are only remembered.
    private func setPositions(_ positions: [String: CGPoint], animated: Bool) {
        remember(positions)
        canvas?.movePositions(positions, animated: animated)
    }

    private func remember(_ positions: [String: CGPoint]) {
        guard var scene else { return }
        for (id, p) in positions where scene.positions[id] != nil { scene.positions[id] = p }
        self.scene = scene
        let key = view.layoutKey
        rememberedPositions[key, default: [:]].merge(positions) { _, new in new }
        store?.save(positions: rememberedPositions[key] ?? [:], for: key)
    }

    /// One undo step. A class so a merged nudge can update `new` after it was registered.
    private final class MoveStep {
        let old: [String: CGPoint]
        var new: [String: CGPoint]
        /// The view whose layout this changes; undo switches back to it first.
        let view: DiagramView
        var time = CACurrentMediaTime()
        var serial = 0
        init(old: [String: CGPoint], new: [String: CGPoint], view: DiagramView) { self.old = old; self.new = new; self.view = view }
    }

    private func registerMoveUndo(_ step: MoveStep) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { model in
            model.show(step.view)
            model.setPositions(step.old, animated: true)
            model.registerMoveUndo(MoveStep(old: step.new, new: step.old, view: step.view))
        }
        undoManager.setActionName(step.old.count == 1 ? "Move Table" : "Move \(step.old.count) Tables")
        undoSerial += 1
        step.serial = undoSerial
    }

    /// Undoing an arrange also brings back the zoom, scroll position and style from before it.
    private func registerArrangeUndo(restoring old: [String: CGPoint], viewport: (CGFloat, CGPoint), style: LayoutStyle, view: DiagramView) {
        guard let undoManager, let canvas else { return }
        let current = layoutPositions
        let currentViewport = (canvas.zoom, canvas.offset)
        let currentStyle = layoutStyle
        undoManager.registerUndo(withTarget: self) { model in
            model.show(view)
            model.setStyle(style)
            model.setPositions(old, animated: true)
            model.canvas?.setViewport(zoom: viewport.0, offset: viewport.1, animated: true)
            model.registerArrangeUndo(restoring: current, viewport: currentViewport, style: currentStyle, view: view)
        }
        undoManager.setActionName("Auto-Arrange")
        undoSerial += 1
    }

    // MARK: editing the file

    /// Why an edit was not written, shown as an alert.
    struct EditProblem {
        var message: String
        /// The file on disk is newer than the diagram.
        var offersReload = false
    }
    var editProblem: EditProblem?

    /// A short message at the bottom of the window, such as why a name was refused. Goes away by itself.
    private(set) var toast: String?
    private var toastSerial = 0

    func showProblem(_ message: String?) {
        toast = message
        toastSerial += 1
        guard message != nil else { return }
        let serial = toastSerial
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.toastSerial == serial { self?.toast = nil }
        }
    }

    /// Off in a new window, so that looking at a diagram never changes its file.
    var isEditing = false { didSet { if !isEditing { canvas?.stopEditing(); canvas?.selectField(nil) } } }
    /// Edits need a file to write to, and one that could be read in full.
    var isEditable: Bool { url != nil && loadError == nil && !file.hasSyntaxErrors }
    var canEdit: Bool { isEditing && isEditable }

    /// One written edit: the whole text before and after, and the table ids it changed.
    private struct FileEdit {
        var name: String
        var before: String
        var after: String
        var renamedTables: [String: String]

        var reversed: FileEdit {
            FileEdit(name: name, before: after, after: before,
                     renamedTables: Dictionary(renamedTables.map { ($1, $0) }, uniquingKeysWith: { a, _ in a }))
        }
    }

    @discardableResult func renameTable(_ id: String, to name: String) -> Bool { edit(.renameTable(id: id, to: name), name: "Rename Table") != nil }

    @discardableResult func renameColumn(_ column: String, of table: String, to name: String) -> Bool {
        let wasSelected = selectedField == FieldID(table: table, column: column)
        guard edit(.renameColumn(table: table, column: column, to: name), name: "Rename Column") != nil else { return false }
        if wasSelected { canvas?.selectField(FieldID(table: table, column: name.trimmingCharacters(in: .whitespaces))) }
        return true
    }

    @discardableResult func setNote(_ note: String, of table: String, column: String? = nil) -> Bool {
        edit(.setNote(table: table, column: column, to: note), name: "Change Note") != nil
    }

    func setRequired(_ isRequired: Bool, of field: FieldID) {
        edit(.setRequired(table: field.table, column: field.column, to: isRequired), name: "Change Required")
    }

    func setArray(_ isArray: Bool, of field: FieldID) {
        guard let column = file.column(field) else { return }
        let engine = file.engine(ofTable: field.table)
        changeType(of: field.column, in: field.table, to: ElementType(name: file.elementType(of: column, engine: engine).name, isArray: isArray).text(engine: engine))
    }

    func moveColumn(_ field: FieldID, before target: String?) {
        guard edit(.moveColumn(table: field.table, column: field.column, before: target), name: "Move Column") != nil else { return }
        canvas?.selectField(field)
    }

    /// One place up (-1) or down (1) among the fields of the same table or object.
    func moveColumn(_ field: FieldID, by step: Int) {
        guard canMove(field, by: step), let columns = file.table(field.table)?.columns, let i = columns.firstIndex(where: { $0.name == field.column }) else { return }
        let target = step < 0 ? i - 1 : i + 2
        moveColumn(field, before: columns.indices.contains(target) ? columns[target].name : nil)
    }

    func canMove(_ field: FieldID, by step: Int) -> Bool {
        guard let table = file.table(field.table), let i = table.column(field.column), !file.isFixed(field) else { return false }
        return table.columns.indices.contains(i + step) && !file.isFixed(table.columns[i + step], in: table)
    }

    /// An object that gives up its fields for another type asks first.
    func changeType(of column: String, in table: String, to type: String) {
        let change = { [weak self] in _ = self?.edit(.changeType(table: table, column: column, to: type), name: "Change Type") }
        let isObject = ["object", "object[]"].contains(type.trimmingCharacters(in: .whitespaces).lowercased())
        guard !isObject, let document = file.column(FieldID(table: table, column: column)).flatMap({ file.inlineDocument(of: $0) }),
              !document.columns.isEmpty else { return change() }
        let loss = file.removalLoss(of: [document.id])
        let parts = [Self.count(loss.fields, "field"), Self.count(loss.refs, "relationship")].compactMap { $0 }
        confirm("Change \(column) to \(type)?", parts.joined(separator: " and ") + " inside it will be removed from the file. ⌘Z brings them back.",
                action: "Change", perform: change)
    }

    func setColor(_ color: String?, of table: String) { edit(.setColor(table: table, to: color), name: "Change Color") }

    /// A new table is in no diagram yet, so it is shown among all tables. Its corner goes to `point` in the diagram,
    /// or it is centered in what is on screen, moved down while that place is taken.
    func addTable(_ name: String, to database: String, at point: CGPoint? = nil) {
        let view = self.view
        guard let id = edit(.addTable(database: database, name: name), name: "Add Table")?.newTable else { return }
        if schema.table(id: id) == nil { selectView(.main) }
        if let canvas, let size = fileSizes[id] {
            let visible = canvas.visibleWorldRect
            let corner = (self.view == view ? point : nil)
                ?? CGPoint(x: (visible.midX - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded())
            let others = (rememberedPositions[self.view.layoutKey] ?? [:]).filter { $0.key != id }
            setPositions([id: SchemaLayout.freeOrigin(near: corner, size: size, positions: others, sizes: fileSizes)], animated: false)
        }
        select(id, focus: false)
        DispatchQueue.main.async { [weak self] in self?.canvas?.reveal(id) }
    }

    // MARK: copy and paste

    private static let clipType = NSPasteboard.PasteboardType("app.dbgram.clip")

    /// What ⌘C copies: the selected field, else the selected tables. The `_id` of a collection stays.
    var canCopy: Bool {
        if let f = selectedField { return !file.isFixed(f) }
        return !selectedTables.isEmpty
    }

    func copySelection() {
        if let f = selectedField { copy(field: f) } else { copy(tables: selectedTables) }
    }

    func copy(field: FieldID) {
        guard let source = lastSource, let clip = copyField(field.column, of: field.table, in: source) else { return }
        put(clip)
    }

    /// An object card is copied as the field that holds it.
    func copy(tables ids: Set<String>) {
        if ids.count == 1, let id = ids.first, let owner = file.tables.first(where: { $0.id == id })?.owner, file.tables.indices.contains(owner.table) {
            let table = file.tables[owner.table]
            return copy(field: FieldID(table: table.id, column: table.columns[owner.column].name))
        }
        guard let source = lastSource, let clip = copyTables(ids.sorted(), in: source) else { return }
        put(clip)
    }

    private func put(_ clip: SchemaClip) {
        guard let data = try? JSONEncoder().encode(clip) else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.declareTypes([Self.clipType, .string], owner: nil)
        board.setData(data, forType: Self.clipType)
        board.setString(clip.text, forType: .string)
    }

    var clip: SchemaClip? {
        NSPasteboard.general.data(forType: Self.clipType).flatMap { try? JSONDecoder().decode(SchemaClip.self, from: $0) }
    }

    var canPaste: Bool {
        guard canEdit, let clip else { return false }
        return clip.kind == .tables || pastePlace(near: nil, in: nil) != nil
    }

    /// Where a copied field goes: into the object of `field`, or after it; else into `table`, else where a new field goes.
    private func pastePlace(near field: FieldID?, in table: String?) -> (table: String, after: String?)? {
        if let table, field == nil { return file.table(table) == nil ? nil : (table, nil) }
        if let field = field ?? selectedField {
            if let document = file.documentID(of: field), file.table(document) != nil { return (document, nil) }
            return file.table(field.table) == nil ? nil : (field.table, field.column)
        }
        return selection.flatMap { file.table($0) == nil ? nil : ($0, nil) }
    }

    /// Pastes a copied field next to `field`, into `table` or into the selection; or copied tables at `point` in the diagram.
    func paste(near field: FieldID? = nil, in table: String? = nil, at point: CGPoint? = nil) {
        guard canEdit, let clip else { return }
        switch clip.kind {
        case .field:
            guard let place = pastePlace(near: field, in: table) else { return showProblem("Select a table or a field to paste the field next to it.") }
            guard let r = edit(.pasteField(clip, into: place.table, after: place.after), name: "Paste Field"), let name = r.pasted.first else { return }
            if closedDocuments.contains(place.table) { toggleDocument(place.table) }
            canvas?.selectField(FieldID(table: place.table, column: name))
        case .tables:
            guard let database = pasteDatabase(for: clip) else {
                return showProblem("These tables come from \(clip.engine.title), and this file has no \(clip.engine.title) database.")
            }
            pasteTables(clip, into: database, at: point)
        }
    }

    /// The database the tables came from, else the one of the selected table, else the first of the same kind.
    private func pasteDatabase(for clip: SchemaClip) -> String? {
        let fitting = file.databases.filter { $0.engine == clip.engine }
        if fitting.contains(where: { $0.name == clip.database }) { return clip.database }
        if let id = selection, let d = fitting.first(where: { id.hasPrefix($0.name + ".") }) { return d.name }
        return fitting.first?.name
    }

    /// Next to the tables they were copied from, or at `point`, or in the middle of the screen.
    private func pasteTables(_ clip: SchemaClip, into database: String, at point: CGPoint?) {
        let view = self.view
        let name = clip.items.count == 1 ? "Paste Table" : "Paste \(clip.items.count) Tables"
        guard let r = edit(.pasteTables(clip, into: database), name: name), !r.pasted.isEmpty else { return }
        if r.pasted.contains(where: { schema.table(id: $0) == nil }) { selectView(.main) }
        let old = rememberedPositions[self.view.layoutKey] ?? [:]
        var placed = old.filter { !r.pasted.contains($0.key) }
        if let canvas {
            let visible = canvas.visibleWorldRect
            for (i, id) in r.pasted.enumerated() {
                guard let size = fileSizes[id] else { continue }
                let item = clip.items[i]
                let source = clip.database == database ? "\(database)." + (item.schema.map { "\($0)." } ?? "") + item.name : nil
                let shift = CGFloat(i) * 30
                let corner = (self.view == view ? point.map { CGPoint(x: $0.x + shift, y: $0.y + shift) } : nil)
                    ?? source.flatMap { old[$0] }.map { CGPoint(x: $0.x + 40, y: $0.y + 40) }
                    ?? CGPoint(x: (visible.midX - size.width / 2 + shift).rounded(), y: (visible.midY - size.height / 2 + shift).rounded())
                placed[id] = SchemaLayout.freeOrigin(near: corner, size: size, positions: placed, sizes: fileSizes)
            }
            setPositions(placed.filter { r.pasted.contains($0.key) }, animated: false)
        }
        let ids = Set(r.pasted)
        canvas?.setSelection(ids, primary: r.pasted.first)
        if let first = r.pasted.first { DispatchQueue.main.async { [weak self] in self?.canvas?.reveal(first) } }
    }

    /// Asks first when the tables take fields or relationships with them.
    func removeTables(_ ids: Set<String>) {
        let remove = { [weak self] in
            _ = self?.edit(.removeTables(ids.sorted()), name: ids.count == 1 ? "Delete Table" : "Delete \(ids.count) Tables")
        }
        let loss = file.removalLoss(of: ids)
        guard !loss.isNothing, let window = canvas?.window else { return remove() }
        let names = ids.sorted().compactMap { id in file.tables.first { $0.id == id }?.name }
        let parts = [Self.count(loss.fields, "field"), Self.count(loss.refs, "relationship")].compactMap { $0 }
        confirm(names.count == 1 ? "Delete \(names[0])?" : "Delete \(names.count) tables?",
                parts.joined(separator: " and ") + " will be removed from the file. ⌘Z brings them back.", action: "Delete", in: window, perform: remove)
    }

    /// A warning sheet with a destructive button and Cancel; without a window the change is made at once.
    private func confirm(_ title: String, _ text: String, action: String, in window: NSWindow? = nil, perform: @escaping () -> Void) {
        guard let window = window ?? canvas?.window else { return perform() }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: action).hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { perform() } }
    }

    private static func count(_ n: Int, _ noun: String) -> String? {
        n == 0 ? nil : "\(n) \(noun)\(n == 1 ? "" : "s")"
    }

    @discardableResult func addColumn(_ name: String, type: String, required: Bool = false, to table: String) -> Bool {
        // A field that only says `Object` becomes a document first; one ⌘Z undoes both.
        if file.table(table) == nil, let f = bareObject(table), let c = file.column(f) { changeType(of: f.column, in: f.table, to: c.ty.text) }
        guard edit(.addColumn(table: table, name: name, type: type, required: required), name: "Add Column") != nil else { return false }
        if closedDocuments.contains(table) { toggleDocument(table) }
        canvas?.selectField(FieldID(table: table, column: name.trimmingCharacters(in: .whitespaces)))
        return true
    }

    func removeColumn(_ column: String, of table: String) {
        edit(.removeColumn(table: table, column: column), name: "Delete Column")
    }

    func addRef(_ spec: RefSpec) {
        if edit(.addRef(spec), name: "Add Relationship") != nil { select(spec) }
    }

    func connectingChanged(_ isOn: Bool) { if isConnecting != isOn { isConnecting = isOn } }

    func toggleConnecting() {
        if isConnecting { canvas?.cancelConnection() } else { canvas?.startConnecting() }
    }

    func changeRef(_ ref: DiagramRef, to spec: RefSpec) {
        guard let i = fileIndex(of: ref), edit(.changeRef(i, to: spec), name: "Change Relationship") != nil else { return }
        select(spec)
    }

    private func select(_ spec: RefSpec) {
        if let new = schema.refs.firstIndex(where: { $0.kind == .reference && $0.spec == spec }) { selectRef(new, reveal: false) }
    }

    func removeRef(_ ref: DiagramRef) {
        guard let i = fileIndex(of: ref) else { return }
        edit(.removeRef(i), name: "Delete Relationship")
    }

    /// The Delete key: the selected relationship, field or tables. The `_id` of a collection stays.
    func removeSelection() {
        if let i = selectedRef, schema.refs.indices.contains(i) { removeRef(schema.refs[i]) }
        else if let f = selectedField { if !file.isFixed(f) { removeColumn(f.column, of: f.table) } }
        else if !selectedTables.isEmpty { removeTables(selectedTables) }
    }

    /// `schema` can show only a part of the file's relationships.
    private func fileIndex(of ref: DiagramRef) -> Int? {
        file.refs.firstIndex { $0.kind == ref.kind && $0.span == ref.span }
    }

    /// Nil when nothing was written.
    @discardableResult private func edit(_ edit: SchemaEdit, name: String) -> EditResult? {
        guard canEdit, let source = lastSource else { return nil }
        do {
            let result = try applyEdit(edit, to: source, nameStyles: NameStyles.all())
            guard !result.edits.isEmpty else { return nil }
            return write(FileEdit(name: name, before: source, after: result.source, renamedTables: result.renamedTables)) ? result : nil
        } catch {
            editProblem = EditProblem(message: error.message)
            return nil
        }
    }

    /// Writes an edit (or its undo) to the file and shows it through the normal reload.
    @discardableResult private func write(_ edit: FileEdit) -> Bool {
        guard let url else { return false }
        guard edit.before == lastSource else {
            editProblem = EditProblem(message: "The file has changed since this edit, so it can't be undone or redone here.")
            return false
        }
        do {
            try SchemaFile.replace(edit.before, with: edit.after, at: url)
        } catch SchemaFile.WriteError.changedOnDisk {
            editProblem = EditProblem(message: "\(url.lastPathComponent) has changed on disk. Nothing was written. Reload it and try again.", offersReload: true)
            return false
        } catch SchemaFile.WriteError.readOnly {
            editProblem = EditProblem(message: "\(url.lastPathComponent) is read-only.")
            return false
        } catch {
            editProblem = EditProblem(message: "Can't write \(url.lastPathComponent): \(error.localizedDescription)")
            return false
        }
        let ids = edit.renamedTables
        let tables = Set(selectedTables.map { ids[$0] ?? $0 }), primary = selection.map { ids[$0] ?? $0 }
        let ref = selectedRef, refCount = schema.refs.count
        if !ids.isEmpty {
            arrangeSerial += 1
            rememberedPositions = rememberedPositions.mapValues { LayoutStore.renaming($0, ids) }
            store?.renameTables(ids)
            closedDocuments = Set(closedDocuments.map { ids[$0] ?? $0 })
            store?.save(closedDocuments: closedDocuments)
        }
        reload(initial: false)
        let left = tables.filter { schema.table(id: $0) != nil }
        if !left.isEmpty { canvas?.setSelection(left, primary: primary.flatMap { left.contains($0) ? $0 : nil } ?? left.first) }
        if let ref, selectedRef == nil, schema.refs.count == refCount { selectRef(ref, reveal: false) }
        registerEditUndo(edit.reversed)
        return true
    }

    private func registerEditUndo(_ edit: FileEdit) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { $0.write(edit) }
        undoManager.setActionName(edit.name)
        undoSerial += 1
    }

    /// Switches to the view an undo step belongs to, if it still exists.
    private func show(_ target: DiagramView) {
        if view != target { selectView(target) }
    }

    func viewportChanged(zoom: CGFloat, offset: CGPoint) {
        store?.save(viewport: .init(zoom: zoom, x: offset.x, y: offset.y), for: view.storageKey)
    }

    /// Shows what a `dbgram open` request asks for. Unknown names are ignored (the CLI checks them first).
    func reveal(_ request: OpenRequest) {
        guard let fileModel else { return }
        if let d = request.diagram, let view = fileModel.findView(d) { selectView(view) }
        else if let g = request.group, let group = fileModel.findGroup(g) { selectView(.group(group.name)) }
        if let name = request.table, let table = fileModel.findTable(name) {
            if schema.table(id: table.id) == nil { selectView(.main) }
            select(table.id, focus: true)
        } else if let spec = request.ref {
            if schema.findRef(spec) == nil, fileModel.findRef(spec) != nil { selectView(.main) }
            if let i = schema.findRef(spec) { selectRef(i, reveal: true) }
        }
    }

    /// Picks a view by diagram or group name (debug hooks).
    func selectView(named name: String) {
        if let v = fileModel?.findView(name) { selectView(v) }
    }

    /// Where a new field goes: into the selected object, else next to the selected field, else into the selected table.
    var editedTable: String? {
        selectedField.map { file.documentID(of: $0) ?? $0.table } ?? selection
    }

    /// The field that would hold the document with this id, when it only says `Object` so far.
    private func bareObject(_ id: String) -> FieldID? {
        file.tables.lazy.filter { id.hasPrefix($0.id + ".") }.flatMap { t in t.columns.map { FieldID(table: t.id, column: $0.name) } }
            .first { self.file.documentID(of: $0) == id }
    }

    /// The table of a card and every object in it, where a new field can go.
    func places(in card: String) -> [String] {
        let tables = file.tables.filter { $0.id == card || $0.owner != nil && schema.card(holding: $0.id) == card }
        return tables.flatMap { t in
            [t.id] + t.columns.compactMap { file.documentID(of: FieldID(table: t.id, column: $0.name)) }.filter { file.table($0) == nil }
        }
    }

    func placeName(_ id: String) -> String {
        file.table(id)?.displayName ?? file.databases.first { id.hasPrefix($0.name + ".") }.map { String(id.dropFirst($0.name.count + 1)) } ?? id
    }

    func selectRef(_ i: Int?, reveal: Bool) {
        selectedRef = i
        if i != nil { selection = nil; selectedTables = []; selectedEnum = nil }
        canvas?.selectRef(i, reveal: reveal)
    }

    /// Shows an enum in the inspector and clears the canvas selection.
    func selectEnum(_ id: String?) {
        canvas?.select(nil)
        selection = nil
        selectedTables = []
        selectedRef = nil
        selectedEnum = id
    }

    func select(_ id: String?, focus: Bool) {
        let id = id.map(schema.card(holding:))
        selection = id
        selectedTables = id.map { [$0] } ?? []
        if id != nil { selectedRef = nil; selectedEnum = nil }
        guard let canvas else { return }
        if let id, focus { canvas.focus(table: id) } else { canvas.select(id) }
    }

    /// ⌘-click in the sidebar: add or remove a table without losing the rest of the selection.
    func toggle(_ id: String) {
        canvas?.toggle(id)
    }

    // MARK: export

    /// The diagram with every object open: a picture can't be unfolded.
    var exportScene: DiagramScene? {
        guard let scene, let fileStyle, Self.nestsDocuments, !closedDocuments.isEmpty,
              let whole = DiagramModel(file: file, view: .main, source: lastSource, nested: true, closed: []),
              let shown = view == .main ? whole : DiagramModel(file: file, view: view, source: lastSource, nested: true, closed: []) else { return scene }
        let sizes = DiagramScene(schema: whole, positions: [:]).sizes
        let grown = sizes.filter { id, size in fileSizes[id].map { size.height > $0.height } ?? false }.keys.sorted()
        guard !grown.isEmpty else { return scene }
        let positions = SchemaLayout.makeRoom(for: grown, positions: layoutPositions, sizes: sizes).merging(scene.positions) { new, _ in new }
        return DiagramScene(schema: shown, style: fileStyle, sizes: sizes, positions: positions)
    }

    var hasCollections: Bool { file.tables.contains { $0.kind == .collection } }

    func copyMongoose(of collection: String) {
        guard let text = MongooseExport.text(file, collections: [collection]) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Shows the export sheet: which collections, and as JavaScript or Markdown.
    var isExportingSchemas = false

    /// Saves `collections` as Mongoose schemas in one JavaScript file, or in Markdown for documentation.
    func exportMongoose(_ collections: Set<String>, markdown: Bool) {
        let text = markdown ? MongooseExport.markdown(file, collections: collections) : MongooseExport.text(file, collections: collections)
        guard let window = canvas?.window, let text else { return }
        let panel = NSSavePanel()
        let type = markdown ? UTType(filenameExtension: "md") ?? .plainText : .javaScript
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = (url?.deletingPathExtension().lastPathComponent ?? "schema") + (markdown ? ".md" : ".js")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let dest = panel.url else { return }
            do { try text.write(to: dest, atomically: true, encoding: .utf8) }
            catch { self?.editProblem = EditProblem(message: "Can't write \(dest.lastPathComponent): \(error.localizedDescription)") }
        }
    }

    /// Saves the whole diagram, or with `visibleOnly` just what the canvas shows, at screen resolution.
    func exportPNG(visibleOnly: Bool = false) {
        guard let scene = exportScene, let canvas, let window = canvas.window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let name = url?.deletingPathExtension().lastPathComponent ?? "schema"
        panel.nameFieldStringValue = name + (visibleOnly ? " (view)" : "") + ".png"
        let theme = Theme.current(window.effectiveAppearance)
        let area = visibleOnly ? canvas.visibleWorldRect : nil
        let scale = visibleOnly ? canvas.zoom * window.backingScaleFactor : 2
        let edgeWidth = visibleOnly ? canvas.edgeLineWidth : 1.5
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let dest = panel.url,
                  let image = ImageExporter.render(scene, theme: theme, scale: scale, area: area, edgeWidth: edgeWidth) else { return }
            try? ImageExporter.writePNG(image, to: dest)
        }
    }
}

/// Watches a file for changes. Kernel file events give instant reloads; a once-a-second check of the
/// file's identity, size and modification time re-attaches after the file is replaced or recreated
/// (however late) and catches changes the events miss, e.g. on network or synced folders.
final class FileWatcher {
    private struct Stamp: Equatable {
        var inode: UInt64
        var size: Int64
        var modified: timespec

        static func == (a: Stamp, b: Stamp) -> Bool {
            a.inode == b.inode && a.size == b.size && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
        }
    }

    private let url: URL
    private let onChange: () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var watchedInode: UInt64?
    private var lastStamp: Stamp?
    private var timer: Timer?
    private var debounce: DispatchWorkItem?

    init(url: URL, onChange: @escaping () -> Void) {
        self.url = url
        self.onChange = onChange
        lastStamp = stamp()
        attach()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.check() }
        timer.tolerance = 0.3
        // .common so it keeps running while the user drags or scrolls.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    deinit {
        timer?.invalidate()
        source?.cancel()
    }

    private func stamp() -> Stamp? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return Stamp(inode: UInt64(st.st_ino), size: Int64(st.st_size), modified: st.st_mtimespec)
    }

    private func attach() {
        source?.cancel()
        source = nil
        watchedInode = nil
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }  // Missing for now; check() attaches when it reappears.
        var st = stat()
        if fstat(fd, &st) == 0 { watchedInode = UInt64(st.st_ino) }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .attrib], queue: .main)
        src.setEventHandler { [weak self, weak src] in
            guard let self, let src else { return }
            if !src.data.intersection([.delete, .rename]).isEmpty {
                // Replaced by an atomic save: watch the new file once it is in place.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.attach() }
            }
            self.fire()
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    private func check() {
        let current = stamp()
        if let current, source == nil || current.inode != watchedInode { attach() }
        if current != lastStamp { fire() }
    }

    private func fire() {
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lastStamp = self.stamp()
            self.onChange()
        }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }
}

enum RecentFiles {
    private static let key = "recentFiles"

    static var all: [URL] {
        (UserDefaults.standard.stringArray(forKey: key) ?? [])
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func add(_ url: URL) {
        var list = UserDefaults.standard.stringArray(forKey: key) ?? []
        list.removeAll { $0 == url.path }
        list.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(list.prefix(10)), forKey: key)
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }
}
