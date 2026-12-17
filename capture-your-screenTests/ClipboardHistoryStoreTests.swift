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

    private func samplePNG() -> Data {
        NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 3, bitsPerSample: 8,
                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            .representation(using: .png, properties: [:])!
    }

    /// Spreadsheets put the cells on the pasteboard as text *and* as a rendered picture.
    func testSpreadsheetCellsAreRecordedAsText() {
        pasteboard.clearContents()
        pasteboard.declareTypes([.tabularText, .string, .rtf, .png], owner: nil)
        pasteboard.setString("name\tqty\napple\t3", forType: .tabularText)
        pasteboard.setString("name\tqty\napple\t3", forType: .string)
        pasteboard.setData(Data(#"{\rtf1 name\tab qty}"#.utf8), forType: .rtf)
        pasteboard.setData(samplePNG(), forType: .png)
        store.poll()
        XCTAssertEqual(store.items.first?.kind, .text)
        XCTAssertEqual(store.items.first?.text, "name\tqty\napple\t3")
    }

    func testHTMLTableWithPictureIsRecordedAsText() {
        pasteboard.clearContents()
        pasteboard.declareTypes([.html, .string, .png], owner: nil)
        pasteboard.setString("<table><tr><td>a</td></tr></table>", forType: .html)
        pasteboard.setString("a", forType: .string)
        pasteboard.setData(samplePNG(), forType: .png)
        store.poll()
        XCTAssertEqual(store.items.first?.kind, .text)
    }

    /// Browsers' "Copy Image" adds markup and sometimes the address; it is still a picture.
    func testCopiedWebImageStaysAnImage() {
        pasteboard.clearContents()
        pasteboard.declareTypes([.html, .string, .png], owner: nil)
        pasteboard.setString(#"<img src="https://example.com/cat.png">"#, forType: .html)
        pasteboard.setString("https://example.com/cat.png", forType: .string)
        pasteboard.setData(samplePNG(), forType: .png)
        store.poll()
        XCTAssertEqual(store.items.first?.kind, .image)
    }

    func testUnreadableIndexIsSetAsideInsteadOfOverwritten() throws {
        let original = Data("{ this is not the index format".utf8)
        try original.write(to: dir.appendingPathComponent("index.json"))
        let reopened = ClipboardHistoryStore(pasteboard: pasteboard, directory: dir, defaults: defaults)
        reopened.ingestText("something new")
        reopened.isEnabled = false
        let survivors = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .compactMap { try? Data(contentsOf: $0) }
        XCTAssertTrue(survivors.contains(original), "the unreadable history file was destroyed")
    }

    func testDisabledIgnoresChanges() {
        store.isEnabled = false
        copy("ignored")
        XCTAssertTrue(store.items.isEmpty)
    }
}
