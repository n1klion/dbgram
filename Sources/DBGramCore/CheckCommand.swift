import Foundation
import SchmKit

/// `dbgram check`: the same output and exit codes as `schematic check`.
public enum CheckCommand {
    /// Runs the check for every file. `read` returns a file's text (`-` is standard input) or throws.
    /// Text mode prints `file:line:col: severity[code]: message`, JSON mode `[{file, diagnostics}]`.
    /// Exit 1 on errors (with `--strict` on warnings too), 2 when a file can't be read.
    public static func run(_ args: CheckArguments, read: (String) throws -> String) -> CLIOutput {
        var out = CLIOutput()
        var failed = false
        var reports: [(file: String, diagnostics: [Diagnostic])] = []
        for file in args.files {
            let source: String
            do { source = try read(file) } catch {
                out.stderr += "dbgram: \(file): \(error.localizedDescription)\n"
                out.status = 2
                return out
            }
            let diagnostics = SchmKit.parse(source).diagnostics
            failed = failed || diagnostics.contains { $0.severity == .error || args.strict }
            if args.json {
                reports.append((file, diagnostics))
            } else {
                for d in diagnostics { out.stdout += DiagnosticFormat.cli(d, path: file) + "\n" }
            }
        }
        if args.json { out.stdout += json(reports) + "\n" }
        out.status = failed ? 1 : 0
        return out
    }

    /// serde_json's `to_string_pretty` of `[{"diagnostics": […], "file": …}]`: sorted keys, two-space indent.
    public static func json(_ reports: [(file: String, diagnostics: [Diagnostic])]) -> String {
        if reports.isEmpty { return "[]" }
        let items = reports.map { r -> String in
            let diags: String
            if r.diagnostics.isEmpty {
                diags = "[]"
            } else {
                let list = r.diagnostics.map { d in
                    """
                          {
                            "code": \(quote(d.code)),
                            "col": \(d.col),
                            "line": \(d.line),
                            "message": \(quote(d.message)),
                            "severity": \(quote(d.severity.rawValue)),
                            "span": {
                              "end": \(d.span.end),
                              "start": \(d.span.start)
                            }
                          }
                    """
                }
                diags = "[\n" + list.joined(separator: ",\n") + "\n    ]"
            }
            return "  {\n    \"diagnostics\": \(diags),\n    \"file\": \(quote(r.file))\n  }"
        }
        return "[\n" + items.joined(separator: ",\n") + "\n]"
    }

    /// A JSON string the way serde writes it: only `"`, `\` and control characters are escaped.
    static func quote(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case _ where u.value < 0x20: out += String(format: "\\u%04x", u.value)
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }
}
