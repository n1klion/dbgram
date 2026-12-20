import AppKit
import DBGramCore
import SwiftUI

struct DBGramApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @FocusedValue(\.windowActions) private var actions
    @StateObject private var updater = Updater.shared

    init() {
        // GUI only: `dbgram <command>` exits in main.swift before DBGramApp is created.
        Updater.shared.start()
    }

    var body: some Scene {
        WindowGroup(for: URL.self) { $url in
            ContentView(fileURL: $url)
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1400, height: 900)
        // File-open events are routed by AppDelegate/Opener; without this SwiftUI adds an extra empty window.
        .handlesExternalEvents(matching: [])
        .commands {
            CommandGroup(after: .appInfo) {
                if updater.isAvailable { CheckForUpdatesCommand(updater: updater) }
            }
            CommandGroup(replacing: .newItem) {
                Button("Open…") { actions?.open() }.keyboardShortcut("o")
                Button("Paste Schema from Clipboard") { actions?.paste() }.keyboardShortcut("v", modifiers: [.command, .shift])
                Divider()
                Button("Export PNG…") { actions?.export() }.keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Export Visible Area as PNG…") { actions?.exportVisible() }.keyboardShortcut("e", modifiers: [.command, .shift, .option])
            }
            CommandGroup(after: .textEditing) {
                Button("Find Table…") { actions?.find() }.keyboardShortcut("f")
            }
            CommandGroup(before: .toolbar) {
                Button("Zoom In") { actions?.zoomIn() }.keyboardShortcut("=")
                Button("Zoom Out") { actions?.zoomOut() }.keyboardShortcut("-")
                Button("Zoom to Fit") { actions?.zoomFit() }.keyboardShortcut("0")
                Button("Actual Size") { actions?.zoomActual() }.keyboardShortcut("1")
                Divider()
                Button("Auto-Arrange Tables") { actions?.arrange(nil) }.keyboardShortcut("l", modifiers: [.command, .shift])
                Menu("Auto-Arrange Style") {
                    ForEach(LayoutStyle.allCases, id: \.self) { style in
                        Button(style.title) { actions?.arrange(style) }
                    }
                }
                Button("Next Diagram") { actions?.nextView() }.keyboardShortcut("]")
                Button("Previous Diagram") { actions?.previousView() }.keyboardShortcut("[")
                Divider()
                Button("Toggle Editing") { actions?.toggleEditing() }.keyboardShortcut("e")
                Button("Show Objects Inside Cards or Beside Them") { actions?.toggleNesting() }
                Button("Toggle Inspector") { actions?.toggleInspector() }.keyboardShortcut("i", modifiers: [.command, .option])
                Divider()
            }
        }

        WindowGroup("Pasted Schema", id: "paste") {
            PasteWindowView().frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1400, height: 900)
        .handlesExternalEvents(matching: [])

        Settings { SettingsView(updater: updater) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable (swift run) rather than from the .app bundle.
        NSApp.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        // `DBGram schema.schm` from a terminal.
        for arg in CommandLine.arguments.dropFirst() where arg.lowercased().hasSuffix(".schm") {
            let url = URL(fileURLWithPath: arg)
            if FileManager.default.fileExists(atPath: url.path) { Opener.open(url) }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.isFileURL { Opener.open(url) }
            // `dbgram open …` from the command line.
            else if let request = OpenRequest(url: url) { Opener.open(request) }
        }
    }
}

/// Bridges AppKit file-open events (Finder, Dock, `open -a`) to SwiftUI windows.
@MainActor
enum Opener {
    private static var openWindow: OpenWindowAction?
    private static var pending: [URL] = []
    static var pendingPaste: String?

    static func takePaste() -> String? {
        defer { pendingPaste = nil }
        return pendingPaste
    }

    static func register(_ action: OpenWindowAction) {
        if openWindow == nil { openWindow = action }
    }

    /// Windows that show nothing yet; a file opened from Finder lands in one of these first.
    private static var emptyWindows: [(id: UUID, adopt: (URL) -> Void)] = []

    static func registerEmpty(_ id: UUID, adopt: @escaping (URL) -> Void) {
        emptyWindows.removeAll { $0.id == id }
        emptyWindows.append((id, adopt))
    }

    static func unregisterEmpty(_ id: UUID) {
        emptyWindows.removeAll { $0.id == id }
    }

    /// Windows with a file, so opening the same file again (e.g. from the CLI) reuses its window.
    private final class Weak { weak var model: DocumentModel?; init(_ m: DocumentModel) { model = m } }
    private static var documents: [Weak] = []
    /// What to show in files that are still opening, by path.
    private static var pendingReveals: [String: OpenRequest] = [:]

    private static func key(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    static func track(_ model: DocumentModel) {
        documents.removeAll { $0.model == nil || $0.model === model }
        documents.append(Weak(model))
    }

    static func takeReveal(for url: URL) -> OpenRequest? {
        pendingReveals.removeValue(forKey: key(url))
    }

    static func open(_ request: OpenRequest) {
        let path = key(request.file)
        documents.removeAll { $0.model == nil }
        if let model = documents.lazy.compactMap(\.model).first(where: { $0.url.map(key) == path && $0.canvas?.window?.isVisible == true }),
           let window = model.canvas?.window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            if request.focusesSomething { model.reveal(request) }
            return
        }
        if request.focusesSomething { pendingReveals[path] = request }
        open(request.file)
    }

    static func open(_ url: URL) {
        if !emptyWindows.isEmpty {
            emptyWindows.removeFirst().adopt(url)
        } else if let openWindow {
            openWindow(value: url)
        } else {
            pending.append(url)
            DispatchQueue.main.async { requestWindow() }
        }
    }

    /// Launching with a file makes SwiftUI skip its first window, the one that would take the file;
    /// a reopen event, as from a click in the Dock, makes it create one.
    private static func requestWindow() {
        guard !pending.isEmpty, !NSApp.windows.contains(where: \.isVisible) else { return }
        let reopen = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
                                            targetDescriptor: .currentProcess(), returnID: AEReturnID(kAutoGenerateReturnID),
                                            transactionID: AETransactionID(kAnyTransactionID))
        _ = try? reopen.sendEvent(options: .noReply, timeout: TimeInterval(kAEDefaultTimeout))
    }

    static func takePending() -> URL? {
        guard !pending.isEmpty else { return nil }
        let first = pending.removeFirst()
        for url in pending { openWindow?(value: url) }
        pending = []
        return first
    }
}

/// Menu commands for the focused window. A class created once per window: a struct of closures
/// rebuilt on every view update looks like a focus change to SwiftUI and loops layout forever.
final class WindowActions {
    var open: () -> Void = {}
    var paste: () -> Void = {}
    var export: () -> Void = {}
    var exportVisible: () -> Void = {}
    var arrange: (LayoutStyle?) -> Void = { _ in }
    var nextView: () -> Void = {}
    var previousView: () -> Void = {}
    var find: () -> Void = {}
    var zoomIn: () -> Void = {}
    var zoomOut: () -> Void = {}
    var zoomFit: () -> Void = {}
    var zoomActual: () -> Void = {}
    var toggleInspector: () -> Void = {}
    var toggleEditing: () -> Void = {}
    var toggleNesting: () -> Void = {}
}

struct WindowActionsKey: FocusedValueKey { typealias Value = WindowActions }

extension FocusedValues {
    var windowActions: WindowActions? {
        get { self[WindowActionsKey.self] }
        set { self[WindowActionsKey.self] = newValue }
    }
}
