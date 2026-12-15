import Foundation

/// Splits a command line into positional arguments, `--flag`s and `--option value`s (also `--option=value`).
/// Shared by every command, so errors read the same everywhere.
public struct CLIOptions: Equatable {
    public var positional: [String] = []
    public var values: [String: String] = [:]
    public var flags: Set<String> = []

    public func has(_ flag: String) -> Bool { flags.contains(flag) }
    public subscript(option: String) -> String? { values[option] }

    /// - Parameters:
    ///   - valued: options that take a value, written with the leading dashes (`--table`)
    ///   - flagged: options without a value (`--json`)
    public static func parse(_ args: [String], valued: Set<String> = [], flagged: Set<String> = []) throws -> CLIOptions {
        var out = CLIOptions()
        var i = 0
        var optionsEnded = false
        while i < args.count {
            let a = args[i]
            i += 1
            if optionsEnded || a == "-" || !a.hasPrefix("-") {
                out.positional.append(a)
            } else if a == "--" {
                optionsEnded = true
            } else {
                var name = a, inline: String?
                if a.hasPrefix("--"), let eq = a.firstIndex(of: "=") {
                    name = String(a[..<eq])
                    inline = String(a[a.index(after: eq)...])
                }
                if valued.contains(name) {
                    if let inline {
                        out.values[name] = inline
                    } else {
                        guard i < args.count else { throw CLIError("option `\(name)` needs a value") }
                        out.values[name] = args[i]
                        i += 1
                    }
                } else if flagged.contains(name) {
                    if inline != nil { throw CLIError("option `\(name)` doesn't take a value") }
                    out.flags.insert(name)
                } else {
                    throw CLIError("unknown option `\(a)`")
                }
            }
        }
        return out
    }
}
