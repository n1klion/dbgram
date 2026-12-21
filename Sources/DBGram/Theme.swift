import AppKit
import DBGramCore
import SchmKit

struct Theme: Equatable {
    var isDark: Bool
    var background: NSColor
    var tableBody: NSColor
    var tableBorder: NSColor
    var text: NSColor
    var secondaryText: NSColor
    var divider: NSColor
    var edge: NSColor
    /// Relationships between databases.
    var crossEdge: NSColor
    /// Data flow of views: `from` -> view -> `to`.
    var lineage: NSColor
    /// Columns whose type is an enum.
    var enumType: NSColor
    var accent: NSColor
    var pk: NSColor
    var fk: NSColor
    /// Fields that hold an embedded document.
    var embedded: NSColor
    /// The `[]` of an array.
    var array: NSColor
    /// The required-field marker (MongoDB).
    var required: NSColor
    var shadowOpacity: Float

    static let light = Theme(
        isDark: false,
        background: NSColor(hex: "#F4F5F7")!,
        tableBody: .white,
        tableBorder: NSColor(hex: "#DDE1E6")!,
        text: NSColor(hex: "#1D2129")!,
        secondaryText: NSColor(hex: "#7A828E")!,
        divider: NSColor(hex: "#EEF0F3")!,
        edge: NSColor(hex: "#A3ABB7")!,
        crossEdge: NSColor(hex: "#D9480F")!,
        lineage: NSColor(hex: "#7C3AED")!,
        enumType: NSColor(hex: "#C2255C")!,
        accent: NSColor(hex: "#2F6FEB")!,
        pk: NSColor(hex: "#D99A0B")!,
        fk: NSColor(hex: "#5B8DEF")!,
        embedded: NSColor(hex: "#0E8F7E")!,
        array: NSColor(hex: "#2F6FEB")!,
        required: NSColor(hex: "#D9480F")!,
        shadowOpacity: 0.10)

    static let dark = Theme(
        isDark: true,
        background: NSColor(hex: "#15171C")!,
        tableBody: NSColor(hex: "#1F2229")!,
        tableBorder: NSColor(hex: "#30343D")!,
        text: NSColor(hex: "#E7E9EE")!,
        secondaryText: NSColor(hex: "#8A92A0")!,
        divider: NSColor(hex: "#292D35")!,
        edge: NSColor(hex: "#58606E")!,
        crossEdge: NSColor(hex: "#FF922B")!,
        lineage: NSColor(hex: "#B197FC")!,
        enumType: NSColor(hex: "#F783AC")!,
        accent: NSColor(hex: "#5B9BFF")!,
        pk: NSColor(hex: "#F2B84B")!,
        fk: NSColor(hex: "#7EA6F5")!,
        embedded: NSColor(hex: "#3CC8B4")!,
        array: NSColor(hex: "#5B9BFF")!,
        required: NSColor(hex: "#FF8A5C")!,
        shadowOpacity: 0.45)

    /// Dash pattern of relationships between databases.
    static let crossDatabaseDash: [CGFloat] = [7, 5]

    /// Dotted lines of data lineage (round caps make the dots).
    static let lineageDash: [CGFloat] = [0.5, 6]

    /// Dash pattern of embedding lines and embed borders.
    static let embedDash: [CGFloat] = [5, 4]

    /// The collection's color made readable as a line, border or label on this theme's background.
    func embedAccent(_ header: NSColor) -> NSColor {
        header.blended(withFraction: isDark ? 0.35 : 0.2, of: isDark ? .white : .black) ?? header
    }

    /// Fill of an embed: the body color with a light wash of the collection's color.
    func embedFill(_ header: NSColor) -> NSColor {
        tableBody.blended(withFraction: isDark ? 0.30 : 0.18, of: header) ?? header
    }

    /// Own color of the relationship, else the embed's accent for an embedding, else the cross-database color,
    /// else the plain line color. `embedHeader` is the header color of the embedded document, for embedding lines.
    func edgeColor(for ref: DiagramRef, embedHeader: NSColor?) -> NSColor {
        if ref.kind == .embedding, ref.color == nil, let embedHeader { return embedAccent(embedHeader) }
        return edgeColor(for: ref)
    }

    /// Own color of the relationship, else the cross-database color, else the plain line color.
    func edgeColor(for ref: DiagramRef) -> NSColor {
        ref.color.flatMap(NSColor.init(hex:)) ?? (ref.kind == .lineage ? lineage : ref.crossDatabase ? crossEdge : edge)
    }

