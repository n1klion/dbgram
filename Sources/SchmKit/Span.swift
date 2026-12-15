// Port of schematic-core `span.rs`: byte spans, line/column lookup and diagnostics.

/// A byte range in the UTF-8 source text.
public struct Span: Hashable, Sendable, Codable, CustomStringConvertible {
    public var start: UInt32
    public var end: UInt32

    public init(start: UInt32, end: UInt32) {
        self.start = start
        self.end = end
    }

    public init(_ start: Int, _ end: Int) {
        self.start = UInt32(start)
        self.end = UInt32(end)
    }

    /// The smallest span covering both.
    public func to(_ other: Span) -> Span {
        Span(start: min(start, other.start), end: max(end, other.end))
    }

    public var range: Range<Int> { Int(start)..<Int(end) }

    public var description: String { "\(start)..\(end)" }

    /// The text this span covers in `src`.
    public func text(_ src: String) -> String {
        let bytes = Array(src.utf8)
        return text(bytes)
    }

    func text(_ bytes: [UInt8]) -> String {
        let r = max(0, min(range.lowerBound, bytes.count))..<max(0, min(range.upperBound, bytes.count))
        return String(decoding: bytes[r], as: UTF8.self)
    }
}

/// Converts byte offsets to 1-based line and column numbers (columns count characters).
public struct LineIndex: Sendable {
    private let starts: [UInt32]
    private let bytes: [UInt8]

    public init(_ src: String) {
        bytes = Array(src.utf8)
        var starts: [UInt32] = [0]
        for (i, b) in bytes.enumerated() where b == UInt8(ascii: "\n") {
            starts.append(UInt32(i + 1))
        }
        self.starts = starts
    }

    public func lineCol(_ offset: UInt32) -> (line: UInt32, col: UInt32) {
        // partition_point(|s| s <= offset) - 1
        var lo = 0, hi = starts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if starts[mid] <= offset { lo = mid + 1 } else { hi = mid }
        }
        let line = lo - 1
        let start = Int(starts[line])
        let end = min(Int(offset), bytes.count)
        // Count characters: every byte that is not a UTF-8 continuation byte starts one.
        var col = 0
        if start < end {
            for i in start..<end where bytes[i] & 0xC0 != 0x80 { col += 1 }
        }
        return (UInt32(line + 1), UInt32(col + 1))
    }
}

public enum Severity: String, Sendable, Codable {
    case error
    case warning
}

/// A problem found in the source. `line` and `col` are filled in when the schema is finished.
public struct Diagnostic: Hashable, Sendable, Codable, CustomStringConvertible {
    public var severity: Severity
    /// Stable machine-readable code, see spec/language.md §8.
    public var code: String
    public var message: String
    public var span: Span
    public var line: UInt32
    public var col: UInt32

    public init(severity: Severity, code: String, message: String, span: Span, line: UInt32 = 0, col: UInt32 = 0) {
        self.severity = severity
        self.code = code
        self.message = message
        self.span = span
        self.line = line
        self.col = col
    }

    public static func error(_ code: String, _ span: Span, _ message: String) -> Diagnostic {
        Diagnostic(severity: .error, code: code, message: message, span: span)
    }

    public static func warning(_ code: String, _ span: Span, _ message: String) -> Diagnostic {
        Diagnostic(severity: .warning, code: code, message: message, span: span)
    }

    /// `line:col: severity[code]: message`
    public var description: String { "\(line):\(col): \(severity.rawValue)[\(code)]: \(message)" }
}

/// Fills in line/column numbers and sorts by position (stable, like Rust's `sort_by_key`).
public func finishDiagnostics(_ src: String, _ diags: inout [Diagnostic]) {
    let index = LineIndex(src)
    for i in diags.indices {
        (diags[i].line, diags[i].col) = index.lineCol(diags[i].span.start)
    }
    diags = diags.enumerated()
        .sorted { a, b in
            (a.element.span.start, a.element.span.end, a.offset) < (b.element.span.start, b.element.span.end, b.offset)
        }
        .map(\.element)
}
