import UIKit

// The same pixel reader as Tests/KeroseenTests/Helpers.swift.

/// Reads an image's pixels as sRGB RGBA8.
struct Pixels {
    let width: Int
    let height: Int
    let scale: CGFloat
    private let data: [UInt8]

    init(_ image: UIImage) {
        let cg = image.cgImage!
        width = cg.width
        height = cg.height
        scale = image.scale
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        bytes.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        }
        data = bytes
    }

    func rgb(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        let i = (y * width + x) * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
    }

    /// Pixels inside `rect` (points) matching `test`.
    func count(in rect: CGRect? = nil, _ test: (Int, Int, Int) -> Bool) -> Int {
        let r = rect.map { CGRect(x: $0.minX * scale, y: $0.minY * scale, width: $0.width * scale, height: $0.height * scale).integral }
            ?? CGRect(x: 0, y: 0, width: width, height: height)
        let x0 = max(0, Int(r.minX)), x1 = min(width, Int(r.maxX))
        let y0 = max(0, Int(r.minY)), y1 = min(height, Int(r.maxY))
        var n = 0
        for y in y0..<max(y0, y1) {
            for x in x0..<max(x0, x1) {
                let p = rgb(x, y)
                if test(p.r, p.g, p.b) { n += 1 }
            }
        }
        return n
    }

    func total(in rect: CGRect? = nil) -> Int { count(in: rect) { _, _, _ in true } }

    static func isMaskGrey(_ r: Int, _ g: Int, _ b: Int) -> Bool { abs(r - 142) <= 3 && abs(g - 142) <= 3 && abs(b - 147) <= 3 }
    /// The secret colour the tests draw private content in.
    static func isSecretRed(_ r: Int, _ g: Int, _ b: Int) -> Bool { r > 180 && g < 90 && b < 90 }
    static func isMarkerBlue(_ r: Int, _ g: Int, _ b: Int) -> Bool { b > 180 && r < 90 && g < 90 }
}
