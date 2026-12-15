import CoreGraphics

/// The test's reading of SVG path data, to check `ButtonArt`'s drawing steps
/// against the widget's icons: M L H V C S Z, absolute and
/// relative, with repeated arguments, read byte by byte. No exponents: the
/// icons don't use them. A malformed path stops where it breaks.
enum SVGPath {
    static func parse(_ d: String) -> CGPath {
        let s = Array(d.utf8)
        let path = CGMutablePath()
        var i = 0
        var command: UInt8 = 0x4D // M
        var current = CGPoint.zero, start = CGPoint.zero
        var lastControl: CGPoint?

        func skipSeparators() { while i < s.count, s[i] == 0x20 || s[i] == 0x2C { i += 1 } }
        /// The number at `i` ("-1.5", ".5", "2"; "1.5.5" is 1.5 then .5), or nil.
        func number() -> CGFloat? {
            skipSeparators()
            var j = i, value: CGFloat = 0, scale: CGFloat = 0, digits = 0
            let negative = j < s.count && s[j] == 0x2D
            if negative { j += 1 }
            while j < s.count {
                if s[j] >= 0x30, s[j] <= 0x39 {
                    value = value * 10 + CGFloat(s[j] - 0x30)
                    digits += 1
                    if scale > 0 { scale *= 10 }
                } else if s[j] == 0x2E, scale == 0 {
                    scale = 1
                } else {
                    break
                }
                j += 1
            }
            guard digits > 0 else { return nil }
            i = j
            let v = scale > 1 ? value / scale : value
            return negative ? -v : v
        }

        while true {
            skipSeparators()
            guard i < s.count else { break }
            let c = s[i]
            if (c | 0x20) >= 0x61, (c | 0x20) <= 0x7A { // a letter
                guard "MmLlHhVvCcSsZz".utf8.contains(c) else { break }
                command = c
                i += 1
                if c | 0x20 == 0x7A { // z
                    path.closeSubpath()
                    current = start
                    lastControl = nil
                    continue
                }
            }
            let kind = command & 0xDF // upper case
            let count = kind == 0x4D || kind == 0x4C ? 2 : kind == 0x48 || kind == 0x56 ? 1 : kind == 0x43 ? 6 : kind == 0x53 ? 4 : 0
            guard count > 0 else { break }
            var n: [CGFloat] = []
            for _ in 0..<count {
                guard let v = number() else { return path }
                n.append(v)
            }
            let relative = command >= 0x61
            let origin = current
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                relative ? CGPoint(x: origin.x + x, y: origin.y + y) : CGPoint(x: x, y: y)
            }
            switch kind {
            case 0x4D: // M; more pairs after a move are lines
                current = point(n[0], n[1])
                start = current
                path.move(to: current)
                command = relative ? 0x6C : 0x4C
                lastControl = nil
            case 0x4C: // L
                current = point(n[0], n[1])
                path.addLine(to: current)
                lastControl = nil
            case 0x48: // H
                current = CGPoint(x: relative ? origin.x + n[0] : n[0], y: origin.y)
                path.addLine(to: current)
                lastControl = nil
            case 0x56: // V
                current = CGPoint(x: origin.x, y: relative ? origin.y + n[0] : n[0])
                path.addLine(to: current)
                lastControl = nil
            case 0x43: // C
                let c2 = point(n[2], n[3])
                current = point(n[4], n[5])
                path.addCurve(to: current, control1: point(n[0], n[1]), control2: c2)
                lastControl = c2
            default: // S: the first control point mirrors the last curve's second
                let c1 = lastControl.map { CGPoint(x: 2 * origin.x - $0.x, y: 2 * origin.y - $0.y) } ?? origin
                let c2 = point(n[0], n[1])
                current = point(n[2], n[3])
                path.addCurve(to: current, control1: c1, control2: c2)
                lastControl = c2
            }
        }
        return path
    }
}
