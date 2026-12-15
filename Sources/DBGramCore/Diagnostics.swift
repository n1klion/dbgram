import Foundation
import SchmKit

/// How diagnostics are shown in the panel, copied and printed by the CLI.
public enum DiagnosticFormat {
    /// `3:5 error[unresolved] message`
    public static func line(_ d: Diagnostic) -> String {
        "\(d.line):\(d.col) \(d.severity.rawValue)[\(d.code)] \(d.message)"
    }

    /// `path:3:5`, what a click on a diagnostic copies (editors and terminals jump to it).
    public static func location(_ d: Diagnostic, path: String) -> String {
        "\(path):\(d.line):\(d.col)"
    }

    /// `path:3:5: error[unresolved]: message`, one line of `dbgram check`.
    public static func cli(_ d: Diagnostic, path: String) -> String {
        "\(path):\(d.line):\(d.col): \(d.severity.rawValue)[\(d.code)]: \(d.message)"
    }

    /// `2 errors, 1 warning`; empty when there is nothing to report.
    public static func summary(_ diagnostics: [Diagnostic]) -> String {
        let e = diagnostics.filter { $0.severity == .error }.count
        let w = diagnostics.count - e
        func n(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }
        return [e > 0 ? n(e, "error") : nil, w > 0 ? n(w, "warning") : nil].compactMap { $0 }.joined(separator: ", ")
    }
}