    static func current(_ appearance: NSAppearance) -> Theme {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
    }
}

enum Metrics {
    static let headerHeight: CGFloat = 36
    static let rowHeight: CGFloat = 26
    static let padding: CGFloat = 12
    static let iconColumn: CGFloat = 20
    /// How far the fields of an embedded document are moved to the right.
    static let indent: CGFloat = 16
    static let minWidth: CGFloat = 190
    static let maxWidth: CGFloat = 460
    static let cornerRadius: CGFloat = 10

    static let headerFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
    static let schemaFont = NSFont.systemFont(ofSize: 13.5, weight: .regular)
    static let columnFont = NSFont.systemFont(ofSize: 12.5, weight: .regular)
    static let pkColumnFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    static let typeFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
    static let subtitleFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
    static let badgeFont = NSFont.systemFont(ofSize: 10, weight: .bold)
    static let groupFont = NSFont.systemFont(ofSize: 15, weight: .bold)
}

/// Header colors when the schema doesn't specify one: pleasant, distinguishable, readable with white text.
enum Palette {
    static let colors = ["#3E63DD", "#0E9F8E", "#D6409F", "#E5484D", "#8E4EC6", "#F76B15", "#12A594", "#5B5BD6", "#AB4ABA", "#0090FF"]
        .compactMap { NSColor(hex: $0) }
    static let neutral = NSColor(hex: "#5E6B7D")!

    static func color(_ i: Int) -> NSColor { colors[i % colors.count] }

    /// Header color of a table that has no `color` and is in no group: one hue per engine.
    static func engine(_ engine: Engine) -> NSColor {
        switch engine {
        case .postgres: NSColor(hex: "#3E63DD")!
        case .mongoDb: NSColor(hex: "#12805C")!
        case .clickHouse: NSColor(hex: "#B86E00")!
        }
    }
}

extension NSColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        let hasAlpha = s.count == 8
        let r = CGFloat((v >> (hasAlpha ? 24 : 16)) & 0xFF) / 255
        let g = CGFloat((v >> (hasAlpha ? 16 : 8)) & 0xFF) / 255
        let b = CGFloat((v >> (hasAlpha ? 8 : 0)) & 0xFF) / 255
        let a = hasAlpha ? CGFloat(v & 0xFF) / 255 : 1
        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }

    var luminance: CGFloat {
        guard let c = usingColorSpace(.sRGB) else { return 0.5 }
        return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
    }
}

/// Resolved, render-ready view of a diagram: colors per table and group.
struct SceneStyle {
    var headerColors: [String: NSColor] = [:]
    var groupColors: [String: NSColor] = [:]
    /// The first group a table is in (a table may be in several).
    var groupOf: [String: String] = [:]
    var groupsOf: [String: [String]] = [:]

    init(model: DiagramModel) {
        for (i, g) in model.groups.enumerated() {
            groupColors[g.name] = g.color.flatMap(NSColor.init(hex:)) ?? Palette.color(i)
            for t in g.tableIDs {
                if groupOf[t] == nil { groupOf[t] = g.name }
                groupsOf[t, default: []].append(g.name)
            }
        }
        for t in model.tables where t.kind != .embed {
            headerColors[t.id] = t.color.flatMap(NSColor.init(hex:))
                ?? groupOf[t.id].flatMap { groupColors[$0] }
                ?? Palette.engine(model.database(of: t)?.engine ?? .postgres)
        }
        // An embed has its own `color`, else the color of the collection it lives in (the first one that holds
        // it, for a named embed used by several), else its group's, else a neutral grey.
        for t in model.tables where t.kind == .embed {
            headerColors[t.id] = t.color.flatMap(NSColor.init(hex:))
                ?? model.ownerCollection(of: t.id).map { Self.color(ofCollection: $0, model: model, known: headerColors) }
                ?? groupOf[t.id].flatMap { groupColors[$0] }
                ?? Palette.neutral
        }
    }

    /// Header color of a collection, also when the diagram doesn't show it.
    private static func color(ofCollection id: String, model: DiagramModel, known: [String: NSColor]) -> NSColor {
        if let c = known[id] { return c }
        guard let t = model.file.table(id) else { return Palette.neutral }
        return t.color.flatMap(NSColor.init(hex:)) ?? Palette.engine(model.database(of: t)?.engine ?? .postgres)
    }
}
