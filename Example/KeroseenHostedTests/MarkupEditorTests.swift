import PencilKit
import UIKit
import XCTest
@testable import Keroseen

/// The markup editor on screen, driven as a reporter drives it: its tool
/// buttons, the colour menu, drags and taps on the screenshot, Undo and
/// Done. What it hands back is in the screenshot's own points, whatever size
/// the screenshot is shown at.
@MainActor
final class MarkupEditorTests: XCTestCase {
    private var window: UIWindow!
    private var editor: MarkupViewController!
    private var finished: [(image: UIImage, document: MarkupDocument)] = []
    private let base = ScreenCapture.placeholder(size: CGSize(width: 390, height: 844))
    private let red = MarkupViewController.colours[0].color

    override func setUp() async throws {
        try await super.setUp()
        window = UIWindow(windowScene: Hosted.scene)
        window.frame = Hosted.scene.coordinateSpace.bounds
        window.windowLevel = .normal + 100
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        finished = []
        await open(MarkupDocument())
    }

    override func tearDown() async throws {
        editor?.presentedViewController?.dismiss(animated: false)
        editor?.dismiss(animated: false)
        window.isHidden = true
        window = nil
        try await super.tearDown()
    }

    private func open(_ document: MarkupDocument, file: StaticString = #filePath, line: UInt = #line) async {
        let e = MarkupViewController(image: base, document: document, accent: Theme.keroseenBlue)
        e.onDone = { [weak self] in self?.finished.append(($0, $1)) }
        editor = e
        window.rootViewController?.present(e, animated: false)
        await Hosted.wait("the editor", file: file, line: line) { (Hosted.shapesView(in: e)?.bounds.width ?? 0) > 0 }
    }

    private var shapes: UIView { Hosted.shapesView(in: editor)! }
    /// Screen points per screenshot point.
    private var scale: CGFloat { shapes.bounds.width / base.size.width }
    private var canvas: PKCanvasView { Hosted.views(PKCanvasView.self, in: editor.view).first! }

    private func button(_ name: String) -> UIButton {
        Hosted.views(UIButton.self, in: editor.view).first { $0.accessibilityLabel == name || $0.title(for: .normal) == name }!
    }

    private func tap(_ name: String) { button(name).sendActions(for: .touchUpInside) }

    private func drag(_ from: CGPoint, _ to: CGPoint) {
        let mid = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
        ScriptedPan().drive(editor, "dragged:", steps: [(.began, from), (.changed, mid), (.ended, to)])
    }

    private func tapScreenshot(at point: CGPoint) {
        let tap = ScriptedTap()
        tap.scriptedLocation = point
        editor.perform(NSSelectorFromString("tapped:"), with: tap)
    }

    private func done(file: StaticString = #filePath, line: UInt = #line) async -> MarkupDocument? {
        let editor = self.editor!
        tap("Done")
        await Hosted.wait("the editor to close", file: file, line: line) { editor.presentingViewController == nil }
        return finished.last?.document
    }

