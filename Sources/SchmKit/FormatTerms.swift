// Port of the term printing in schematic-core `format.rs` (`terms`, `term`, `path`, `string`, ...).
// Lowering uses it for type text and raw values. The rest of the formatter is not ported yet.

private let indentUnit = "  "

extension String {
    /// Rust's `to_ascii_lowercase`: only A-Z change.
    func asciiLowercased() -> String {
        var bytes = Array(utf8)
        for i in bytes.indices where bytes[i] >= 0x41 && bytes[i] <= 0x5A { bytes[i] += 32 }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Rust's `str::split_whitespace`: splits on Unicode White_Space and drops empty parts.
    func splitWhitespace() -> [String] {
        var parts: [String] = []
        var cur = String.UnicodeScalarView()
        for u in unicodeScalars {
            if u.properties.isWhitespace {
                if !cur.isEmpty {
                    parts.append(String(cur))
                    cur = String.UnicodeScalarView()
                }
            } else {
                cur.append(u)
            }
        }
        if !cur.isEmpty { parts.append(String(cur)) }
        return parts
    }

    /// Byte-wise replacement (Swift `Character` rules would treat `\r\n` as one character).
    func replacingBytes(_ pairs: [(UInt8, String)]) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(utf8.count)
        outer: for b in utf8 {
            for (from, to) in pairs where from == b {
                out.append(contentsOf: to.utf8)
                continue outer
            }
            out.append(b)
        }
        return String(decoding: out, as: UTF8.self)
    }
}

/// Canonical text of a list of terms; also used by the model for type and raw value text.
func formatTerms(_ terms: [Term], _ level: Int) -> String {
    var out = ""
    for (i, t) in terms.enumerated() {
        let attach: Bool
        switch t.kind {
        case .colon, .arraySuffix: attach = true
        default: attach = false
        }
        if i > 0 && !attach { out.append(" ") }
        out.append(formatTerm(t, level))
    }
    return out
}

private func formatTerm(_ t: Term, _ level: Int) -> String {
    switch t.kind {
    case .path(let segs): formatPath(segs)
    case .call(let name, let args): "\(formatPath(name))(\(formatList(args, level)))"
    case .tuple(let items): "(\(formatList(items, level)))"
    case .str(let s): formatString(s, level)
    case .num(let n): n
    case .expr(let e): "`\(e)`"
    case .color(let c): c
    case .op(let op): op.asString
    case .colon: ":"
    case .arraySuffix: "[]"
    }
}

private func formatList(_ items: [[Term]], _ level: Int) -> String {
    items.map { formatTerms($0, level) }.joined(separator: ", ")
}

private func formatPath(_ segs: [Segment]) -> String {
    segs.map { s -> String in
        switch s.kind {
        case .name(let text, let quoted):
            if quoted || !isPlain(text) {
                return "\"" + text.replacingBytes([(0x5C, "\\\\"), (0x22, "\\\"")]) + "\""
            }
            return text
        case .star: return "*"
        case .columns(let cols): return "(" + cols.map(\.name).joined(separator: ", ") + ")"
        }
    }.joined(separator: ".")
}

private func isPlain(_ name: String) -> Bool {
    !name.isEmpty && name.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 | 0x20 >= 0x61 && $0 | 0x20 <= 0x7A) || $0 == 0x5F || $0 >= 0x80 }
}

/// A string literal: `'...'`, or `'''...'''` for multi-line text that survives dedenting.
func formatString(_ s: String, _ level: Int) -> String {
    if s.utf8.contains(0x0A) && tripleSafe(s) {
        var body = s.replacingBytes([(0x5C, "\\\\")])
        body = replacingTriple(body)
        let pad = String(repeating: indentUnit, count: level + 1)
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false).map {
            $0.isEmpty ? "" : pad + $0
        }
        return "'''\n" + lines.joined(separator: "\n") + "\n" + String(repeating: indentUnit, count: level) + "'''"
    }
    let escaped = s.replacingBytes([(0x5C, "\\\\"), (0x27, "\\'"), (0x0A, "\\n"), (0x09, "\\t")])
    return "'" + escaped + "'"
}

/// `'''` -> `\'''`.
private func replacingTriple(_ s: String) -> String {
    let b = Array(s.utf8)
    var out: [UInt8] = []
    var i = 0
    while i < b.count {
        if i + 2 < b.count && b[i] == 0x27 && b[i + 1] == 0x27 && b[i + 2] == 0x27 {
            out.append(contentsOf: [0x5C, 0x27, 0x27, 0x27])
            i += 3
        } else {
            out.append(b[i])
            i += 1
        }
    }
    return String(decoding: out, as: UTF8.self)
}

/// Multi-line text keeps its exact value in `'''` form only if dedenting won't change it.
private func tripleSafe(_ s: String) -> Bool {
    let bytes = s.utf8
    if bytes.first == 0x0A || bytes.last == 0x0A || bytes.contains(0x0D) || bytes.contains(0x09) { return false }
    // Minimum indentation of the non-blank lines; must be 0.
    for line in s.split(separator: "\n", omittingEmptySubsequences: false) {
        guard let first = line.unicodeScalars.first else { continue }
        if !first.properties.isWhitespace { return true }
    }
    return false
}
