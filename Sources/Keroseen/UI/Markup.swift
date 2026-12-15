import PencilKit
import UIKit

/// A shape drawn on the screenshot, in the screenshot's own points.
struct MarkupShape: Equatable {
    enum Kind: Equatable {
        case arrow
        case box
        /// A solid grey block, the same as a mask.
        case hide
        case text(String)
    }

    var kind: Kind
    var start: CGPoint
    var end: CGPoint
    var color: UIColor
}

/// The reporter's markup, kept so they can come back and change it.
/// Everything is in the screenshot's points.
struct MarkupDocument {
    enum Step {
        case ink(previous: PKDrawing)
        case shape
    }

    var shapes: [MarkupShape] = []
    var drawing = PKDrawing()
    var steps: [Step] = []

    var isEmpty: Bool { shapes.isEmpty && drawing.strokes.isEmpty }

    /// The screenshot with the markup painted in. Hide blocks go on top of
    /// everything, so nothing can be drawn over them.
    @MainActor
    func flatten(onto base: UIImage) -> UIImage {
        let size = base.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = base.scale
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            base.draw(at: .zero)
            let cg = context.cgContext
            for shape in shapes where shape.kind != .hide { MarkupRenderer.draw(shape, in: cg) }
            if !drawing.strokes.isEmpty {
                var ink = UIImage()
                UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                    ink = drawing.image(from: CGRect(origin: .zero, size: size), scale: base.scale)
                }
                ink.draw(in: CGRect(origin: .zero, size: size))
            }
            for shape in shapes where shape.kind == .hide { MarkupRenderer.draw(shape, in: cg) }
        }
    }
}

enum MarkupRenderer {
    static func draw(_ shape: MarkupShape, in cg: CGContext) {
        cg.saveGState()
        defer { cg.restoreGState() }
        switch shape.kind {
        case .hide:
            cg.setFillColor(ScreenCapture.maskColor.cgColor)
            cg.fill(rect(shape).integral)
        case .box:
            cg.setStrokeColor(shape.color.cgColor)
            cg.setLineWidth(3)
            cg.addPath(UIBezierPath(roundedRect: rect(shape), cornerRadius: 4).cgPath)
            cg.strokePath()
        case .arrow:
            let (a, b) = (shape.start, shape.end)
            cg.setStrokeColor(shape.color.cgColor)
            cg.setLineWidth(4)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.move(to: a)
            cg.addLine(to: b)
            let angle = atan2(b.y - a.y, b.x - a.x)
            let head: CGFloat = 16
            for side in [CGFloat.pi * 0.82, -CGFloat.pi * 0.82] {
                cg.move(to: b)
                cg.addLine(to: CGPoint(x: b.x + head * cos(angle + side), y: b.y + head * sin(angle + side)))
            }
            cg.strokePath()
        case let .text(text):
            let light = shape.color.isLight
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 17, weight: .bold),
                .foregroundColor: light ? UIColor.black : UIColor.white,
            ]
            let string = NSAttributedString(string: text, attributes: attributes)
            let size = string.boundingRect(with: CGSize(width: 260, height: 400), options: [.usesLineFragmentOrigin], context: nil).size
            let box = CGRect(x: shape.start.x - size.width / 2 - 10, y: shape.start.y - size.height / 2 - 6, width: size.width + 20, height: size.height + 12)
            cg.setFillColor(shape.color.cgColor)
            cg.addPath(UIBezierPath(roundedRect: box, cornerRadius: 8).cgPath)
            cg.fillPath()
            UIGraphicsPushContext(cg)
            string.draw(with: box.insetBy(dx: 10, dy: 6), options: [.usesLineFragmentOrigin], context: nil)
            UIGraphicsPopContext()
        }
    }

    static func rect(_ shape: MarkupShape) -> CGRect {
        CGRect(x: min(shape.start.x, shape.end.x), y: min(shape.start.y, shape.end.y),
               width: abs(shape.end.x - shape.start.x), height: abs(shape.end.y - shape.start.y))
    }
}

private extension UIColor {
    var isLight: Bool {
        var white: CGFloat = 0
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if getRed(&r, green: &g, blue: &b, alpha: &a) { white = 0.299 * r + 0.587 * g + 0.114 * b }
        return white > 0.7
    }
}

