import XCTest
@testable import Keroseen

/// The floating button in Settings › Branding's colour, size and icon:
/// decoding `button` from the config, the widget's contrast rule, its icons
/// drawn from the same SVG paths, and the button applying all of it.
@MainActor
final class ButtonStyleTests: XCTestCase {
    /// A 1 × 1 PNG.
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!
    static var pngURL: String { "data:image/png;base64," + png.base64EncodedString() }

    private func decode(_ json: String) throws -> AppButtonStyle {
        try WireJSON.decoder().decode(AppRemoteConfig.self, from: Data(#"{"enabled":true,"button":\#(json)}"#.utf8)).button
    }

    // MARK: Decoding

    func testTheAPIsButtonDecodes() throws {
        XCTAssertEqual(try decode(##"{"color":"#FFCF33","size":"small","icon":"star","icon_png":null}"##),
                       AppButtonStyle(color: "#FFCF33", small: true, icon: .star, iconPNG: nil))
    }

    func testAnUploadedIconComesAsItsPNG() throws {
        let style = try decode(##"{"color":"#112233","size":"default","icon":"custom","icon_png":"\##(Self.pngURL)"}"##)
        XCTAssertEqual(style.icon, .custom)
        XCTAssertEqual(style.iconPNG, Self.png.base64EncodedString())
    }

    func testAnOlderAPIWithoutAButtonGetsTheWidgetDefaults() throws {
        let config = try WireJSON.decoder().decode(AppRemoteConfig.self, from: Data(#"{"enabled":true}"#.utf8))
        XCTAssertEqual(config.button, .defaults)
        XCTAssertEqual(AppButtonStyle.defaults, AppButtonStyle(color: "#3b82f6", small: false, icon: .bug, iconPNG: nil))
    }

    func testWhatItCannotDrawTakesTheDefault() throws {
        XCTAssertEqual(try decode(##"{"color":"#12345","size":"huge","icon":"rocket"}"##), .defaults)
        XCTAssertEqual(try decode(#"{"color":"red"}"#).color, AppButtonStyle.defaults.color)
        XCTAssertEqual(try decode(#"{"color":42,"icon":null}"#), .defaults)
        // A value of another type (a key a later API adds) leaves the rest standing.
        XCTAssertEqual(try decode(##"{"color":"#112233","icon":"star","hide_label":true,"size":7}"##),
                       AppButtonStyle(color: "#112233", small: false, icon: .star, iconPNG: nil))
        XCTAssertEqual(try decode(#""blue""#), .defaults)
    }

    func testCustomWithoutAReadablePNGIsTheDefaultIcon() throws {
        let svg = "data:image/svg+xml;base64," + Data("<svg/>".utf8).base64EncodedString()
        let notPNG = "data:image/png;base64," + Data("GIF89a".utf8).base64EncodedString()
        let tooBig = "data:image/png;base64," + (Self.png + Data(count: AppButtonStyle.maxPNGBytes)).base64EncodedString()
        // A small file that says it's 5000 pixels square would unpack to 100 MB.
        var huge = Self.png
        huge.replaceSubrange(16..<24, with: [0, 0, 0x13, 0x88, 0, 0, 0x13, 0x88])
        let hugeURL = "data:image/png;base64," + huge.base64EncodedString()
        for url in [svg, notPNG, tooBig, hugeURL, "data:image/png;base64,***", "https://example.com/icon.png"] {
            let style = try decode(#"{"icon":"custom","icon_png":"\#(url)"}"#)
            XCTAssertEqual(style.icon, .bug, url)
            XCTAssertNil(style.iconPNG, url)
        }
        XCTAssertEqual(try decode(#"{"icon":"custom"}"#).icon, .bug)
    }

    func testCustomWithoutAReadablePNGIsTheOrgsPreset() throws {
        let style = try decode(#"{"icon":"custom","icon_png":"data:image/png;base64,***","preset_icon":"star"}"#)
        XCTAssertEqual(style.icon, .star, "the preset the org chose, not the bug")
        XCTAssertNil(style.iconPNG)
        let uploaded = try decode(#"{"icon":"custom","icon_png":"\#(Self.pngURL)","preset_icon":"chat"}"#)
        XCTAssertEqual(uploaded.icon, .custom)
        XCTAssertEqual(uploaded.preset, .chat, "kept, for an icon that won't open later")
        XCTAssertEqual(try decode(#"{"icon":"pin","preset_icon":"pin"}"#).preset, .pin)
    }

    func testPresetIconIsReadLeniently() throws {
        // Not a preset, not a string, or missing: the default icon.
        for preset in [#""custom""#, #""rocket""#, "42", "null", #"["star"]"#] {
            let style = try decode(#"{"icon":"custom","preset_icon":\#(preset)}"#)
            XCTAssertEqual(style.icon, .bug, preset)
            XCTAssertEqual(style.preset, .bug, preset)
        }
        XCTAssertEqual(try decode(#"{"icon":"custom"}"#).preset, .bug, "an API that doesn't send it")
        XCTAssertEqual(try decode(##"{"color":"#112233","preset_icon":"logo","size":7}"##).preset, .logo, "one odd value leaves it standing")
    }

    func testAnUploadedIconThatWontOpenIsDrawnAsThePreset() {
        let unreadable = Data([1, 2, 3]).base64EncodedString()
        for preset in [AppButtonStyle.Icon.chat, .star, .pin] {
            let custom = ButtonArt.icon(for: AppButtonStyle(color: "#3b82f6", small: false, icon: .custom, iconPNG: unreadable, preset: preset))
            let drawn = ButtonArt.icon(for: AppButtonStyle(color: "#3b82f6", small: false, icon: preset, iconPNG: nil))
            XCTAssertEqual(custom.pngData(), drawn.pngData(), "\(preset)")
        }
        let logo = ButtonArt.icon(for: AppButtonStyle(color: "#3b82f6", small: false, icon: .custom, iconPNG: unreadable, preset: .logo))
        XCTAssertEqual(logo.renderingMode, .alwaysOriginal, "the logo, in its colours")
        let odd = ButtonArt.icon(for: AppButtonStyle(color: "#3b82f6", small: false, icon: .custom, iconPNG: unreadable, preset: .custom))
        XCTAssertEqual(odd.pngData(), ButtonArt.icon(for: .defaults).pngData(), "never custom twice: the bug")
    }

    func testAPNGWithAPresetIsIgnored() throws {
        XCTAssertNil(try decode(#"{"icon":"pin","icon_png":"\#(Self.pngURL)"}"#).iconPNG)
    }

    func testTheCachedCopyKeepsTheButton() throws {
        var config = AppRemoteConfig.fallback
        config.button = AppButtonStyle(color: "#abcd", small: true, icon: .custom, iconPNG: Self.png.base64EncodedString(), preset: .star)
        let data = try WireJSON.encoder().encode(config)
        XCTAssertEqual(try WireJSON.decoder().decode(AppRemoteConfig.self, from: data).button, config.button)
    }

    func testTheSettingsCarryTheProjectsButton() {
        var remote = AppRemoteConfig.fallback
        remote.button.icon = .chat
        let settings = EffectiveSettings.resolve(state: .active(remote), options: .init(), channel: .debug, microphoneDeclared: false)
        XCTAssertEqual(settings.buttonStyle.icon, .chat)
    }

    // MARK: Colours

    func testHexColours() throws {
        let short = try XCTUnwrap(HexColor.parse("#f80"))
        XCTAssertEqual([short.r, short.g, short.b, short.a], [1, CGFloat(0x88) / 255, 0, 1])
        let alpha = try XCTUnwrap(HexColor.parse("#00000080"))
        XCTAssertEqual(alpha.a, 0x80 / 255, accuracy: 0.0001)
        XCTAssertEqual(HexColor.parse(" #3B82F6 ")?.b ?? 0, 0xF6 / 255, accuracy: 0.0001)
        XCTAssertEqual(HexColor.parse("#f808")?.a ?? 0, 0x88 / 255, accuracy: 0.0001)
        for bad in ["", "#", "#12", "#12345", "#1234567", "#ggg", "3b82f6", "red"] {
            XCTAssertNil(HexColor.parse(bad), bad)
        }
    }

    func testTheWidgetsContrastRule() {
        // The same answers as widget/src/utils/contrast.ts at 3:1, for an icon.
        XCTAssertFalse(Contrast.needsDarkForeground("#3b82f6", minimum: 3))
        XCTAssertFalse(Contrast.needsDarkForeground("#000000", minimum: 3))
        XCTAssertTrue(Contrast.needsDarkForeground("#FFCF33", minimum: 3))
        XCTAssertTrue(Contrast.needsDarkForeground("#ffffff", minimum: 3))
        XCTAssertFalse(Contrast.needsDarkForeground("not a colour", minimum: 3))
        XCTAssertEqual(Contrast.luminance("#3b82f6") ?? 0, 0.2355, accuracy: 0.001)
        XCTAssertEqual(ButtonArt.foreground(AppButtonStyle(color: "#FFCF33", small: false, icon: .bug, iconPNG: nil)), Contrast.darkForeground)
        XCTAssertEqual(ButtonArt.foreground(.defaults), .white)
    }

    // MARK: Paths

    func testTheIconsHaveTheWidgetsShapes() {
        let bounds: [AppButtonStyle.Icon: CGRect] = [
            .star: CGRect(x: 2, y: 2, width: 20, height: 19),
            .chat: CGRect(x: 2, y: 2, width: 20, height: 20),
            .pin: CGRect(x: 5, y: 2, width: 14, height: 20),
            .bug: CGRect(x: 4, y: 3, width: 16, height: 18),
        ]
        for (icon, expected) in bounds {
            let box = ButtonArt.path(icon).boundingBoxOfPath
            XCTAssertEqual(box.minX, expected.minX, accuracy: 0.01, "\(icon)")
            XCTAssertEqual(box.minY, expected.minY, accuracy: 0.01, "\(icon)")
            XCTAssertEqual(box.width, expected.width, accuracy: 0.01, "\(icon)")
            XCTAssertEqual(box.height, expected.height, accuracy: 0.01, "\(icon)")
        }
    }

    /// widget/src/components/FAB.tsx's icons, as the widget draws them.
    static let widgetPaths: [AppButtonStyle.Icon: String] = [
        .bug: "M20 8h-2.81c-.45-.78-1.07-1.45-1.82-1.96L17 4.41 15.59 3l-2.17 2.17C12.96 5.06 12.49 5 12 5c-.49 0-.96.06-1.41.17L8.41 3 7 4.41l1.62 1.63C7.88 6.55 7.26 7.22 6.81 8H4v2h2.09c-.05.33-.09.66-.09 1v1H4v2h2v1c0 .34.04.67.09 1H4v2h2.81c1.04 1.79 2.97 3 5.19 3s4.15-1.21 5.19-3H20v-2h-2.09c.05-.33.09-.66.09-1v-1h2v-2h-2v-1c0-.34-.04-.67-.09-1H20V8zm-6 8h-4v-2h4v2zm0-4h-4v-2h4v2z",
        .pin: "M12 2C8.13 2 5 5.13 5 9c0 5.25 7 13 7 13s7-7.75 7-13c0-3.87-3.13-7-7-7zm0 9.5c-1.38 0-2.5-1.12-2.5-2.5s1.12-2.5 2.5-2.5 2.5 1.12 2.5 2.5-1.12 2.5-2.5 2.5z",
        .chat: "M20 2H4c-1.1 0-2 .9-2 2v18l4-4h14c1.1 0 2-.9 2-2V4c0-1.1-.9-2-2-2zm-2 12H6v-2h12v2zm0-3H6V9h12v2zm0-3H6V6h12v2z",
        .star: "M12 17.27L18.18 21l-1.64-7.03L22 9.24l-7.19-.61L12 2 9.19 8.63 2 9.24l5.46 4.73L5.82 21z",
    ]

    func testTheIconsAreTheWidgetsPaths() {
        for (icon, d) in Self.widgetPaths {
            let ours = elements(ButtonArt.path(icon)), widget = elements(SVGPath.parse(d))
            XCTAssertEqual(ours.map(\.type), widget.map(\.type), "\(icon)")
            for (a, b) in zip(ours, widget) {
                for (p, q) in zip(a.points, b.points) {
                    XCTAssertEqual(p.x, q.x, accuracy: 0.006, "\(icon)")
                    XCTAssertEqual(p.y, q.y, accuracy: 0.006, "\(icon)")
                }
            }
        }
    }

    /// The test's SVG reader, which the icons are checked with.
    func testThePathGrammar() {
        func same(_ a: String, _ b: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(SVGPath.parse(a), SVGPath.parse(b), "\(a) vs \(b)", file: file, line: line)
        }
        same("M0 0L1 1 2 2", "M0 0L1 1L2 2")
        same("M0 0 1 1", "M0 0L1 1")
        same("m1 1l1 1", "M1 1L2 2")
        same("M1 1h2v3H0V0", "M1 1L3 1L3 4L0 4L0 0")
        same("M1.5.5", "M1.5 0.5")
        same("M0-1-2-3", "M0 -1L-2 -3")
        same("M0,0 L1,1", "M0 0L1 1")
        same("M0 0c1 1 2 2 3 3", "M0 0C1 1 2 2 3 3")
        same("M0 0C0 10 10 10 10 0S20 -10 20 0", "M0 0C0 10 10 10 10 0C10 -10 20 -10 20 0")
        same("M0 0L4 0 4 4zm1 1h1", "M0 0L4 0L4 4ZM1 1L2 1")
        same("M0 0L1", "M0 0")
        same("M0 0X5 5", "M0 0")
        same("M0 0Z5 5", "M0 0Z")
        same("M0 0L#", "M0 0")
        same("M0 0L.5 2.", "M0 0L0.5 2")
    }

    func testTheBugIsDrawnWithItsCutOuts() {
        // Non-zero winding, as browsers fill it: the two bars across its body are holes.
        let alpha = alphas(of: ButtonArt.glyph(ButtonArt.path(.bug), size: 24))
        XCTAssertGreaterThan(alpha(12, 13), 200, "between the bars")
        XCTAssertLessThan(alpha(12, 15), 50, "the lower bar")
        XCTAssertLessThan(alpha(12, 11), 50, "the upper bar")
        XCTAssertLessThan(alpha(1, 1), 50, "outside")
    }

    // MARK: Icons and the button

    func testIconsBySize() {
        let star = AppButtonStyle(color: "#3b82f6", small: false, icon: .star, iconPNG: nil)
        XCTAssertEqual(ButtonArt.icon(for: star).size, CGSize(width: 24, height: 24))
        XCTAssertEqual(ButtonArt.icon(for: star).renderingMode, .alwaysTemplate)
        var small = star
        small.small = true
        XCTAssertEqual(ButtonArt.icon(for: small).size, CGSize(width: 18, height: 18))

        let logo = ButtonArt.icon(for: AppButtonStyle(color: "#3b82f6", small: false, icon: .logo, iconPNG: nil))
        XCTAssertEqual(logo.renderingMode, .alwaysOriginal, "the mark keeps its colours")
        XCTAssertEqual(logo.size.height, 26, accuracy: 0.01)
        XCTAssertEqual(logo.size.width / logo.size.height, (LogoMark.size.width + 3) / (LogoMark.size.height + 3), accuracy: 0.01)

        let custom = ButtonArt.icon(for: AppButtonStyle(color: "#3b82f6", small: false, icon: .custom, iconPNG: Self.png.base64EncodedString()))
        XCTAssertEqual(custom.size, CGSize(width: 24, height: 24))
        XCTAssertEqual(custom.renderingMode, .alwaysTemplate, "tinted, as the widget whitens it")
        let unreadable = ButtonArt.icon(for: AppButtonStyle(color: "#3b82f6", small: false, icon: .custom, iconPNG: Data([1, 2, 3]).base64EncodedString()))
        XCTAssertEqual(unreadable.pngData(), ButtonArt.icon(for: .defaults).pngData(), "the bug, if the PNG won't open")
    }

    /// The logo's keyline and base block are white on a strong colour and
    /// near-black on a pale one, where white would vanish into the button.
    func testTheLogoStaysReadableOnAPaleButton() throws {
        let height: CGFloat = 200
        let scale = height / (LogoMark.size.height + 3)
        // In the mark's units: the base block's middle, and the keyline just
        // left of the left blue block (the stroke reaches 1 unit outside it).
        let base = LogoMark.blocks[0].rect
        let blue = LogoMark.blocks[1].rect
        let basePoint = CGPoint(x: (base.midX + 1.5) * scale, y: (base.midY + 1.5) * scale)
        let keyline = CGPoint(x: (blue.minX + 1.5 - 0.5) * scale, y: (blue.midY + 1.5) * scale)

        for (color, ink) in [("#ffffff", Contrast.darkForeground), ("#FFCF33", Contrast.darkForeground), ("#e0f2fe", Contrast.darkForeground),
                             ("#3b82f6", UIColor.white), ("#111827", UIColor.white)] {
            let style = AppButtonStyle(color: color, small: false, icon: .logo, iconPNG: nil)
            let button = try XCTUnwrap(HexColor.parse(color))
            // Drawn over the button's colour, as the button shows it.
            let image = UIGraphicsImageRenderer(size: ButtonArt.logo(height: height, ink: ButtonArt.foreground(style)).size, format: Self.oneX).image { ctx in
                UIColor(red: button.r, green: button.g, blue: button.b, alpha: 1).setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 1000, height: 1000))
                ButtonArt.logo(height: height, ink: ButtonArt.foreground(style)).draw(at: .zero)
            }
            let pixel = rgb(of: image)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            ink.getRed(&r, green: &g, blue: &b, alpha: &a)
            for (name, point) in [("base block", basePoint), ("keyline", keyline)] {
                let p = pixel(Int(point.x), Int(point.y))
                XCTAssertEqual(Double(p.r), Double(r * 255), accuracy: 3, "\(name) on \(color)")
                XCTAssertEqual(Double(p.g), Double(g * 255), accuracy: 3, "\(name) on \(color)")
                XCTAssertEqual(Double(p.b), Double(b * 255), accuracy: 3, "\(name) on \(color)")
            }
            // And the ink stands out from the button: at least 3:1, the icon rule.
            let inkLuminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
            XCTAssertGreaterThanOrEqual(Contrast.ratio(inkLuminance, Contrast.luminance(color)!), 3, color)
        }
        XCTAssertEqual(ButtonArt.icon(for: AppButtonStyle(color: "#ffffff", small: false, icon: .logo, iconPNG: nil)).pngData(),
                       ButtonArt.logo(height: 26, ink: Contrast.darkForeground).pngData(), "the button's logo uses the dark ink on white")
    }

    private static let oneX: UIGraphicsImageRendererFormat = {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        return f
    }()

    private func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }

    /// The image's colour by pixel (top row first).
    private func rgb(of image: UIImage) -> (Int, Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        let cg = image.cgImage!
        let w = cg.width, h = cg.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let context = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return { x, y in
            let i = (y * w + x) * 4
            return (pixels[i], pixels[i + 1], pixels[i + 2])
        }
    }

    func testTheBrandedButtonTakesTheStyle() throws {
        let yellow = AppButtonStyle(color: "#FFCF33", small: false, icon: .pin, iconPNG: nil)
        let button = FloatingButtonView(kind: .branded, style: yellow)
        let placement = ButtonPlacement(bounds: CGRect(x: 0, y: 0, width: 390, height: 800), safe: CGRect(x: 0, y: 0, width: 390, height: 800))
        func place() { button.frame = button.frame(around: placement.shape(button.shapeSize, at: ButtonPosition(), margin: button.margin), left: false) }
        place()
        XCTAssertEqual(button.backgroundColor, HexColor.color("#FFCF33"))
        XCTAssertEqual(button.tintColor, Contrast.darkForeground)
        XCTAssertEqual(button.frame.size, CGSize(width: 58, height: 58))
        XCTAssertEqual(button.frame.maxX, 390 - 16, accuracy: 0.5)
        XCTAssertEqual(button.layer.cornerRadius, 29)
        XCTAssertNotNil(button.image(for: .normal))
        XCTAssertEqual(button.accessibilityLabel, L10n.string("button.report"), "the label doesn't change with the icon")

        var small = yellow
        small.small = true
        small.color = "#112233"
        button.apply(small)
        place()
        XCTAssertEqual(button.frame.size, CGSize(width: 44, height: 44))
        XCTAssertEqual(button.frame.maxX, 390 - 16, accuracy: 0.5, "still 16 points from the right")
        XCTAssertEqual(button.tintColor, .white)
        XCTAssertEqual(button.largeContentImage?.size, CGSize(width: 48, height: 48), "drawn large for the Large Content Viewer")

        // The compact and edge buttons take Branding's icon, not its colour or size.
        let compact = FloatingButtonView(kind: .compact, style: yellow)
        XCTAssertEqual(compact.appliedStyle, yellow)
        XCTAssertEqual(compact.glyph.image?.size, CGSize(width: 20, height: 20))
        XCTAssertEqual(compact.glyph.image?.renderingMode, .alwaysTemplate, "a preset is a template, tinted in the app's colours")
        compact.apply(small)
        XCTAssertEqual(compact.appliedStyle, small)
        XCTAssertNil(compact.backgroundColor, "the glass, not Branding's colour")
        XCTAssertEqual(compact.shapeSize, CGSize(width: 40, height: 40), "nor its size")
        XCTAssertEqual(compact.glyph.image?.size, CGSize(width: 20, height: 20))
        XCTAssertEqual(FloatingButtonView(kind: .edge, style: yellow).glyph.image?.size, CGSize(width: 16, height: 16), "smaller in the tab")
    }

    /// A PNG whose chunks are all well formed (so it opens: `UIImage(data:)`
    /// reads only the header) but whose image data is corrupt, or cut off,
    /// draws nothing: every style draws the org's preset instead.
    func testAnUploadedIconThatDrawsNothingIsThePreset() throws {
        let good = UIGraphicsImageRenderer(size: CGSize(width: 72, height: 72)).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 72, height: 72))
        }.pngData()!
        // The PNG's chunks, and one rebuilt with its CRC.
        func crc(_ bytes: [UInt8]) -> UInt32 {
            var c: UInt32 = 0xFFFF_FFFF
            for b in bytes {
                c ^= UInt32(b)
                for _ in 0..<8 { c = (c >> 1) ^ (0xEDB8_8320 & (0 &- (c & 1))) }
            }
            return ~c
        }
        func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
            let body = Array(type.utf8) + data
            func be(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)] }
            return be(UInt32(data.count)) + body + be(crc(body))
        }
        let bytes = [UInt8](good)
        var at = 8, ihdr: [UInt8] = [], idat: [UInt8] = []
        while at + 8 <= bytes.count {
            let length = Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
            let type = String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self)
            let data = Array(bytes[(at + 8)..<(at + 8 + length)])
            if type == "IHDR" { ihdr = data } else if type == "IDAT" { idat += data }
            at += 12 + length
        }
        XCTAssertFalse(ihdr.isEmpty || idat.isEmpty)
        func png(_ imageData: [UInt8]) -> Data {
            Data(bytes[0..<8] + chunk("IHDR", ihdr) + chunk("IDAT", imageData) + chunk("IEND", []))
        }
        let corrupt = png([UInt8](repeating: 0x5A, count: idat.count))
        let cutOff = png(Array(idat.prefix(4)))
        for broken in [corrupt, cutOff] {
            XCTAssertNotNil(AppButtonStyle.pngBase64(fromDataURL: "data:image/png;base64," + broken.base64EncodedString()), "it passes the API's check")
            XCTAssertNotNil(UIImage(data: broken), "and it opens")
            let style = AppButtonStyle(color: "#3b82f6", small: false, icon: .custom, iconPNG: broken.base64EncodedString(), preset: .pin)
            XCTAssertEqual(ButtonArt.icon(for: style).pngData(), ButtonArt.glyph(ButtonArt.path(.pin), size: 24).pngData(), "branded: the preset")
            XCTAssertEqual(ButtonArt.icon(for: style, size: 20, ink: .red).pngData(), ButtonArt.glyph(ButtonArt.path(.pin), size: 20).pngData(), "compact: the preset")
        }
        // The rebuilt good one is drawn.
        let style = AppButtonStyle(color: "#3b82f6", small: false, icon: .custom, iconPNG: png(idat).base64EncodedString(), preset: .pin)
        XCTAssertTrue(ButtonArt.shows(ButtonArt.icon(for: style, size: 20)))
        XCTAssertFalse(ButtonArt.shows(UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { _ in }), "an empty image shows nothing")
    }

    /// The compact and edge buttons draw Branding's icon at their own size:
    /// presets and an uploaded icon as templates, the logo with its keyline
    /// and base block in the icon colour, and the logo fits either plate.
    func testTheCompactAndEdgeIconsComeFromBranding() throws {
        let pink = UIColor(red: 1, green: 0.176, blue: 0.333, alpha: 1)
        for icon in [AppButtonStyle.Icon.bug, .pin, .chat, .star] {
            let drawn = ButtonArt.icon(for: AppButtonStyle(color: "#3b82f6", small: false, icon: icon, iconPNG: nil), size: 20, ink: pink)
            XCTAssertEqual(drawn.renderingMode, .alwaysTemplate, "\(icon)")
            XCTAssertEqual(drawn.pngData(), ButtonArt.glyph(ButtonArt.path(icon), size: 20).pngData(), "\(icon)")
        }
        let logo = ButtonArt.icon(for: AppButtonStyle(color: "#3b82f6", small: false, icon: .logo, iconPNG: nil), size: 20, ink: pink)
        XCTAssertEqual(logo.renderingMode, .alwaysOriginal)
        XCTAssertLessThanOrEqual(logo.size.width, 40 - 8, "inside the compact plate")
        XCTAssertLessThanOrEqual(ButtonArt.icon(for: AppButtonStyle(color: "#3b82f6", small: false, icon: .logo, iconPNG: nil), size: 16, ink: pink).size.width,
                                 26 - 6, "and the edge tab's 26 points")
        XCTAssertLessThanOrEqual(logo.size.height, 22)
        let at = rgb(of: logo)
        let w = Int(logo.size.width * logo.scale), h = Int(logo.size.height * logo.scale)
        var keyline = 0
        for y in 0..<h {
            for x in 0..<w {
                let p = at(x, y)
                if p.r >= 253, abs(Int(p.g) - 45) <= 2, abs(Int(p.b) - 85) <= 2 { keyline += 1 }
            }
        }
        XCTAssertGreaterThan(keyline, 20, "the keyline and base block are in the icon colour")
        let custom = ButtonArt.icon(for: AppButtonStyle(color: "#3b82f6", small: false, icon: .custom, iconPNG: Self.png.base64EncodedString()), size: 20, ink: pink)
        XCTAssertEqual(custom.size, CGSize(width: 20, height: 20), "the uploaded icon, fitted")
        XCTAssertEqual(custom.renderingMode, .alwaysTemplate, "tinted, as the branded button and the widget whiten it")
    }

    private func elements(_ path: CGPath) -> [(type: CGPathElementType, points: [CGPoint])] {
        var out: [(type: CGPathElementType, points: [CGPoint])] = []
        path.applyWithBlock { element in
            let e = element.pointee
            let count: Int
            switch e.type {
            case .moveToPoint, .addLineToPoint: count = 1
            case .addQuadCurveToPoint: count = 2
            case .addCurveToPoint: count = 3
            default: count = 0
            }
            out.append((e.type, (0..<count).map { e.points[$0] }))
        }
        return out
    }

    /// The image's alpha by point, drawn at 1×.
    private func alphas(of image: UIImage) -> (Int, Int) -> UInt8 {
        let w = Int(image.size.width), h = Int(image.size.height)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let context = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image.cgImage!, in: CGRect(x: 0, y: 0, width: w, height: h))
        // The bitmap's first row is the image's top row.
        return { x, y in pixels[(y * w + x) * 4 + 3] }
    }
}
