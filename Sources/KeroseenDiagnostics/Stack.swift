import Foundation
import MachO

/// Turns a handled error's return addresses into frames: each address's
/// binary (`dladdr`), that binary's UUID (its `LC_UUID`) and the offset into
/// it from its Mach-O header, which is where its `__TEXT` segment starts: the
/// offset keroseen's symbol maps are keyed by. No symbol names are read on
/// the device; keroseen names the frames from the app's dSYMs.
///
/// Only on the library's queue (`uuids` isn't locked).
final class Symbolizer {
    /// Each binary's UUID by its header's address, once read.
    private var uuids: [(header: UInt, uuid: String)] = []

    /// The frames for `addresses`, innermost first, at most
    /// `DiagnosticLimits.frames`, naming at most `DiagnosticLimits.images`
    /// binaries. An address in no binary (or a binary without a UUID) is left
    /// out; so is every frame after the image limit.
    func frames(_ addresses: [UInt]) -> (frames: [[String: Any]], images: [String: String]) {
        var frames: [[String: Any]] = []
        var images: [String: String] = [:]
        for raw in addresses {
            if frames.count == DiagnosticLimits.frames { break }
            // The bits a pointer can have on iOS: anything above is a signature.
            let address = raw & 0x0000_7FFF_FFFF_FFFF
            var info = Dl_info()
            // A return address: the call is the instruction before it, which is
            // in the right binary even if the call was the binary's last.
            guard address > 0, let pointer = UnsafeRawPointer(bitPattern: address - 1), dladdr(pointer, &info) != 0,
                  let base = info.dli_fbase, let path = info.dli_fname else { continue }
            let header = UInt(bitPattern: base)
            guard address >= header, let uuid = uuid(header: header) else { continue }
            if images[uuid] == nil {
                if images.count == DiagnosticLimits.images { break }
                images[uuid] = (String(cString: path) as NSString).lastPathComponent.cut(DiagnosticLimits.name)
            }
            frames.append(Wire.frame(image: uuid, offset: UInt64(address - header), address: UInt64(address)))
        }
        return (frames, images)
    }

    private func uuid(header address: UInt) -> String? {
        if let known = uuids.first(where: { $0.header == address }) { return known.uuid }
        guard let header = UnsafeRawPointer(bitPattern: address),
              header.loadUnaligned(as: mach_header_64.self).magic == MH_MAGIC_64 else { return nil }
        var command = header + MemoryLayout<mach_header_64>.size
        for _ in 0..<header.loadUnaligned(as: mach_header_64.self).ncmds {
            let load = command.loadUnaligned(as: load_command.self)
            if load.cmd == UInt32(LC_UUID) {
                let uuid = UUID(uuid: command.loadUnaligned(as: uuid_command.self).uuid).uuidString.lowercased()
                uuids.append((address, uuid))
                return uuid
            }
            command += Int(load.cmdsize)
        }
        return nil
    }

    /// The names of the binaries loaded from the app's bundle (the app, its
    /// frameworks, a debug build's `.debug.dylib`), at most
    /// `DiagnosticLimits.images`: the frames keroseen groups by. Never empty.
    static func appImages(bundlePath: String = Bundle.main.bundlePath) -> [String] {
        // dyld and Bundle may disagree on /private/var against /var.
        func plain(_ path: String) -> String { path.hasPrefix("/private/") ? String(path.dropFirst(8)) : path }
        let inside = plain(bundlePath) + "/"
        var names: [String] = []
        for i in 0..<_dyld_image_count() where names.count < DiagnosticLimits.images {
            guard let path = _dyld_get_image_name(i).map({ plain(String(cString: $0)) }), path.hasPrefix(inside) else { continue }
            let name = (path as NSString).lastPathComponent.cut(DiagnosticLimits.name)
            if !name.isEmpty, !names.contains(name) { names.append(name) }
        }
        return names.isEmpty ? [(Bundle.main.executableURL?.lastPathComponent ?? "app").cut(DiagnosticLimits.name)] : names
    }
}
