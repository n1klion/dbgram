import Foundation

/// Writes edits made on the diagram back to the `.schm` file.
public enum SchemaFile {
    public enum WriteError: Error, Equatable {
        /// The file no longer has the text the edit was made on.
        case changedOnDisk
        case readOnly
    }

    private static let byteOrderMark = Foundation.Data([0xEF, 0xBB, 0xBF])

    /// Replaces the content of a file that still reads `old`. The write is atomic, so editors and agents watching
    /// the file never see half of it.
    public static func replace(_ old: String, with new: String, at url: URL) throws {
        // An atomic write to a symlink would replace the link itself.
        let target = url.resolvingSymlinksInPath()
        let current = try Foundation.Data(contentsOf: target)
        var content = Foundation.Data(new.utf8)
        if current != Foundation.Data(old.utf8) {
            guard current == byteOrderMark + Foundation.Data(old.utf8) else { throw WriteError.changedOnDisk }
            content = byteOrderMark + content
        }
        guard FileManager.default.isWritableFile(atPath: target.path) else { throw WriteError.readOnly }
        try content.write(to: target, options: .atomic)
    }
}
