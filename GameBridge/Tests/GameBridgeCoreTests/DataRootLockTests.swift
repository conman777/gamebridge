import XCTest
@testable import GameBridgeCore

final class DataRootLockTests: XCTestCase {
    func testAliasCannotAcquireSecondWriterAndLockReleasesOnClose() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("data-lock-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("data")
        let alias = directory.appendingPathComponent("alias")
        var owner: DataRootLock? = try DataRootLock(root: root)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        XCTAssertThrowsError(try DataRootLock(root: alias)) {
            XCTAssertTrue($0.localizedDescription.contains("Another GameBridge instance"))
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: XCTUnwrap(owner).root.path).isEmpty)
        let realPath = try XCTUnwrap(owner).root.path
        owner = nil
        XCTAssertEqual(try DataRootLock(root: alias).root.path, realPath)
    }
}
