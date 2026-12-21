import Foundation
import XCTest

@testable import DBGramCore

final class SchemaFileTests: XCTestCase {
    private var dir: URL!
    private var file: URL { dir.appendingPathComponent("a.schm") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("dbgram-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: dir)
    }

    func testReplacesTheContent() throws {
        try Data("old\r\nтекст".utf8).write(to: file)
        try SchemaFile.replace("old\r\nтекст", with: "new\r\nтекст", at: file)
        XCTAssertEqual(try Data(contentsOf: file), Data("new\r\nтекст".utf8))
    }

    func testRefusesWhenTheFileChangedOnDisk() throws {
        try Data("someone else's".utf8).write(to: file)
        XCTAssertThrowsError(try SchemaFile.replace("old", with: "new", at: file)) { XCTAssertEqual($0 as? SchemaFile.WriteError, .changedOnDisk) }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "someone else's")
    }

    func testRefusesWhenTheFileIsGoneOrReadOnly() throws {
        XCTAssertThrowsError(try SchemaFile.replace("old", with: "new", at: file))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try Data("old".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        XCTAssertThrowsError(try SchemaFile.replace("old", with: "new", at: file))
        XCTAssertEqual(try Data(contentsOf: file), Data("old".utf8))
    }

    func testKeepsPermissionsAndSymlinks() throws {
        try Data("old".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        let link = dir.appendingPathComponent("link.schm")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        try SchemaFile.replace("old", with: "new", at: link)
        XCTAssertEqual(try Data(contentsOf: file), Data("new".utf8))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o640)
        XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: link.path))
    }

    /// The app reads files with `String(contentsOf:)`; what it read must compare equal to the file.
    func testAcceptsTheTextTheAppReadWithAByteOrderMark() throws {
        try Data([0xEF, 0xBB, 0xBF] + "old".utf8).write(to: file)
        try SchemaFile.replace("old", with: "new", at: file)
        XCTAssertEqual(try Data(contentsOf: file), Data([0xEF, 0xBB, 0xBF] + "new".utf8))
        let read = try String(contentsOf: file, encoding: .utf8)
        XCTAssertNoThrow(try SchemaFile.replace(read, with: read, at: file))
    }
}
