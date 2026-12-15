import AppKit
import DBGramCore
import SchmKit

/// What to show once a file is open: a group view, a table, or a relationship.
/// Travels from the command line to the running app as `dbgram://open?path=…&group=…&table=…&ref=…`.
struct OpenRequest: Equatable {
    var file: URL
    var group: String?
    var table: String?
    var ref: String?

    static let scheme = "dbgram"

    var url: URL {
        var c = URLComponents()
        c.scheme = Self.scheme
        c.host = "open"
        c.queryItems = [URLQueryItem(name: "path", value: file.path)]
            + [("group", group), ("table", table), ("ref", ref)].compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }
        return c.url!
    }

    init(file: URL, group: String? = nil, table: String? = nil, ref: String? = nil) {
        self.file = file
        self.group = group
        self.table = table
        self.ref = ref
    }

    init?(url: URL) {
        guard url.scheme == Self.scheme, url.host == "open",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let path = items.first(where: { $0.name == "path" })?.value, !path.isEmpty else { return nil }
        let value = { (name: String) in items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        self.init(file: URL(fileURLWithPath: path), group: value("group"), table: value("table"), ref: value("ref"))
    }

    var focusesSomething: Bool { group != nil || table != nil || ref != nil }
}

/// `dbgram <command> …`: lets scripts and agents open, check and render schemas.
/// Runs before the app starts; returns nil when the arguments aren't a CLI command (normal app launch).
enum CLI {
    static let commands: Set<String> = ["open", "check", "render", "help", "--help", "-h", "--version", "version"]

    static func run(_ args: [String]) -> Int32? {
        let rest = Array(args.dropFirst())
        guard let first = rest.first else { return nil }
        // Legacy spelling, kept for scripts/screenshots.sh and existing users.
        if rest.contains("--render") { return ImageExporter.runCommandLine(args) }
        if commands.contains(first) {
            let tail = Array(rest.dropFirst())
            switch first {
            case "open": return open(tail)
            case "check": return check(tail)
            case "render": return ImageExporter.runCommandLine(["DBGram", "--render"] + tail)
            case "--version", "version": print(version); return 0
            default: print(usage); return 0
            }
        }
        // `dbgram schema.schm` from inside the installed app: hand the files to the running app
        // instead of starting a second copy. (`swift run DBGram file.schm` still launches directly.)
        if appBundle() != nil, rest.allSatisfy({ $0.lowercased().hasSuffix(".schm") }) {
            return open(rest)
        }
        return nil
    }

    static let usage = """
    DBGram \(version): a native viewer for Schematic schemas (.schm).

    usage:
      dbgram open <file.schm>… [--table DB.NAME] [--group NAME] [--ref DB.TABLE.COLUMN]
          Open schemas in the DBGram app (reuses the window when the file is already open; the app
          live-reloads on save). --group shows one group, --table selects and centers a table,
          --ref selects a relationship by one of its columns. Names are checked first: unknown names
          exit with status 1 and the window is not opened.
      dbgram check <file.schm>… [--json]
          Parse without opening a window. Prints diagnostics as `file:line:col: severity[code]: message`
          and exits with status 1 when there are errors (warnings alone exit 0).
      dbgram render <file.schm> <out.png> [--dark] [--scale N] [--style leftRight|pipeline|compact] [--diagram NAME] [--group NAME]
          Render a diagram to a PNG without opening a window.
      dbgram help | --version
    """

