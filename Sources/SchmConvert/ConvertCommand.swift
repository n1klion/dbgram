import CoreGraphics
import DBGramCore
import Foundation

/// `dbgram convert IN.dbml|IN.dmm [-o OUT.schm] [--db NAME] [--keep-layout|--no-keep-layout] [--force]`
public enum ConvertCommand {
    public static let usage = """
    usage: dbgram convert <in.dbml|in.dmm> [-o out.schm] [--db NAME] [--keep-layout | --no-keep-layout] [--force]
      Converts a DBML file (DBGram 1.x) or a Moon Modeler file (MongoGram) to a Schematic file.
      Without -o the result goes to stdout. --db names the database (default: the DBML project or the
      model name, else `main`). --keep-layout (default with -o) carries the stored table positions to
      the new file's layout; an existing layout is kept unless --force is given.
      Notes about what was not carried over go to stderr. Exit status 1 when the result has errors.
    """

    /// Runs the command; returns the exit status.
    /// - Parameters:
    ///   - layoutDirectory: where layouts are stored (default `~/Library/Application Support/DBGram/Layouts`).
    public static func run(
        arguments: [String],
        layoutDirectory: URL? = nil,
        standardOutput: (String) -> Void = { FileHandle.standardOutput.write(Data($0.utf8)) },
        standardError: (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
    ) -> Int32 {
        var input: String?, output: String?, database: String?
        var keep: Bool?, force = false
        var i = 0
        func usageError(_ m: String) -> Int32 { standardError("dbgram: \(m)\n\n\(usage)"); return 2 }
        while i < arguments.count {
            let a = arguments[i]
            switch a {
            case "-o", "--output", "--db":
                guard i + 1 < arguments.count else { return usageError("\(a) needs a value") }
                if a == "--db" { database = arguments[i + 1] } else { output = arguments[i + 1] }
                i += 2
                continue
            case "--keep-layout": keep = true
            case "--no-keep-layout": keep = false
            case "--force": force = true
            case "-h", "--help": standardOutput(usage + "\n"); return 0
            default:
                if a.hasPrefix("-") && a != "-" { return usageError("unknown option \(a)") }
                guard input == nil else { return usageError("only one input file is supported") }
                input = a
            }
            i += 1
        }
        guard let input else { return usageError("no input file given") }
        if output == nil, keep == true { return usageError("--keep-layout needs -o: the layout belongs to the output file") }
        if let database, !Schm.isBareIdentifier(database) { standardError("warning: --db \(database) is not a plain identifier; it is written quoted") }

        let inURL = URL(fileURLWithPath: input).standardizedFileURL
        let ext = inURL.pathExtension.lowercased()
        guard ext == "dbml" || ext == "dmm" else { return usageError("\(input): expected a .dbml or .dmm file") }
        guard let data = FileManager.default.contents(atPath: inURL.path), let source = String(data: data, encoding: .utf8) else {
            standardError("dbgram: can't read \(input) as UTF-8 text")
            return 1
        }

        let keepLayout = keep ?? (output != nil)
        var v1: LayoutV1?
        if ext == "dbml", keepLayout, let store = LayoutStore(for: inURL, directory: layoutDirectory) {
            v1 = LayoutV1.read(store.fileURL)
        }
        var result = ext == "dbml"
            ? DBMLConverter.convert(source, database: database, positions: v1?.points)
            : DMMConverter.convert(source, database: database)
        if let style = v1?.style { result.style = style }

        var report = result.report
        if let output {
            let outURL = URL(fileURLWithPath: output).standardizedFileURL
            do {
                try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try result.text.write(to: outURL, atomically: true, encoding: .utf8)
            } catch {
                standardError("dbgram: can't write \(output): \(error.localizedDescription)")
                return 1
            }
            if keepLayout, result.positions != nil {
                report.append(contentsOf: PositionMigration.write(result, for: outURL, directory: layoutDirectory, force: force))
            }
        } else {
            standardOutput(result.text)
        }
        for n in report { standardError("\(n.severity.rawValue): \(n.message)") }
        return result.hasErrors ? 1 : 0
    }
}

/// The layout file DBGram 1.x wrote for a DBML file: positions by table id, in one flat map.
struct LayoutV1: Decodable {
    var positions: [String: [CGFloat]] = [:]
    var style: String?
    var version: Int?

    var points: [String: CGPoint]? {
        let p = positions.compactMapValues { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
        return p.isEmpty ? nil : p
    }

    static func read(_ url: URL) -> LayoutV1? {
        guard let data = try? Data(contentsOf: url), let v = try? JSONDecoder().decode(LayoutV1.self, from: data),
              v.version == nil else { return nil }
        return v
    }
}

enum PositionMigration {
    /// Saves the positions of a conversion as the layout of `file` (DBGram 2.0's layout store).
    /// An existing layout is kept unless `force`.
    static func write(_ result: ConversionResult, for file: URL, directory: URL?, force: Bool) -> [ConversionNote] {
        guard let positions = result.positions, let store = LayoutStore(for: file, directory: directory) else { return [] }
        if !store.data.positions.isEmpty {
            if !force { return [.init(.warning, "a layout is already stored for \(file.lastPathComponent); kept (use --force to replace it)")] }
            try? FileManager.default.removeItem(at: store.fileURL)
        }
        guard let fresh = LayoutStore(for: file, directory: directory) else { return [] }
        for (key, map) in positions.sorted(by: { $0.key < $1.key }) { fresh.save(positions: map, for: key) }
        if let s = result.style.flatMap(LayoutStyle.init(rawValue:)), positions["main"] != nil { fresh.save(style: s, for: "main") }
        fresh.flush()
        let count = positions.values.reduce(0) { $0 + $1.count }
        return [.init(.note, "stored \(count) table position(s) in \(positions.count) layout(s) for \(file.lastPathComponent)")]
    }
}
