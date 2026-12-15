import MachO
import XCTest
@testable import KeroseenDiagnostics

/// Return addresses to frames: each one's binary, by UUID, and the offset into it.
final class StackTests: XCTestCase {
    /// The binary's UUID as `dwarfdump --uuid` prints it, read here without the
    /// library's code.
    private func uuid(of header: UnsafePointer<mach_header>) -> String? {
        var command = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
        for _ in 0..<header.pointee.ncmds {
            let load = command.assumingMemoryBound(to: load_command.self).pointee
            if load.cmd == UInt32(LC_UUID) {
                return UUID(uuid: command.assumingMemoryBound(to: uuid_command.self).pointee.uuid).uuidString.lowercased()
            }
            command = command.advanced(by: Int(load.cmdsize))
        }
        return nil
    }

    /// Every loaded binary: its header's address, UUID and name.
    private func loaded() -> [(header: UInt, uuid: String, name: String)] {
        (0..<_dyld_image_count()).compactMap { i in
            guard let header = _dyld_get_image_header(i), let uuid = uuid(of: header), let name = _dyld_get_image_name(i) else { return nil }
            return (UInt(bitPattern: header), uuid, (String(cString: name) as NSString).lastPathComponent)
        }
    }

    func testEachFrameIsItsBinarysUUIDAndTheOffsetFromItsHeader() throws {
        let stack = Thread.callStackReturnAddresses.map(\.uintValue)
        let (frames, images) = Symbolizer().frames(stack)
        // Every address dladdr puts in a binary is a frame. (In the Simulator,
        // the outermost frames are in the Mac's dyld, which the app's process
        // doesn't list, so they're left out.)
        let placed = stack.filter { a in
            var info = Dl_info()
            return dladdr(UnsafeRawPointer(bitPattern: a - 1), &info) != 0
        }
        XCTAssertEqual(frames.compactMap { $0["address"] as? UInt64 }, placed.map(UInt64.init))
        XCTAssertGreaterThan(frames.count, 5)
        let addresses = placed
        let binaries = loaded()
        for (frame, address) in zip(frames, addresses) {
            let image = try XCTUnwrap(frame["image"] as? String)
            let offset = try XCTUnwrap(frame["offset"] as? UInt64)
            XCTAssertEqual(frame["address"] as? UInt64, UInt64(address))
            let binary = try XCTUnwrap(binaries.first { $0.uuid == image }, "a loaded binary's UUID")
            XCTAssertEqual(offset, UInt64(address) - UInt64(binary.header), "the offset from the binary's header")
            XCTAssertEqual(images[image], binary.name)
            XCTAssertEqual(Set(frame.keys), ["image", "offset", "address"])
        }
        XCTAssertEqual(Set(images.keys), Set(frames.compactMap { $0["image"] as? String }), "images names exactly the frames' binaries")
        let here = try XCTUnwrap(binaries.first { $0.name.hasPrefix("KeroseenDiagnosticsTests") }, "this test's own binary")
        XCTAssertEqual(frames.first?["image"] as? String, here.uuid, "the first frame is this test")
    }

    func testAnAddressInNoBinaryIsLeftOutAndSignatureBitsAreDropped() throws {
        let real = try XCTUnwrap(Thread.callStackReturnAddresses.first?.uintValue)
        let (frames, _) = Symbolizer().frames([0, 1, 16, real | (0xABCD << 48)])
        XCTAssertEqual(frames.count, 1, "addresses in no binary go")
        XCTAssertEqual(frames.first?["address"] as? UInt64, UInt64(real), "a pointer's signature bits aren't an address")
    }

    func testAtMost128FramesAnd64Binaries() throws {
        let real = try XCTUnwrap(Thread.callStackReturnAddresses.first?.uintValue)
        XCTAssertEqual(Symbolizer().frames(Array(repeating: real, count: 300)).frames.count, 128)
        // One address inside each of 100 different binaries: the frames stop at the 64th.
        let inside = loaded().prefix(100).map { $0.header + 16 }
        XCTAssertGreaterThan(inside.count, 64, "enough binaries are loaded to try")
        let (frames, images) = Symbolizer().frames(inside)
        XCTAssertEqual(images.count, 64)
        XCTAssertEqual(frames.count, 64)
    }

    func testTheAppsOwnBinariesAreThoseInItsBundle() {
        let mine = Symbolizer.appImages()
        XCTAssertFalse(mine.isEmpty)
        XCTAssertEqual(Set(mine).count, mine.count, "each once")
        let bundle = (Bundle.main.bundlePath as NSString).lastPathComponent
        for name in mine { XCTAssertFalse(name.isEmpty, bundle) }
        // A bundle no binary is in: the executable's name, so the list is never empty.
        XCTAssertEqual(Symbolizer.appImages(bundlePath: "/nowhere/Nothing.app"), [Bundle.main.executableURL?.lastPathComponent ?? "app"])
        // dyld and Bundle may disagree on /private.
        let first = loaded().first { $0.name == Bundle.main.executableURL?.lastPathComponent }
        if first != nil {
            let path = Bundle.main.bundlePath
            let other = path.hasPrefix("/private/") ? String(path.dropFirst(8)) : "/private" + path
            XCTAssertEqual(Symbolizer.appImages(bundlePath: other), mine)
        }
    }
}
