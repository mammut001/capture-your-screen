import XCTest
import AppKit
@testable import capture_your_screen

@MainActor
final class ClipboardHistoryStoreTests: XCTestCase {
    private var pasteboard: NSPasteboard!
    private var dir: URL!
    private var defaults: UserDefaults!
    private var store: ClipboardHistoryStore!

    override func setUp() async throws {
        pasteboard = NSPasteboard.withUniqueName()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defaults = UserDefaults(suiteName: UUID().uuidString)
        defaults.set(true, forKey: ClipboardHistoryStore.enabledKey)
        store = ClipboardHistoryStore(pasteboard: pasteboard, directory: dir, defaults: defaults)
    }

    override func tearDown() async throws {
        store.isEnabled = false
        pasteboard.releaseGlobally()
        try? FileManager.default.removeItem(at: dir)
    }

    private func copy(_ text: String, extra: String? = nil) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if let extra { pasteboard.setString("", forType: .init(extra)) }
        store.poll()
    }

    func testCapturesTextAndLinks() {
        copy("hello world")
        copy("https://example.com/a")
        XCTAssertEqual(store.items.map(\.kind), [.link, .text])
    }

    func testDuplicateMovesToTop() {
        copy("a"); copy("b"); copy("a")
        XCTAssertEqual(store.items.compactMap(\.text), ["a", "b"])
    }

    func testSkipsConcealedPasswords() {
        copy("hunter2", extra: "org.nspasteboard.ConcealedType")
        XCTAssertTrue(store.items.isEmpty)
    }

    func testCopyBackIsNotRecordedAsNewItem() {
        copy("a"); copy("b")
        store.copy(store.items[1])
        store.poll()
        XCTAssertEqual(store.items.compactMap(\.text), ["a", "b"])
        XCTAssertEqual(pasteboard.string(forType: .string), "a")
    }

    func testImagesPersistAndReload() throws {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 3, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        pasteboard.clearContents()
        pasteboard.setData(rep.representation(using: .png, properties: [:])!, forType: .png)
        store.poll()
        XCTAssertEqual(store.items.first?.kind, .image)
        XCTAssertEqual(store.items.first?.imageSize, CGSize(width: 4, height: 3))
        let reloaded = ClipboardHistoryStore(pasteboard: pasteboard, directory: dir, defaults: defaults)
        XCTAssertEqual(reloaded.items.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: reloaded.imageURL(for: reloaded.items[0])!.path))
        reloaded.isEnabled = false
    }

    func testLimitKeepsPinned() {
        store.limit = 2
        copy("pinned"); store.togglePin(store.items[0])
        copy("1"); copy("2"); copy("3")
        XCTAssertEqual(store.filtered(matching: "").compactMap(\.text), ["pinned", "3", "2"])
        store.clearUnpinned()
        XCTAssertEqual(store.items.compactMap(\.text), ["pinned"])
    }

    func testDisabledIgnoresChanges() {
        store.isEnabled = false
        copy("ignored")
        XCTAssertTrue(store.items.isEmpty)
    }
}
