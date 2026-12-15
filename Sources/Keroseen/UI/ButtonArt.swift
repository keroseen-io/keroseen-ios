import UIKit

/// `#rgb`, `#rgba`, `#rrggbb` or `#rrggbbaa`, as 0–1 components. Byte by
/// byte: `String` and `Character` APIs cost the SDK far more binary.
enum HexColor {
    static func parse(_ string: String) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)? {
        var bytes = Array(string.utf8)[...]
        while bytes.last == 0x20 { bytes.removeLast() }
        while bytes.first == 0x20 { bytes.removeFirst() }
        guard bytes.first == 0x23 else { return nil } // #
        var nibbles: [UInt32] = []
        for byte in bytes.dropFirst() {
            switch byte {
            case 0x30...0x39: nibbles.append(UInt32(byte - 0x30))
            case 0x41...0x46: nibbles.append(UInt32(byte - 0x37))
            case 0x61...0x66: nibbles.append(UInt32(byte - 0x57))
            default: return nil
            }
        }
        let n = nibbles.count
        guard n == 3 || n == 4 || n == 6 || n == 8 else { return nil }
        func channel(_ i: Int) -> CGFloat {
            CGFloat(n <= 4 ? nibbles[i] * 17 : nibbles[2 * i] * 16 + nibbles[2 * i + 1]) / 255
        }
        return (channel(0), channel(1), channel(2), n == 4 || n == 8 ? channel(3) : 1)
    }

    static func color(_ string: String) -> UIColor? {
        parse(string).map { UIColor(red: $0.r, green: $0.g, blue: $0.b, alpha: $0.a) }
    }
}

/// The widget's rule for a readable foreground on a brand colour
/// (widget/src/utils/contrast.ts, WCAG 1.4.11): white, or near-black when
/// white falls short and near-black reads better.
enum Contrast {
    /// `#111827`.
    static let darkForeground = UIColor(red: 17 / 255, green: 24 / 255, blue: 39 / 255, alpha: 1)
    private static let darkLuminance: CGFloat = 0.0092

    /// WCAG relative luminance, alpha ignored.
    static func luminance(_ hex: String) -> CGFloat? {
        HexColor.parse(hex).map { luminance($0.r, $0.g, $0.b) }
    }

