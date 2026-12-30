import XCTest
@testable import iLoaderIOSCore

final class GuestDataFolderTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testRemovesOnlyTheLinkAndKeepsItsTarget() throws {
        let target = root.appendingPathComponent("destino")
        let data = root.appendingPathComponent("datos")
        for dir in [target, data] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let kept = target.appendingPathComponent("a.txt")
        try Data("a".utf8).write(to: kept)
        try FileManager.default.createSymbolicLink(at: data.appendingPathComponent("tmp"), withDestinationURL: target)

        try GuestDataFolder.removeTemporaryLink(in: data)

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: data.path), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
    }

    func testRemovesLinkWhoseTargetIsGone() throws {
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("tmp").path, withDestinationPath: "/no/existe"
        )
        try GuestDataFolder.removeTemporaryLink(in: root)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    func testKeepsRealFolderAndToleratesAbsence() throws {
        try GuestDataFolder.removeTemporaryLink(in: root)
        let file = root.appendingPathComponent("tmp/b.txt")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("b".utf8).write(to: file)
        try GuestDataFolder.removeTemporaryLink(in: root)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }
}
