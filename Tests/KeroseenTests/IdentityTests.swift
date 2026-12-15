import XCTest
@testable import Keroseen

/// The reporter's on-device id (`guest_token`): a file in the SDK's folder,
/// made once, never replaced because it can't be read.
final class IdentityTests: XCTestCase {
    private var paths: SDKPaths!
    private var file: URL { URL(fileURLWithPath: paths.guestToken) }

    override func setUpWithError() throws {
        paths = SDKPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("keroseen-id-\(UUID().uuidString)", isDirectory: true))
        try paths.prepare()
    }

    override func tearDown() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.guestToken)
        try? FileManager.default.removeItem(at: paths.root)
    }

    func testTheIdIsARandomUUIDMadeOnceInTheSDKsFolderWhichBackupsLeaveOut() throws {
        XCTAssertEqual(file.deletingLastPathComponent().standardizedFileURL.path, paths.root.standardizedFileURL.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.guestToken), "made when it's asked for, not with the folder")
        let first = try XCTUnwrap(GuestToken.get(paths.guestToken))
        XCTAssertNotNil(UUID(uuidString: first))
        XCTAssertEqual(first, first.lowercased())
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), first)
        XCTAssertEqual(GuestToken.get(paths.guestToken), first)
        XCTAssertEqual(try paths.root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        // The folder goes with the app; the next install makes another id.
        try FileManager.default.removeItem(at: paths.root)
        try paths.prepare()
        let next = try XCTUnwrap(GuestToken.get(paths.guestToken))
        XCTAssertNotEqual(next, first)
    }

    /// Before the first unlock the file is there and can't be opened (on a
    /// Simulator, which has no data protection, taking away permission to
    /// read it stands in). The folder is writable, so a replacement would land.
    func testAnIdThatCantBeReadYetIsNeverReplaced() throws {
        let first = try XCTUnwrap(GuestToken.get(paths.guestToken))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: paths.guestToken)
        XCTAssertThrowsError(try Data(contentsOf: file))
        XCTAssertNil(GuestToken.get(paths.guestToken), "the report goes without one")
        XCTAssertNil(GuestToken.get(paths.guestToken))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.guestToken)
        XCTAssertEqual(GuestToken.get(paths.guestToken), first)
    }

    func testNoIdWhenItCantBeKept() throws {
        try FileManager.default.removeItem(at: paths.root)
        XCTAssertNil(GuestToken.get(paths.guestToken), "an id that isn't kept would be another one each report")
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.root.path))
    }

    func testAFileThatIsntAnIdIsMadeAgain() throws {
        for damaged in [Data(), Data("not an id".utf8), Data([0xFF, 0xFE, 0x00, 0x80])] {
            try damaged.write(to: file)
            let made = try XCTUnwrap(GuestToken.get(paths.guestToken))
            XCTAssertNotNil(UUID(uuidString: made))
            XCTAssertEqual(GuestToken.get(paths.guestToken), made)
        }
    }

    func testReportsMadeAtOnceGetTheSameId() {
        let path = paths.guestToken
        let seen = LockedValue([String?]())
        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            let token = GuestToken.get(path)
            seen.update { $0.append(token) }
        }
        XCTAssertEqual(seen.get().count, 32)
        XCTAssertEqual(Set(seen.get()).count, 1)
        XCTAssertNotNil(seen.get().first ?? nil)
    }
}