    /// From sRGB components, 0–1 (an extended-range colour is clamped).
    static func luminance(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGFloat {
        func channel(_ v: CGFloat) -> CGFloat {
            let v = min(max(v, 0), 1)
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }

    static func ratio(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (max(a, b) + 0.05) / (min(a, b) + 0.05) }

    static func needsDarkForeground(_ hex: String, minimum: CGFloat) -> Bool {
        guard let l = luminance(hex) else { return false }
        let white = ratio(1, l)
        return white < minimum && ratio(l, darkLuminance) > white
    }
}

/// The keroseen mark's blocks, bottom up, in its 33.95 × 47.17 box (the
/// dashboard's LOGO_BLOCKS).
enum LogoMark {
    enum Tone { case base, blue, red, yellow }

    static let size = CGSize(width: 33.9493, height: 47.1715)
    static let blocks: [(rect: CGRect, tone: Tone)] = [
        (CGRect(x: 11.4609, y: 35.886, width: 11.2814, height: 11.2855), .base),
        (CGRect(x: 0, y: 24.6899, width: 11.2813, height: 11.2855), .blue),
        (CGRect(x: 22.6679, y: 24.69, width: 11.2813, height: 11.2855), .blue),
        (CGRect(x: 11.2812, y: 13.3152, width: 11.2813, height: 11.2855), .red),
        (CGRect(x: 5.64062, y: 7.59204, width: 5.58688, height: 5.58896), .yellow),
        (CGRect(x: 22.7402, y: 7.59204, width: 5.5869, height: 5.58896), .yellow),
        (CGRect(x: 19.4492, y: 4.29907, width: 3.2918, height: 3.29302), .yellow),
        (CGRect(x: 11.2287, y: 0, width: 3.2918, height: 3.29302), .yellow),
    ]

    /// The brand colours; `base` is white on the button, the text colour elsewhere.
    static func color(_ tone: Tone) -> UIColor {
        switch tone {
        case .base: return .white
        case .blue: return UIColor(red: 0.2, green: 0.478, blue: 1, alpha: 1)
        case .red: return UIColor(red: 1, green: 0.278, blue: 0.133, alpha: 1)
        case .yellow: return UIColor(red: 1, green: 0.812, blue: 0.2, alpha: 1)
        }
    }
}

/// The floating button as Settings › Branding sets it: the widget's colour,
/// size and icons, drawn natively.
enum ButtonArt {
    /// The widget's icons (widget/src/components/FAB.tsx, 24 × 24) as drawing
    /// steps: 0 move, 1 line, 2 curve, 3 close, each followed by its points
    /// in hundredths. Data, not a path parser, to keep the SDK small;
    /// `ButtonStyleTests` checks each against the widget's SVG path.
    static func path(_ icon: AppButtonStyle.Icon) -> CGPath {
        let s: [Int16]
        switch icon {
        case .pin: s = pinSteps
        case .chat: s = chatSteps
        case .star: s = starSteps
        default: s = bugSteps
        }
        let path = CGMutablePath()
        var i = 0
        func point(_ k: Int) -> CGPoint { CGPoint(x: CGFloat(s[i + k]) / 100, y: CGFloat(s[i + k + 1]) / 100) }
        while i < s.count {
            switch s[i] {
            case 0: path.move(to: point(1)); i += 3
            case 1: path.addLine(to: point(1)); i += 3
            case 2: path.addCurve(to: point(5), control1: point(1), control2: point(3)); i += 7
            default: path.closeSubpath(); i += 1
            }
        }
        return path
    }

    private static let bugSteps: [Int16] = [
        0, 2000, 800, 1, 1719, 800, 2, 1674, 722, 1612, 655, 1537, 604, 1, 1700, 441, 1, 1559, 300, 1, 1342,
        517, 2, 1296, 506, 1249, 500, 1200, 500, 2, 1151, 500, 1104, 506, 1059, 517, 1, 841, 300, 1, 700, 441,
        1, 862, 604, 2, 788, 655, 726, 722, 681, 800, 1, 400, 800, 1, 400, 1000, 1, 609, 1000, 2, 604, 1033,
        600, 1066, 600, 1100, 1, 600, 1200, 1, 400, 1200, 1, 400, 1400, 1, 600, 1400, 1, 600, 1500, 2, 600,
        1534, 604, 1567, 609, 1600, 1, 400, 1600, 1, 400, 1800, 1, 681, 1800, 2, 785, 1979, 978, 2100, 1200,
        2100, 2, 1422, 2100, 1615, 1979, 1719, 1800, 1, 2000, 1800, 1, 2000, 1600, 1, 1791, 1600, 2, 1796,
        1567, 1800, 1534, 1800, 1500, 1, 1800, 1400, 1, 2000, 1400, 1, 2000, 1200, 1, 1800, 1200, 1, 1800,
        1100, 2, 1800, 1066, 1796, 1033, 1791, 1000, 1, 2000, 1000, 1, 2000, 800, 3, 0, 1400, 1600, 1, 1000,
        1600, 1, 1000, 1400, 1, 1400, 1400, 1, 1400, 1600, 3, 0, 1400, 1200, 1, 1000, 1200, 1, 1000, 1000, 1,
        1400, 1000, 1, 1400, 1200, 3,
    ]
    private static let pinSteps: [Int16] = [
        0, 1200, 200, 2, 813, 200, 500, 513, 500, 900, 2, 500, 1425, 1200, 2200, 1200, 2200, 2, 1200, 2200,
        1900, 1425, 1900, 900, 2, 1900, 513, 1587, 200, 1200, 200, 3, 0, 1200, 1150, 2, 1062, 1150, 950, 1038,
        950, 900, 2, 950, 762, 1062, 650, 1200, 650, 2, 1338, 650, 1450, 762, 1450, 900, 2, 1450, 1038, 1338,
        1150, 1200, 1150, 3,
    ]
    private static let chatSteps: [Int16] = [
        0, 2000, 200, 1, 400, 200, 2, 290, 200, 200, 290, 200, 400, 1, 200, 2200, 1, 600, 1800, 1, 2000, 1800,
        2, 2110, 1800, 2200, 1710, 2200, 1600, 1, 2200, 400, 2, 2200, 290, 2110, 200, 2000, 200, 3, 0, 1800,
        1400, 1, 600, 1400, 1, 600, 1200, 1, 1800, 1200, 1, 1800, 1400, 3, 0, 1800, 1100, 1, 600, 1100, 1,
        600, 900, 1, 1800, 900, 1, 1800, 1100, 3, 0, 1800, 800, 1, 600, 800, 1, 600, 600, 1, 1800, 600, 1,
        1800, 800, 3,
    ]
    private static let starSteps: [Int16] = [
        0, 1200, 1727, 1, 1818, 2100, 1, 1654, 1397, 1, 2200, 924, 1, 1481, 863, 1, 1200, 200, 1, 919, 863, 1,
        200, 924, 1, 746, 1397, 1, 582, 2100, 3,
    ]

    /// The widget's are 52 and 36 px; 44 points is the smallest touch target iOS allows.
    static func side(_ style: AppButtonStyle) -> CGFloat { style.small ? 44 : 58 }
    static func iconSize(_ style: AppButtonStyle) -> CGFloat { style.small ? 18 : 24 }

    static func background(_ style: AppButtonStyle) -> UIColor {
        HexColor.color(style.color) ?? HexColor.color(AppButtonStyle.defaults.color)!
    }

    /// White, or near-black when white is under 3:1 on the colour (the widget's rule for its icon).
    static func foreground(_ style: AppButtonStyle) -> UIColor {
        Contrast.needsDarkForeground(style.color, minimum: 3) ? Contrast.darkForeground : .white
    }

    /// Glyphs are templates, tinted with `foreground`; the logo keeps its
    /// colours, with `foreground` for its keyline and base block.
    /// `size` and `ink` default to the branded button's; the compact and edge
    /// buttons pass their own, and their icon colour for the logo's keyline.
    static func icon(for style: AppButtonStyle, size: CGFloat? = nil, ink: UIColor? = nil) -> UIImage {
        let size = size ?? iconSize(style)
        // A PNG with a good header and a broken body opens as an image with
        // nothing in it: that's the preset too.
        if style.icon == .custom, let base64 = style.iconPNG, let data = Data(base64Encoded: base64), let image = UIImage(data: data) {
            let icon = fitted(image, in: size)
            if shows(icon) { return icon }
        }
        // An uploaded icon that won't open is the org's preset.
        switch style.icon == .custom ? style.preset : style.icon {
        case .logo: return logo(height: size + 2, ink: ink ?? foreground(style))
        case let icon: return glyph(path(icon), size: size)
        }
    }

    /// At least one pixel isn't transparent. The fitted icon is at most a
    /// few thousand pixels (60 × 60 at 3× for the compact button).
    static func shows(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return false }
        let w = cg.width, h = cg.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let context = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] > 0 }
    }

    static func glyph(_ path: CGPath, size: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { ctx in
            ctx.cgContext.scaleBy(x: size / 24, y: size / 24)
            ctx.cgContext.addPath(path)
            ctx.cgContext.setFillColor(UIColor.black.cgColor)
            ctx.cgContext.fillPath() // non-zero winding, SVG's default
        }.withRenderingMode(.alwaysTemplate)
    }

    /// The mark with a keyline, so its blue holds up on a blue button. The
    /// keyline and base block are `ink`: white, or near-black on a pale
    /// colour, where white ones would vanish.
    static func logo(height: CGFloat, ink: UIColor) -> UIImage {
        let box = CGRect(x: -1.5, y: -1.5, width: LogoMark.size.width + 3, height: LogoMark.size.height + 3)
        let scale = height / box.height
        return UIGraphicsImageRenderer(size: CGSize(width: box.width * scale, height: height)).image { ctx in
            let cg = ctx.cgContext
            cg.scaleBy(x: scale, y: scale)
            cg.translateBy(x: -box.minX, y: -box.minY)
            cg.setStrokeColor(ink.cgColor)
            cg.setLineWidth(2)
            cg.setLineJoin(.round)
            for block in LogoMark.blocks {
                cg.setFillColor((block.tone == .base ? ink : LogoMark.color(block.tone)).cgColor)
                cg.addRect(block.rect)
                cg.drawPath(using: .fillStroke)
            }
        }.withRenderingMode(.alwaysOriginal)
    }

    /// The uploaded icon's shape, fitted to the square: tinted like a glyph,
    /// as the widget whitens it.
    static func fitted(_ image: UIImage, in size: CGFloat) -> UIImage {
        let w = max(image.size.width, 1), h = max(image.size.height, 1)
        let scale = min(size / w, size / h)
        let rect = CGRect(x: (size - w * scale) / 2, y: (size - h * scale) / 2, width: w * scale, height: h * scale)
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { _ in
            image.draw(in: rect)
        }.withRenderingMode(.alwaysTemplate)
    }
}