/// The full-screen markup editor: Undo, Mark up, Done along the top, the
/// screenshot, and a toolbar of Pen, Marker, Arrow, Box, Text, Hide and a
/// colour. It only ever gets the masked screenshot.
final class MarkupViewController: UIViewController, PKCanvasViewDelegate {
    enum Tool: CaseIterable {
        case pen, marker, arrow, box, text, hide

        var title: String {
            switch self {
            case .pen: return L10n.string("markup.pen")
            case .marker: return L10n.string("markup.marker")
            case .arrow: return L10n.string("markup.arrow")
            case .box: return L10n.string("markup.box")
            case .text: return L10n.string("markup.text")
            case .hide: return L10n.string("markup.hide")
            }
        }

        var symbol: String {
            switch self {
            case .pen: return "pencil.tip"
            case .marker: return "highlighter"
            case .arrow: return "arrow.up.right"
            case .box: return "rectangle"
            case .text: return "textformat"
            case .hide: return "eye.slash"
            }
        }
    }

    static let colours: [(key: String, color: UIColor)] = [
        ("markup.colour.red", UIColor(red: 1, green: 0.23, blue: 0.19, alpha: 1)),
        ("markup.colour.orange", UIColor(red: 1, green: 0.58, blue: 0, alpha: 1)),
        ("markup.colour.yellow", UIColor(red: 1, green: 0.8, blue: 0, alpha: 1)),
        ("markup.colour.green", UIColor(red: 0.2, green: 0.78, blue: 0.35, alpha: 1)),
        ("markup.colour.blue", Theme.keroseenBlue),
        ("markup.colour.black", .black),
        ("markup.colour.white", .white),
    ]

    var onDone: ((UIImage, MarkupDocument) -> Void)?

    private let base: UIImage
    private var document: MarkupDocument
    private let accent: UIColor
    private var tool: Tool = .pen
    private var colorIndex = 0
    private var color: UIColor { Self.colours[colorIndex].color }

    private let container = UIView()
    private let imageView = UIImageView()
    private let shapesView = ShapesView()
    private let canvas = PKCanvasView()
    private var toolButtons: [Tool: UIButton] = [:]
    private let colourButton = UIButton(type: .system)
    private let undoButton = UIButton(type: .system)
    private var fit: CGRect = .zero
    private var scale: CGFloat = 1
    private var lastDrawing = PKDrawing()
    private var applyingDrawing = false
    private var dragShape: MarkupShape?

