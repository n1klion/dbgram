import Foundation

/// `dbgram open FILE… [--table T] [--diagram D | --group G] [--ref R]`
public struct OpenArguments: Equatable {
    public var files: [String]
    public var table: String?
    public var diagram: String?
    public var group: String?
    public var ref: String?

    public var focusesSomething: Bool { table != nil || diagram != nil || group != nil || ref != nil }
}

/// `dbgram check FILE… [--json] [--strict]`
public struct CheckArguments: Equatable {
    public var files: [String]
    public var json: Bool
    public var strict: Bool
}

/// `dbgram render FILE OUT.png [--diagram D | --group G] [--style S] [--dark] [--scale N]`
public struct RenderArguments: Equatable {
    public var input: String
    public var output: String
    public var diagram: String?
    public var group: String?
    public var style: LayoutStyle
    public var dark: Bool
    public var scale: Double
}

/// `dbgram guide [--path]`
public struct GuideArguments: Equatable {
    public var path: Bool
}

/// Parsing of each command's arguments. Pure, so every error path is tested. A new command adds its own
/// `parseX` next to these (see `CLIOptions`) and is registered in `CLI.commands` in the app target.
public enum CLIArguments {
    public static func parseOpen(_ args: [String]) throws -> OpenArguments {
        let o = try CLIOptions.parse(args, valued: ["--table", "--diagram", "--group", "--ref"])
        guard !o.positional.isEmpty else { throw CLIError("open: expected a FILE") }
        let r = OpenArguments(files: o.positional, table: o["--table"], diagram: o["--diagram"], group: o["--group"], ref: o["--ref"])
        if r.diagram != nil, r.group != nil { throw CLIError("open: --diagram and --group can't be used together") }
        if r.files.count > 1, r.focusesSomething { throw CLIError("open: --table, --diagram, --group and --ref work with a single file") }
        return r
    }

    public static func parseCheck(_ args: [String]) throws -> CheckArguments {
        let o = try CLIOptions.parse(args, flagged: ["--json", "--strict"])
        guard !o.positional.isEmpty else { throw CLIError("check: expected at least one FILE") }
        return CheckArguments(files: o.positional, json: o.has("--json"), strict: o.has("--strict"))
    }

    public static func parseRender(_ args: [String]) throws -> RenderArguments {
        let o = try CLIOptions.parse(args, valued: ["--diagram", "--group", "--style", "--scale"], flagged: ["--dark"])
        guard o.positional.count == 2 else { throw CLIError("render: expected FILE and OUT.png") }
        if o["--diagram"] != nil, o["--group"] != nil { throw CLIError("render: --diagram and --group can't be used together") }
        var style = LayoutStyle.leftRight
        if let s = o["--style"] {
            guard let parsed = LayoutStyle(cliName: s) else {
                throw CLIError("unknown style `\(s)`; expected \(LayoutStyle.cliNames.joined(separator: ", "))")
            }
            style = parsed
        }
        var scale = 2.0
        if let s = o["--scale"] {
            guard let v = Double(s), v.isFinite, v > 0 else { throw CLIError("invalid --scale `\(s)`; expected a number above 0") }
            scale = v
        }
        return RenderArguments(input: o.positional[0], output: o.positional[1], diagram: o["--diagram"], group: o["--group"],
                               style: style, dark: o.has("--dark"), scale: scale)
    }

    public static func parseGuide(_ args: [String]) throws -> GuideArguments {
        let o = try CLIOptions.parse(args, flagged: ["--path"])
        guard o.positional.isEmpty else { throw CLIError("guide: unexpected argument `\(o.positional[0])`") }
        return GuideArguments(path: o.has("--path"))
    }
}

public extension LayoutStyle {
    /// The spellings `--style` documents, `left-right` first.
    static let cliNames = ["left-right", "pipeline", "compact"]

    /// `left-right`, plus `left_to_right`, `leftRight` and any case (older scripts and schematic's own spelling).
    init?(cliName: String) {
        switch cliName.lowercased().filter({ $0 != "-" && $0 != "_" }) {
        case "leftright", "lefttoright": self = .leftRight
        case "pipeline": self = .pipeline
        case "compact": self = .compact
        default: return nil
        }
    }
}
