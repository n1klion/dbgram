import Foundation

/// Where `dbgram guide` finds `writing-schemas.md`: inside the app bundle, or in the repository's `docs`
/// folder when the binary runs from `.build` (`swift run`).
public enum GuideLocator {
    public static let fileName = "writing-schemas.md"

    /// - Parameters:
    ///   - executable: the running binary (symlinks resolved)
    ///   - currentDirectory: last resort, for a binary copied away from the repository
    public static func locate(executable: URL, currentDirectory: URL, fileManager fm: FileManager = .default) -> URL? {
        let exe = executable.resolvingSymlinksInPath()
        var candidates = [exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/\(fileName)")]
        var dir = exe.deletingLastPathComponent()
        for _ in 0..<6 {
            candidates.append(dir.appendingPathComponent("docs/\(fileName)"))
            dir = dir.deletingLastPathComponent()
        }
        candidates.append(currentDirectory.appendingPathComponent("docs/\(fileName)"))
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }
}
