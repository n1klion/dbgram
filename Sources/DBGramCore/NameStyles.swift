import Foundation
import SchmKit

/// The style of new field names chosen for each kind of database in Settings.
public enum NameStyles {
    private static func key(_ engine: Engine) -> String { "NameStyle.\(engine.rawValue)" }

    public static func style(_ engine: Engine, in defaults: UserDefaults = .standard) -> NameStyle {
        defaults.string(forKey: key(engine)).flatMap(NameStyle.init(rawValue:)) ?? .any
    }

    public static func save(_ style: NameStyle, _ engine: Engine, in defaults: UserDefaults = .standard) {
        if style == .any { defaults.removeObject(forKey: key(engine)) } else { defaults.set(style.rawValue, forKey: key(engine)) }
    }

    public static func all(in defaults: UserDefaults = .standard) -> [Engine: NameStyle] {
        Dictionary(uniqueKeysWithValues: [Engine.mongoDb, .postgres, .clickHouse].map { ($0, style($0, in: defaults)) })
    }

    /// Why a new field name can't be used in a database of `engine`, or nil.
    public static func problem(_ name: String, engine: Engine, in defaults: UserDefaults = .standard) -> String? {
        fieldNameProblem(name, engine: engine, style: style(engine, in: defaults))
    }
}
