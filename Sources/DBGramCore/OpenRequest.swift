import Foundation

/// What to show once a file is open: a diagram, a group, a table, or a relationship.
/// Travels from the command line to the running app as `dbgram://open?path=…&diagram=…&table=…&ref=…`.
public struct OpenRequest: Equatable {
    public var file: URL
    public var diagram: String?
    public var group: String?
    public var table: String?
    public var ref: String?

    public static let scheme = "dbgram"

    public init(file: URL, diagram: String? = nil, group: String? = nil, table: String? = nil, ref: String? = nil) {
        self.file = file
        self.diagram = diagram
        self.group = group
        self.table = table
        self.ref = ref
    }

    public var url: URL {
        var c = URLComponents()
        c.scheme = Self.scheme
        c.host = "open"
        c.queryItems = [URLQueryItem(name: "path", value: file.path)]
            + [("diagram", diagram), ("group", group), ("table", table), ("ref", ref)]
                .compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }
        return c.url!
    }

    public init?(url: URL) {
        guard url.scheme == Self.scheme, url.host == "open",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let path = items.first(where: { $0.name == "path" })?.value, !path.isEmpty else { return nil }
        let value = { (name: String) in items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        self.init(file: URL(fileURLWithPath: path), diagram: value("diagram"), group: value("group"),
                  table: value("table"), ref: value("ref"))
    }

    public var focusesSomething: Bool { diagram != nil || group != nil || table != nil || ref != nil }
}
