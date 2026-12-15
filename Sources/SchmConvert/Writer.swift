import Foundation
import SchmKit

/// One thing the converter could not carry over, or had to change.
public struct ConversionNote: Equatable, Sendable, CustomStringConvertible {
    public enum Severity: String, Sendable {
        /// Something was changed on purpose (renamed, simplified); nothing is lost.
        case note
        /// Something from the source is not in the result.
        case warning
        /// The result has an error that `dbgram check` reports too.
        case error
    }

    public var severity: Severity
    public var message: String

    public init(_ severity: Severity, _ message: String) {
        self.severity = severity
        self.message = message
    }

    public var description: String { "\(severity.rawValue): \(message)" }
}

/// What a converter produces.
public struct ConversionResult: Sendable {
    /// The `.schm` source.
    public var text: String
    public var report: [ConversionNote]
    /// Table positions of the source, as `[layout key: [table id: point]]` in DBGram 2.0's keys
    /// (`main`, `diagram:<name>`) and ids (`db.table`). Nil when the source had none.
    public var positions: [String: [String: CGPoint]]?
    /// The auto-layout style of the source (a `LayoutStyle` raw value), when it had one.
    public var style: String?

    public var hasErrors: Bool { report.contains { $0.severity == .error } }
}

// MARK: - text helpers

/// Collects the lines of the output.
struct Out {
    private(set) var lines: [String] = []
    var indent = 0

    mutating func line(_ text: String = "") {
        lines.append(text.isEmpty ? "" : String(repeating: "  ", count: indent) + text)
    }

    mutating func open(_ head: String, _ body: (inout Out) -> Void) {
        line(head + " {")
        indent += 1
        body(&self)
        indent -= 1
        while lines.last == "" { lines.removeLast() }
        line("}")
    }

    mutating func blank() {
        if let last = lines.last, !last.isEmpty { lines.append("") }
    }

    var text: String {
        var l = lines
        while l.last == "" { l.removeLast() }
        return l.joined(separator: "\n") + "\n"
    }
}

enum Schm {
    /// A name: bare when it is a plain identifier, else `"quoted"`.
    static func name(_ s: String) -> String {
        isBareIdentifier(s) ? s : quoted(s, "\"")
    }

    static func isBareIdentifier(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        var allDigits = true
        for u in s.utf8 {
            let digit = u >= 0x30 && u <= 0x39
            let alpha = (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || u == 0x5F
            guard digit || alpha || u >= 0x80 else { return false }
            if !digit { allDigits = false }
        }
        return !allDigits
    }

    /// Words that start a statement inside a table body; a column of that name is quoted.
    static let bodyWords: Set<String> = ["note", "indexes", "as", "ref"]

    static func columnName(_ s: String) -> String {
        bodyWords.contains(s.lowercased()) ? quoted(s, "\"") : name(s)
    }

    /// `'text'` with the escapes of the language.
    static func string(_ s: String) -> String { quoted(s, "'") }

    private static func quoted(_ s: String, _ q: Character) -> String {
        var out = String(q)
        for ch in s {
            switch ch {
            case "\\": out += "\\\\"
            case q: out += "\\\(q)"
            case "\n", "\r\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": break
            default: out.append(ch)
            }
        }
        out.append(q)
        return out
    }

    /// A note as a `note:` value. Long multi-line text becomes a `'''` block (when it survives a round trip).
    static func noteLines(_ text: String, key: String = "note") -> [String] {
        let t = text.replacingOccurrences(of: "\r\n", with: "\n")
        if t.contains("\n") {
            let body = t.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? "" : "  " + $0 }
            let candidate = ["\(key): '''"] + body + ["'''"]
            if !t.contains("'''"), !t.contains("\\"), unquote(("'''\n" + body.joined(separator: "\n") + "\n'''")) == t.trimmingCharacters(in: .newlines) {
                return candidate
            }
        }
        return ["\(key): \(string(t))"]
    }

    /// `#rgb`, `#rrggbb` or `#rrggbbaa`, or nil.
    static func color(_ s: String?) -> String? {
        guard let s, s.hasPrefix("#"), [4, 7, 9].contains(s.count),
              s.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
        return s.lowercased()
    }

    /// A database name made from free text.
    static func databaseName(_ s: String?) -> String {
        guard let s else { return "main" }
        var out = ""
        for ch in s {
            if ch.isLetter || ch.isNumber || ch == "_" { out.append(ch) }
            else if !out.hasSuffix("_") { out.append("_") }
        }
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if out.isEmpty { return "main" }
        return isBareIdentifier(out) ? out : "db_" + out
    }
}

/// Hands out unique names: `name`, then `name_2`, `name_3`, ...
struct Uniquer {
    private var taken: Set<String> = []

    /// The unique form of `name`, and whether it had to change.
    mutating func claim(_ name: String) -> (name: String, renamed: Bool) {
        if taken.insert(name).inserted { return (name, false) }
        var n = 2
        while !taken.insert("\(name)_\(n)").inserted { n += 1 }
        return ("\(name)_\(n)", true)
    }
}

/// Parses the result with SchmKit and adds its problems to the report.
func validate(_ text: String, into report: inout [ConversionNote]) {
    let schema = SchmKit.parse(text)
    for d in schema.diagnostics {
        let sev: ConversionNote.Severity = d.severity == .error ? .error : .warning
        report.append(ConversionNote(sev, "result line \(d.line): \(d.message) [\(d.code)]"))
    }
}