    private func inImage(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x / scale, y: p.y / scale) }

    private func assertClose(_ a: CGPoint?, _ b: CGPoint, file: StaticString = #filePath, line: UInt = #line) {
        guard let a else { return XCTFail("no point", file: file, line: line) }
        XCTAssertEqual(a.x, b.x, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: 0.01, file: file, line: line)
    }

    // MARK: Shapes

    func testShapesAreKeptInTheScreenshotsPointsAndFlattenedOnDone() async throws {
        XCTAssertNotEqual(scale, 1, accuracy: 0.001, "the screenshot is shown smaller than its size, so points need converting")
        tap("Box")
        XCTAssertTrue(button("Box").accessibilityTraits.contains(.selected))
        XCTAssertFalse(button("Pen").accessibilityTraits.contains(.selected))
        XCTAssertFalse(canvas.isUserInteractionEnabled, "shape tools don't draw ink")
        drag(CGPoint(x: 30, y: 40), CGPoint(x: 130, y: 90))
        tap("Arrow")
        drag(CGPoint(x: 200, y: 300), CGPoint(x: 100, y: 200))
        tap("Hide")
        drag(CGPoint(x: 10, y: 400), CGPoint(x: 60, y: 430))

        let documentResult = await done()

        let document = try XCTUnwrap(documentResult)
        XCTAssertEqual(document.shapes.map(\.kind), [.box, .arrow, .hide])
        assertClose(document.shapes.first?.start, inImage(CGPoint(x: 30, y: 40)))
        assertClose(document.shapes.first?.end, inImage(CGPoint(x: 130, y: 90)))
        assertClose(document.shapes[1].start, inImage(CGPoint(x: 200, y: 300)))
        assertClose(document.shapes[1].end, inImage(CGPoint(x: 100, y: 200)))
        XCTAssertEqual(document.shapes.first?.color, red, "red to start with")

        let image = try XCTUnwrap(finished.last?.image)
        XCTAssertEqual(image.size, base.size)
        let box = CGRect(origin: inImage(CGPoint(x: 30, y: 40)), size: CGSize(width: 100 / scale, height: 50 / scale)).insetBy(dx: -3, dy: -3)
        XCTAssertGreaterThan(Pixels(image).count(in: box, Pixels.isSecretRed), 50, "the box is painted into the screenshot that's sent")
        XCTAssertEqual(Pixels(image).count(in: CGRect(x: 200, y: 600, width: 100, height: 100), Pixels.isSecretRed), 0, "and nowhere else")
    }

    func testATinyOrCancelledDragAddsNothingAndUndoGoesBackOneShapeAtATime() async throws {
        let undo = button("Undo")
        tap("Box")
        XCTAssertFalse(undo.isEnabled, "nothing to undo yet")
        drag(CGPoint(x: 50, y: 50), CGPoint(x: 51, y: 51))
        XCTAssertFalse(undo.isEnabled, "a drag of a point or two is a slip, not a box")
        ScriptedPan().drive(editor, "dragged:", steps: [(.began, CGPoint(x: 10, y: 10)), (.changed, CGPoint(x: 90, y: 90)), (.cancelled, CGPoint(x: 90, y: 90))])
        XCTAssertFalse(undo.isEnabled, "a cancelled drag adds nothing")

        drag(CGPoint(x: 20, y: 20), CGPoint(x: 120, y: 120))
        drag(CGPoint(x: 150, y: 150), CGPoint(x: 250, y: 250))
        XCTAssertTrue(undo.isEnabled)
        tap("Undo")
        XCTAssertTrue(undo.isEnabled)
        tap("Undo")
        XCTAssertFalse(undo.isEnabled)
        tap("Undo") // nothing left: nothing happens

        drag(CGPoint(x: 30, y: 30), CGPoint(x: 90, y: 60))
        let documentResult = await done()
        let document = try XCTUnwrap(documentResult)
        XCTAssertEqual(document.shapes.count, 1)
        assertClose(document.shapes.first?.start, inImage(CGPoint(x: 30, y: 30)))
    }

    func testTheColourMenuSetsTheColourOfWhatsDrawn() async throws {
        let colour = try XCTUnwrap(Hosted.views(UIButton.self, in: editor.view).first { $0.accessibilityLabel?.hasPrefix("Colour: ") == true })
        XCTAssertEqual(colour.accessibilityLabel, "Colour: Red")
        let actions = try XCTUnwrap(colour.menu?.children.compactMap { $0 as? UIAction })
        XCTAssertEqual(actions.map(\.title), ["Red", "Orange", "Yellow", "Green", "Blue", "Black", "White"])
        XCTAssertEqual(actions.first?.state, .on)

        colour.sendAction(actions[3])
        XCTAssertEqual(colour.accessibilityLabel, "Colour: Green")
        XCTAssertEqual(colour.menu?.children.compactMap { $0 as? UIAction }.first { $0.state == .on }?.title, "Green")
        XCTAssertEqual((canvas.tool as? PKInkingTool)?.inkType, .pen, "the tool in use stays selected")
        tap("Box")
        drag(CGPoint(x: 20, y: 20), CGPoint(x: 120, y: 120))
        let documentResult = await done()
        let document = try XCTUnwrap(documentResult)
        XCTAssertEqual(document.shapes.first?.color, MarkupViewController.colours[3].color)
    }

    func testTextGoesWhereTappedTrimmedAndCutTo140Characters() async throws {
        func add(_ text: String, at point: CGPoint, button: String = "Add") async throws {
            tapScreenshot(at: point)
            await Hosted.wait("the text prompt") { self.editor.presentedViewController is UIAlertController }
            let alert = try XCTUnwrap(editor.presentedViewController as? UIAlertController)
            XCTAssertEqual(alert.title, "Add text")
            alert.textFields?.first?.text = text
            alert.tapAction(button)
            await Hosted.wait("the prompt to close") { self.editor.presentedViewController == nil }
        }
        tap("Text")
        try await add("  Pay here \n", at: CGPoint(x: 100, y: 200))
        try await add(String(repeating: "a", count: 200), at: CGPoint(x: 50, y: 60))
        try await add("   ", at: CGPoint(x: 70, y: 80))
        try await add("Not this", at: CGPoint(x: 70, y: 80), button: "Cancel")
        tap("Box")
        tapScreenshot(at: CGPoint(x: 10, y: 10))
        await Hosted.settle(0.3)
        XCTAssertNil(editor.presentedViewController, "a tap with another tool asks nothing")

        let documentResult = await done()

        let document = try XCTUnwrap(documentResult)
        XCTAssertEqual(document.shapes.map(\.kind), [.text("Pay here"), .text(String(repeating: "a", count: 140))])
        assertClose(document.shapes.first?.start, inImage(CGPoint(x: 100, y: 200)))
    }

    // MARK: Ink

    func testInkIsKeptInTheScreenshotsPointsAndCanBeUndoneOnReturn() async throws {
        XCTAssertTrue(canvas.isUserInteractionEnabled, "the pen is the first tool")
        XCTAssertEqual((canvas.tool as? PKInkingTool)?.inkType, .pen)
        tap("Marker")
        XCTAssertEqual((canvas.tool as? PKInkingTool)?.inkType, .marker)
        XCTAssertEqual((canvas.tool as? PKInkingTool)?.width ?? 0, 18, accuracy: 0.1)
        XCTAssertTrue(canvas.isUserInteractionEnabled)

        let points = [CGPoint(x: 40, y: 40), CGPoint(x: 90, y: 90), CGPoint(x: 140, y: 140)].enumerated().map { i, p in
            PKStrokePoint(location: p, timeOffset: Double(i) * 0.05, size: CGSize(width: 6, height: 6), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .red), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        canvas.drawing = PKDrawing(strokes: [stroke])
        XCTAssertTrue(button("Undo").isEnabled, "a stroke can be undone")
        let documentResult = await done()
        let document = try XCTUnwrap(documentResult)
        XCTAssertFalse(document.isEmpty)
        let bounds = document.drawing.bounds
        XCTAssertEqual(bounds.midX, 90 / scale, accuracy: 2, "ink is kept in the screenshot's points")
        XCTAssertEqual(bounds.midY, 90 / scale, accuracy: 2)

        // Back in the editor, the stroke is still there to undo.
        await open(document)
        let undo = button("Undo")
        XCTAssertTrue(undo.isEnabled)
        XCTAssertEqual(canvas.drawing.strokes.count, 1, "shown again at the screen's size")
        tap("Undo")
        XCTAssertTrue(canvas.drawing.strokes.isEmpty)
        XCTAssertFalse(undo.isEnabled)
        let undoneResult = await done()
        let undone = try XCTUnwrap(undoneResult)
        XCTAssertTrue(undone.isEmpty, "all undone: no markup")
    }
}

/// A tap at a point the test sets.
final class ScriptedTap: UITapGestureRecognizer {
    var scriptedLocation: CGPoint = .zero
    override func location(in view: UIView?) -> CGPoint { scriptedLocation }
}
