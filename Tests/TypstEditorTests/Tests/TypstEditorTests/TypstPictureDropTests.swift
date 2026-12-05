import AppKit
import XCTest
@testable import TypstEditor

/// Pictures dropped on the source, what a paste or a drop counts as a picture, and a change to the buffer that Undo takes back.
@MainActor
final class TypstPictureDropTests: XCTestCase {
    private final class Drag: NSObject, NSDraggingInfo {
        let draggingPasteboard: NSPasteboard
        let draggingLocation: NSPoint
        init(_ pasteboard: NSPasteboard, at point: NSPoint = .zero) { draggingPasteboard = pasteboard; draggingLocation = point }
        var draggingDestinationWindow: NSWindow? { nil }
        var draggingSourceOperationMask: NSDragOperation { .every }
        var draggedImageLocation: NSPoint { .zero }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 1 }
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        func slideDraggedImage(to screenPoint: NSPoint) {}
        func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass],
                                    searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
        func resetSpringLoading() {}
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    }

    private var made: [NSPasteboard] = []
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-drop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        made.forEach { $0.releaseGlobally() }
        try? FileManager.default.removeItem(at: folder)
    }

    private func pasteboard(files: [String] = [], text: String? = nil) throws -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("glossa-drop-\(UUID().uuidString)"))
        made.append(board)
        board.clearContents()
        var objects: [NSPasteboardWriting] = []
        for name in files {
            let url = folder.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            objects.append(url as NSURL)
        }
        if !objects.isEmpty { board.writeObjects(objects) }
        if let text { board.setString(text, forType: .string) }
        return board
    }

    private func textView(_ text: String, hook: ((NSPasteboard) -> Bool)?) -> (NSScrollView, TypstSourceTextView) {
        let controller = TypstSourceEditorController(buffer: TypstBuffer(text: text, fidelity: .utf8LF))
        let scrollView = controller.makeScrollView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        let window = NSWindow(contentRect: scrollView.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scrollView
        scrollView.layoutSubtreeIfNeeded()
        let view = controller.textView as! TypstSourceTextView
        view.pasteImage = hook
        return (scrollView, view)
    }

    // MARK: What counts as a picture

    func testPictureFilesAreAPictureDropAndOtherFilesAreNot() throws {
        XCTAssertNotNil(TypstPasteboardImage.content(in: try pasteboard(files: ["a.png", "b.JPG"])))
        XCTAssertNil(TypstPasteboardImage.content(in: try pasteboard(files: ["a.png", "notes.txt"])), "a mix is not a drop of pictures")
        XCTAssertNil(TypstPasteboardImage.content(in: try pasteboard(files: ["notes.txt"])))
        XCTAssertNil(TypstPasteboardImage.content(in: try pasteboard(text: "just text")))
    }

    // MARK: Dropping on the source

    func testAPictureDropIsTakenAsACopyAndNotLeftToTheTextView() throws {
        let (_, view) = textView("abc", hook: { _ in true })
        let drag = Drag(try pasteboard(files: ["a.png"]))
        XCTAssertEqual(view.draggingEntered(drag), .copy)
        XCTAssertEqual(view.draggingUpdated(drag), .copy)
        XCTAssertTrue(view.prepareForDragOperation(drag))
    }

    func testAPictureWithNoFileIsAlsoAPictureDrop() throws {
        let (_, view) = textView("abc", hook: { _ in true })
        let board = NSPasteboard(name: NSPasteboard.Name("glossa-drop-\(UUID().uuidString)"))
        made.append(board)
        board.clearContents()
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        board.setData(rep.representation(using: .png, properties: [:]), forType: .png)
        XCTAssertEqual(view.draggingEntered(Drag(board)), .copy)
    }

    func testTheDropPutsTheCaretWhereItLandedThenHandsThePicturesOver() throws {
        var caretWhenAsked: NSRange?
        var received: NSPasteboard?
        var view: TypstSourceTextView!
        (_, view) = textView("first\nsecond\nthird", hook: { board in caretWhenAsked = view.selectedRange(); received = board; return true })
        // The start of the second line, in the view's own coordinates (flipped, so y grows downwards).
        let layoutRect = view.firstRect(forCharacterRange: NSRange(location: 6, length: 0), actualRange: nil)
        _ = layoutRect
        let board = try pasteboard(files: ["a.png"])
        let secondLineY = view.textContainerOrigin.y + 1.5 * view.font!.pointSize * 1.3
        let point = view.convert(NSPoint(x: view.textContainerOrigin.x + 1, y: secondLineY), to: nil)
        XCTAssertTrue(view.performDragOperation(Drag(board, at: point)))
        XCTAssertTrue(received === board)
        let caret = try XCTUnwrap(caretWhenAsked)
        XCTAssertEqual(caret.length, 0)
        XCTAssertTrue((6...6 + 6).contains(caret.location), "on the second line, not at the start or end of the text: \(caret)")
    }

    func testADropBeyondTheTextLandsAtTheEnd() throws {
        var caret: NSRange?
        var view: TypstSourceTextView!
        (_, view) = textView("one\ntwo", hook: { _ in caret = view.selectedRange(); return true })
        let point = view.convert(NSPoint(x: 400, y: 280), to: nil)
        XCTAssertTrue(view.performDragOperation(Drag(try pasteboard(files: ["a.png"]), at: point)))
        XCTAssertEqual(caret, NSRange(location: 7, length: 0))
    }

    func testAFileThatIsNotAPictureIsNotHandedToThePictureHook() throws {
        let (_, view) = textView("abc", hook: { _ in XCTFail("not a picture"); return true })
        _ = view.performDragOperation(Drag(try pasteboard(files: ["notes.txt"])))
    }

    func testAReadOnlyViewDoesNotHandPicturesOver() throws {
        let (_, view) = textView("abc", hook: { _ in XCTFail("read-only"); return true })
        view.isEditable = false
        _ = view.performDragOperation(Drag(try pasteboard(files: ["a.png"])))
        XCTAssertEqual(view.string, "abc")
    }

    // MARK: A change to the buffer that Undo takes back

    func testReplacingTheTextUndoablyIsUndoneAndRedone() {
        let buffer = TypstBuffer(text: "old", fidelity: .utf8LF)
        buffer.replaceTextUndoably("new", actionName: "Locate File")
        XCTAssertEqual(buffer.text, "new")
        XCTAssertEqual(buffer.undo.manager.undoActionName, "Locate File")
        buffer.undo.manager.undo()
        XCTAssertEqual(buffer.text, "old")
        buffer.undo.manager.redo()
        XCTAssertEqual(buffer.text, "new")
    }
}