    init(image: UIImage, document: MarkupDocument, accent: UIColor) {
        base = image
        self.document = document
        self.accent = accent
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        overrideUserInterfaceStyle = .dark
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let title = UILabel()
        title.text = L10n.string("markup.title")
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.textColor = .white
        title.textAlignment = .center
        title.accessibilityTraits = .header

        undoButton.setTitle(L10n.string("markup.undo"), for: .normal)
        undoButton.titleLabel?.font = .preferredFont(forTextStyle: .body)
        undoButton.titleLabel?.adjustsFontForContentSizeCategory = true
        undoButton.tintColor = .white
        undoButton.contentHorizontalAlignment = .leading
        undoButton.addAction(UIAction { [weak self] _ in self?.undo() }, for: .touchUpInside)

        let done = UIButton(type: .system)
        done.setTitle(L10n.string("markup.done"), for: .normal)
        done.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        done.titleLabel?.adjustsFontForContentSizeCategory = true
        done.tintColor = accent.lighter
        done.contentHorizontalAlignment = .trailing
        done.addAction(UIAction { [weak self] _ in self?.finish() }, for: .touchUpInside)

        let top = UIStackView(arrangedSubviews: [undoButton, title, done])
        top.distribution = .fillEqually
        top.alignment = .center
        top.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(top)

        container.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(container)
        imageView.image = base
        imageView.layer.cornerRadius = 22
        imageView.clipsToBounds = true
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = L10n.string("markup.canvas")
        imageView.accessibilityHint = L10n.string("markup.canvas.hint")
        imageView.accessibilityTraits = [.image, .allowsDirectInteraction]
        container.addSubview(imageView)
        shapesView.document = { [weak self] in self?.document.shapes ?? [] }
        shapesView.pending = { [weak self] in self?.dragShape }
        container.addSubview(shapesView)

        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .anyInput
        canvas.overrideUserInterfaceStyle = .light
        canvas.isScrollEnabled = false
        canvas.delegate = self
        canvas.isAccessibilityElement = false
        container.addSubview(canvas)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
        pan.maximumNumberOfTouches = 1
        shapesView.addGestureRecognizer(pan)
        shapesView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))

        let toolbar = makeToolbar()
        view.addSubview(toolbar)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: guide.topAnchor, constant: 4),
            top.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            top.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            top.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            container.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 8),
            container.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            container.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            container.bottomAnchor.constraint(equalTo: toolbar.topAnchor, constant: -12),
            toolbar.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            toolbar.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            toolbar.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -8),
        ])
        select(.pen)
        updateUndo()
    }

    private func makeToolbar() -> UIView {
        let background = UIView()
        background.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        background.layer.cornerRadius = 18
        background.translatesAutoresizingMaskIntoConstraints = false

        var items: [UIView] = []
        for tool in Tool.allCases {
            var config = UIButton.Configuration.plain()
            config.image = UIImage(systemName: tool.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular))
            config.imagePlacement = .top
            config.imagePadding = 4
            config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 2, bottom: 4, trailing: 2)
            config.attributedTitle = AttributedString(NSAttributedString(string: tool.title, attributes: [.font: UIFont.preferredFont(forTextStyle: .caption2)]))
            let button = UIButton(configuration: config)
            button.accessibilityLabel = tool.title
            if tool == .hide { button.accessibilityHint = L10n.string("markup.hide.hint") }
            button.addAction(UIAction { [weak self] _ in self?.select(tool) }, for: .touchUpInside)
            button.showsLargeContentViewer = true
            button.largeContentTitle = tool.title
            button.addInteraction(UILargeContentViewerInteraction())
            toolButtons[tool] = button
            items.append(button)
        }

        colourButton.layer.cornerRadius = 13
        colourButton.layer.borderWidth = 3
        colourButton.layer.borderColor = UIColor.white.withAlphaComponent(0.7).cgColor
        colourButton.showsMenuAsPrimaryAction = true
        colourButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            colourButton.widthAnchor.constraint(equalToConstant: 26),
            colourButton.heightAnchor.constraint(equalToConstant: 26),
        ])
        updateColour()
        items.append(colourButton)

        let row = UIStackView(arrangedSubviews: items)
        row.distribution = .equalSpacing
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: background.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -8),
            row.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -12),
        ])
        return background
    }

    private func updateColour() {
        colourButton.backgroundColor = color
        let name = L10n.string(Self.colours[colorIndex].key)
        colourButton.accessibilityLabel = L10n.format("markup.colour.value", name)
        colourButton.menu = UIMenu(title: L10n.string("markup.colour"), children: Self.colours.enumerated().map { index, entry in
            UIAction(title: L10n.string(entry.key), image: UIImage(systemName: "circle.fill")?.withTintColor(entry.color, renderingMode: .alwaysOriginal),
                     state: index == colorIndex ? .on : .off) { [weak self] _ in
                self?.colorIndex = index
                self?.updateColour()
                if let tool = self?.tool { self?.select(tool) }
            }
        })
    }

    private func select(_ tool: Tool) {
        self.tool = tool
        for (t, button) in toolButtons {
            let on = t == tool
            button.tintColor = on ? accent.lighter : UIColor.white.withAlphaComponent(0.85)
            button.accessibilityTraits = on ? [.button, .selected] : .button
        }
        switch tool {
        case .pen:
            canvas.tool = PKInkingTool(.pen, color: color, width: 4)
            canvas.isUserInteractionEnabled = true
        case .marker:
            canvas.tool = PKInkingTool(.marker, color: color, width: 18)
            canvas.isUserInteractionEnabled = true
        case .arrow, .box, .text, .hide:
            canvas.isUserInteractionEnabled = false
        }
    }

    // MARK: Layout

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = container.bounds
        guard bounds.width > 0, bounds.height > 0, base.size.width > 0, base.size.height > 0 else { return }
        let s = min(bounds.width / base.size.width, bounds.height / base.size.height)
        let size = CGSize(width: base.size.width * s, height: base.size.height * s)
        let newFit = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        guard newFit != fit else { return }
        fit = newFit
        scale = s
        imageView.frame = fit
        shapesView.frame = fit
        shapesView.scale = s
        canvas.frame = fit
        applyingDrawing = true
        canvas.drawing = document.drawing.transformed(using: CGAffineTransform(scaleX: s, y: s))
        applyingDrawing = false
        lastDrawing = document.drawing
        shapesView.setNeedsDisplay()
    }

    private func toImage(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x / scale, y: p.y / scale) }

    // MARK: Drawing

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !applyingDrawing else { return }
        let now = canvasView.drawing.transformed(using: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
        document.steps.append(.ink(previous: lastDrawing))
        document.drawing = now
        lastDrawing = now
        updateUndo()
    }

    @objc private func dragged(_ pan: UIPanGestureRecognizer) {
        guard [.arrow, .box, .hide].contains(tool) else { return }
        let p = toImage(pan.location(in: shapesView))
        switch pan.state {
        case .began:
            let start = toImage(pan.location(in: shapesView))
            let kind: MarkupShape.Kind = tool == .arrow ? .arrow : (tool == .box ? .box : .hide)
            dragShape = MarkupShape(kind: kind, start: start, end: start, color: color)
        case .changed:
            dragShape?.end = p
        case .ended:
            if var shape = dragShape {
                shape.end = p
                if hypot(shape.end.x - shape.start.x, shape.end.y - shape.start.y) > 4 {
                    document.shapes.append(shape)
                    document.steps.append(.shape)
                }
            }
            dragShape = nil
            updateUndo()
        default:
            dragShape = nil
        }
        shapesView.setNeedsDisplay()
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard tool == .text else { return }
        let point = toImage(tap.location(in: shapesView))
        let alert = UIAlertController(title: L10n.string("markup.text.title"), message: nil, preferredStyle: .alert)
        alert.addTextField { $0.autocapitalizationType = .sentences }
        alert.addAction(UIAlertAction(title: L10n.string("markup.text.cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.string("markup.text.add"), style: .default) { [weak self, weak alert] _ in
            guard let self, let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
            self.document.shapes.append(MarkupShape(kind: .text(String(text.prefix(140))), start: point, end: point, color: self.color))
            self.document.steps.append(.shape)
            self.shapesView.setNeedsDisplay()
            self.updateUndo()
        })
        present(alert, animated: true)
    }

    private func undo() {
        guard let step = document.steps.popLast() else { return }
        switch step {
        case let .ink(previous):
            document.drawing = previous
            lastDrawing = previous
            applyingDrawing = true
            canvas.drawing = previous.transformed(using: CGAffineTransform(scaleX: scale, y: scale))
            applyingDrawing = false
        case .shape:
            if !document.shapes.isEmpty { document.shapes.removeLast() }
            shapesView.setNeedsDisplay()
        }
        updateUndo()
    }

    private func updateUndo() {
        undoButton.isEnabled = !document.steps.isEmpty
        undoButton.alpha = document.steps.isEmpty ? 0.4 : 1
    }

    private func finish() {
        let image = document.flatten(onto: base)
        onDone?(image, document)
        dismiss(animated: true)
    }
}

/// Draws the shapes over the screenshot while editing.
private final class ShapesView: UIView {
    var document: () -> [MarkupShape] = { [] }
    var pending: () -> MarkupShape? = { nil }
    var scale: CGFloat = 1

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ rect: CGRect) {
        guard let cg = UIGraphicsGetCurrentContext() else { return }
        cg.scaleBy(x: scale, y: scale)
        for shape in document() + [pending()].compactMap({ $0 }) { MarkupRenderer.draw(shape, in: cg) }
    }
}

extension UIColor {
    /// A lighter tint for text on the dark markup screen (`#2f7bff` → `#64a2ff`-ish).
    var lighter: UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getHue(&h, saturation: &s, brightness: &b, alpha: &a) else { return self }
        return UIColor(hue: h, saturation: max(0, s * 0.62), brightness: min(1, b + 0.1), alpha: a)
    }
}