    static var version: String {
        // Through a symlink (~/.local/bin/dbgram) Bundle.main isn't the app, so read the bundle the binary is in.
        let bundle = appBundle().flatMap(Bundle.init(url:)) ?? .main
        return bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    // MARK: open

    private static func open(_ args: [String]) -> Int32 {
        var files: [String] = [], group: String?, table: String?, ref: String?
        var i = 0
        while i < args.count {
            let a = args[i]
            switch a {
            case "--table", "--group", "--ref":
                guard i + 1 < args.count else { return fail("\(a) needs a value") }
                let v = args[i + 1]
                if a == "--table" { table = v } else if a == "--group" { group = v } else { ref = v }
                i += 2
                continue
            default:
                if a.hasPrefix("-") { return fail("unknown option \(a)\n\n\(usage)") }
                files.append(a)
            }
            i += 1
        }
        guard !files.isEmpty else { return fail("no file given\n\n\(usage)") }
        if files.count > 1, group != nil || table != nil || ref != nil {
            return fail("--table, --group and --ref work with a single file")
        }

        var requests: [OpenRequest] = []
        for path in files {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard FileManager.default.fileExists(atPath: url.path) else { return fail("\(path): no such file") }
            var request = OpenRequest(file: url)
            if group != nil || table != nil || ref != nil {
                guard let source = try? String(contentsOf: url, encoding: .utf8) else { return fail("\(path): can't read as UTF-8 text") }
                let schema = DiagramModel(file: SchmKit.parse(source), source: source)!
                // Resolve to canonical names so the app doesn't have to guess again.
                if let group {
                    guard let g = schema.findGroup(group) else {
                        return fail("\(path): no group '\(group)'" + choices(schema.file.groups.map(\.name)))
                    }
                    request.group = g.name
                }
                if let table {
                    guard let t = schema.findTable(table) else {
                        return fail("\(path): no table '\(table)'" + choices(schema.tables.map(\.id)))
                    }
                    if let g = request.group, let tg = schema.findGroup(g),
                       !tg.tables.contains(where: { schema.file.tables[$0].id == t.id }) {
                        return fail("\(path): table '\(t.id)' is not in group '\(g)'")
                    }
                    request.table = t.id
                }
                if let ref {
                    guard let r = schema.findRef(ref) else { return fail("\(path): no relationship on '\(ref)' (use DB.TABLE.COLUMN)") }
                    let end = schema.refs[r].from
                    request.ref = "\(end.table).\(end.columns.first ?? "")"
                    if let g = request.group, let tg = schema.findGroup(g) {
                        let ids = Set(tg.tables.map { schema.file.tables[$0].id })
                        if !(ids.contains(schema.refs[r].from.table) && ids.contains(schema.refs[r].to.table)) {
                            return fail("\(path): that relationship is not inside group '\(g)'")
                        }
                    }
                }
            }
            requests.append(request)
        }

        guard let app = appBundle() ?? installedApp() else {
            return fail("DBGram.app not found; install it (scripts/build-app.sh --install) or run this from inside the app bundle")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let done = DispatchSemaphore(value: 0)
        var openError: Error?
        NSWorkspace.shared.open(requests.map(\.url), withApplicationAt: app, configuration: config) { _, error in
            openError = error
            done.signal()
        }
        done.wait()
        if let openError { return fail("couldn't open DBGram: \(openError.localizedDescription)") }
        for r in requests { print("opened \(r.file.path)") }
        return 0
    }

    /// The .app this executable lives in (following a symlink such as /usr/local/bin/dbgram).
    static func appBundle() -> URL? {
        guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let app = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return app.pathExtension == "app" ? app : nil
    }

    private static func installedApp() -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "dev.n1klion.dbgram")
    }

    // MARK: check

    private static func check(_ args: [String]) -> Int32 {
        let json = args.contains("--json")
        let files = args.filter { $0 != "--json" }
        if let bad = files.first(where: { $0.hasPrefix("-") }) { return fail("unknown option \(bad)") }
        guard !files.isEmpty else { return fail("no file given\n\n\(usage)") }

        var failed = false
        var reports: [[String: Any]] = []
        for path in files {
            guard let source = try? String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8) else {
                failed = true
                if json { reports.append(["file": path, "error": "can't read file"]) } else { printErr("\(path): error: can't read file") }
                continue
            }
            let s = SchmKit.parse(source)
            let errors = s.diagnostics.filter { $0.severity == .error }.count
            if errors > 0 { failed = true }
            if json {
                reports.append([
                    "file": path,
                    "ok": errors == 0,
                    "tables": s.tables.map(\.id),
                    "refs": s.refs.count,
                    "enums": s.enums.map(\.id),
                    "groups": s.groups.map { ["name": $0.name, "tables": $0.tables.map { s.tables[$0].id }] },
                    "diagrams": s.diagrams.map { ["name": $0.name, "tables": $0.tables.map { s.tables[$0].id }] },
                    "diagnostics": s.diagnostics.map { ["severity": $0.severity.rawValue, "code": $0.code, "line": Int($0.line), "col": Int($0.col), "message": $0.message] },
                ])
            } else {
                for d in s.diagnostics { print(DiagnosticFormat.cli(d, path: path)) }
                print("\(path): \(s.tables.count) tables, \(s.refs.count) refs, \(s.groups.count) groups, \(s.diagrams.count) diagrams, \(errors) errors, \(s.diagnostics.count - errors) warnings")
            }
        }
        if json, let data = try? JSONSerialization.data(withJSONObject: files.count == 1 ? reports[0] : reports, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            print(String(decoding: data, as: UTF8.self))
        }
        return failed ? 1 : 0
    }

    // MARK: helpers

    private static func choices(_ names: [String]) -> String {
        if names.isEmpty { return " (the file has none)" }
        let shown = names.prefix(30).joined(separator: ", ")
        return "; available: \(shown)\(names.count > 30 ? ", … (\(names.count) total)" : "")"
    }

    private static func fail(_ message: String) -> Int32 {
        printErr("dbgram: \(message)")
        return message.contains("usage:") ? 2 : 1
    }

    static func printErr(_ s: String) {
        FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
    }
}
