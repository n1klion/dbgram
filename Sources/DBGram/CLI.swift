import AppKit
import DBGramCore
import SchmConvert
import SchmKit

/// `dbgram <command> …`: lets scripts and agents open, check and render schemas.
/// Runs before the app starts; returns nil when the arguments aren't a CLI command (normal app launch).
enum CLI {
    /// Every command, in one place. A new command (`convert`, …) adds a line here and a line to `usage`;
    /// its arguments are parsed by a `CLIArguments.parseX` in DBGramCore.
    static let commands: [String: ([String]) -> Int32] = [
        "open": open,
        "check": check,
        "render": render,
        "guide": guide,
        "convert": { ConvertCommand.run(arguments: $0) },
        "help": { _ in print(usage); return 0 },
        "--help": { _ in print(usage); return 0 },
        "-h": { _ in print(usage); return 0 },
        "version": { _ in print(versionLine); return 0 },
        "--version": { _ in print(versionLine); return 0 },
    ]

    static func run(_ args: [String]) -> Int32? {
        let rest = Array(args.dropFirst())
        guard let first = rest.first else { return nil }
        // Legacy spelling `DBGram --render in.schm out.png …`, kept for old scripts.
        if rest.contains("--render") { return render(rest.filter { $0 != "--render" }) }
        if let command = commands[first] { return command(Array(rest.dropFirst())) }
        // `dbgram schema.schm` from inside the installed app: hand the files to the running app
        // instead of starting a second copy. (`swift run DBGram file.schm` still launches directly.)
        if appBundle() != nil, rest.allSatisfy({ $0.lowercased().hasSuffix(".schm") }) {
            return open(rest)
        }
        return nil
    }

    static let usage = """
    dbgram \(version): view, check and render Schematic schemas (.schm).

    usage:
      dbgram open FILE… [--table DB.NAME] [--diagram NAME | --group NAME] [--ref DB.TABLE.COLUMN]
          Open schemas in the DBGram app (reuses the window when the file is already open; the app
          live-reloads on save). --diagram or --group shows that diagram or group, --table selects and
          centers a table, --ref selects a relationship by one of its columns. Short names work when
          they are unambiguous (`orders` for `shop.orders`). Names are checked first: a typo prints the
          valid names and a suggestion, exits with status 1 and opens nothing.
      dbgram check FILE… [--json] [--strict]
          Same as `schematic check`: prints `file:line:col: severity[code]: message`, or with --json
          [{file, diagnostics}]. Exit 1 on errors (with --strict on warnings too), 2 when a file can't
          be read. FILE can be `-` for standard input.
      dbgram render FILE OUT.png [--diagram NAME | --group NAME] [--style left-right|pipeline|compact] [--dark] [--scale N]
          Render a diagram to a PNG without opening a window (scale defaults to 2).
      dbgram guide [--path]
          Print the guide to writing .schm files (for AI agents); --path prints where the file is.
      dbgram convert IN.dbml|IN.dmm [-o OUT.schm] [--db NAME] [--keep-layout|--no-keep-layout] [--force]
          Convert a DBML (DBGram 1.x) or Moon Modeler (.dmm) file to .schm; notes go to stderr.
      dbgram help | --version

    exit status: 0 ok, 1 errors in the schema or an unknown name, 2 wrong command line.
    """

    static var version: String {
        // Through a symlink (~/.local/bin/dbgram) Bundle.main isn't the app, so read the bundle the binary is in.
        let bundle = appBundle().flatMap(Bundle.init(url:)) ?? .main
        return bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    static var versionLine: String { "dbgram \(version) (Schematic .schm)" }

    // MARK: open

    private static func open(_ args: [String]) -> Int32 {
        do {
            let a = try CLIArguments.parseOpen(args)
            var requests: [OpenRequest] = []
            for path in a.files {
                let url = URL(fileURLWithPath: path).standardizedFileURL
                guard FileManager.default.fileExists(atPath: url.path) else { throw CLIError("\(path): no such file", status: 1) }
                var request = OpenRequest(file: url)
                if a.focusesSomething {
                    let source = try readSource(path)
                    // Resolve to canonical names so the app doesn't have to guess again.
                    let names = try NameResolver(file: SchmKit.parse(source))
                        .resolve(table: a.table, diagram: a.diagram, group: a.group, ref: a.ref, path: path)
                    request.table = names.table
                    request.diagram = names.diagram
                    request.group = names.group
                    request.ref = names.ref
                }
                requests.append(request)
            }
            guard let app = appBundle() ?? installedApp() else {
                throw CLIError("DBGram.app not found; install it (scripts/build-app.sh --install) or run this from inside the app bundle", status: 1)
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
            if let openError { throw CLIError("couldn't open DBGram: \(openError.localizedDescription)", status: 1) }
            for r in requests { print("opened \(r.file.path)") }
            return 0
        } catch {
            return fail(error)
        }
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
        do {
            let a = try CLIArguments.parseCheck(args)
            return emit(CheckCommand.run(a, read: readSource))
        } catch {
            return fail(error)
        }
    }

    // MARK: render

    private static func render(_ args: [String]) -> Int32 {
        do {
            return try ImageExporter.run(CLIArguments.parseRender(args))
        } catch {
            return fail(error)
        }
    }

    // MARK: guide

    private static func guide(_ args: [String]) -> Int32 {
        do {
            let a = try CLIArguments.parseGuide(args)
            let exe = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
            guard let file = GuideLocator.locate(executable: exe, currentDirectory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)) else {
                throw CLIError("\(GuideLocator.fileName) not found (expected in the app's Resources or in docs/ of the repository)", status: 1)
            }
            if a.path {
                print(file.path)
            } else {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { throw CLIError("\(file.path): can't read the guide", status: 1) }
                print(text, terminator: text.hasSuffix("\n") ? "" : "\n")
            }
            return 0
        } catch {
            return fail(error)
        }
    }

    // MARK: helpers

    /// The text of a file, or of standard input for `-`; throws a readable error.
    static func readSource(_ path: String) throws -> String {
        let data: Data
        if path == "-" {
            data = FileHandle.standardInput.readDataToEndOfFile()
        } else {
            do { data = try Data(contentsOf: URL(fileURLWithPath: path)) } catch {
                let reason = (error as? CocoaError)?.code == .fileReadNoSuchFile ? "no such file" : error.localizedDescription
                throw CLIError(reason, status: 2)
            }
        }
        guard let text = String(data: data, encoding: .utf8) else { throw CLIError("not valid UTF-8 text", status: 2) }
        return text
    }

    static func emit(_ output: CLIOutput) -> Int32 {
        print(output.stdout, terminator: "")
        if !output.stderr.isEmpty { printErr(output.stderr, terminator: "") }
        return output.status
    }

    /// Prints a command line error (`dbgram: …`; wrong usage points to help) and returns its exit status.
    static func fail(_ error: Error) -> Int32 {
        let e = error as? CLIError ?? CLIError(error.localizedDescription, status: 1)
        printErr("dbgram: \(e.message)" + (e.status == 2 ? "\nrun `dbgram help` for usage" : ""))
        return e.status
    }

    static func printErr(_ s: String, terminator: String = "\n") {
        FileHandle.standardError.write((s + terminator).data(using: .utf8)!)
    }
}
