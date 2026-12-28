import XCTest
import AppKit
@testable import capture_your_screen

@MainActor
final class ClipboardBrowserTests: XCTestCase {
    private var pasteboard: NSPasteboard!
    private var dir: URL!
    private var out: URL!
    private var suite: String!
    private var defaults: UserDefaults!
    private var store: ClipboardHistoryStore!
    private var date = Date(timeIntervalSince1970: 1_800_000_000)
    private let secret = "gh" + "p_" + String(repeating: "Ab1", count: 12)
    private let utc = TimeZone(identifier: "UTC")!

    override func setUp() async throws {
        pasteboard = NSPasteboard.withUniqueName()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        out = dir.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        suite = UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
        store = ClipboardHistoryStore(pasteboard: pasteboard, directory: dir, defaults: defaults,
                                      now: { [unowned self] in self.date })
    }

    override func tearDown() async throws {
        pasteboard.releaseGlobally()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }

    private func png(width: Int) -> Data {
        NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 3, bitsPerSample: 8,
                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            .representation(using: .png, properties: [:])!
    }

    private func indexText() -> String {
        (try? String(contentsOf: dir.appendingPathComponent("index.json"), encoding: .utf8)) ?? ""
    }

    // MARK: Export

    func testMissingImagePreservesClipboardAndStopsBulkCopy() throws {
        store.ingestText("note")
        store.ingestImage(png(width: 4))
        let image = try XCTUnwrap(store.items.first)
        try FileManager.default.removeItem(at: XCTUnwrap(store.imageURL(for: image)))
        XCTAssertTrue(store.copy(text: "previous"))
        let changeCount = pasteboard.changeCount
        XCTAssertFalse(store.copy(image))
        XCTAssertFalse(store.copy(files: []))
        XCTAssertThrowsError(try ClipboardExporter.stage(store.items.reversed(), from: store))
        XCTAssertEqual(pasteboard.changeCount, changeCount)
        XCTAssertEqual(pasteboard.string(forType: .string), "previous")
    }

    func testMixedDragKeepsAvailableFilesWhenImageIsMissing() throws {
        store.ingestText("note")
        store.ingestImage(png(width: 4))
        let image = try XCTUnwrap(store.items.first)
        try FileManager.default.removeItem(at: XCTUnwrap(store.imageURL(for: image)))
        let report = try ClipboardExporter.stageReport(store.items, from: store, allowPartial: true)
        defer { ClipboardExporter.clearStaging() }
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertEqual(report.files.count, 1)
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(report.files.first), encoding: .utf8), "note")
    }

    func testExportReportSeparatesMissingImagesMaskedEntriesAndLinks() throws {
        let link = "https://example.com/hello"
        store.ingestText(link)
        store.ingestText(secret)
        store.ingestImage(png(width: 4))
        let image = try XCTUnwrap(store.items.first)
        try FileManager.default.removeItem(at: XCTUnwrap(store.imageURL(for: image)))
        let report = ClipboardExporter.exportReport(store.items, from: store, to: out)
        XCTAssertEqual(report.summary, "Exported 1 item · 1 secret skipped · 1 failed")
        XCTAssertEqual(report.failures.first?.name.hasSuffix(".png"), true)
        let file = try XCTUnwrap(report.files.first)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), link)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), [file.lastPathComponent])
    }

    func testExportReportsAllWriteFailures() {
        store.ingestText("one")
        store.ingestText("two")
        let report = ClipboardExporter.exportReport(store.items, from: store, to: out.appendingPathComponent("missing"))
        XCTAssertEqual(report.summary, "Exported 0 items · 2 failed")
        XCTAssertTrue(report.files.isEmpty)
    }

    func testRecopyRepairsPinnedImageWithoutDuplicatingIt() throws {
        let data = png(width: 7)
        store.ingestImage(data)
        let item = try XCTUnwrap(store.items.first)
        store.togglePin(item)
        let url = try XCTUnwrap(store.imageURL(for: item))
        try FileManager.default.removeItem(at: url)
        store.ingestImage(data)
        XCTAssertEqual(store.items.map(\.id), [item.id])
        XCTAssertTrue(store.items[0].isPinned)
        XCTAssertTrue(store.copy(store.items[0]))
        XCTAssertEqual(pasteboard.data(forType: .png), data)
    }

    func testFailedImageWriteDoesNotAddBrokenHistoryItem() throws {
        try FileManager.default.removeItem(at: dir)
        try Data().write(to: dir)
        store.ingestImage(png(width: 8))
        XCTAssertTrue(store.items.isEmpty)
    }

    func testCopyImageAndLinkUseTheirOriginalTypes() throws {
        let image = png(width: 7)
        store.ingestImage(image)
        XCTAssertTrue(store.copy(try XCTUnwrap(store.items.first)))
        XCTAssertEqual(pasteboard.data(forType: .png), image)
        let link = "https://example.com/hello"
        store.ingestText(link)
        XCTAssertEqual(store.items.first?.kind, .link)
        XCTAssertTrue(store.copy(try XCTUnwrap(store.items.first)))
        XCTAssertEqual(pasteboard.string(forType: .string), link)
    }

    func testExportWritesImagesAndText() throws {
        let data = png(width: 4)
        store.ingestImage(data, app: ("WeChat", nil))
        store.ingestText("hello", app: ("Notes", nil))
        let files = try ClipboardExporter.export(store.items, from: store, to: out, timeZone: utc)
        XCTAssertEqual(files.map(\.lastPathComponent), ["Notes 2027-01-15 08.00.00.txt", "WeChat 2027-01-15 08.00.00.png"])
        XCTAssertEqual(try String(contentsOf: files[0], encoding: .utf8), "hello")
        XCTAssertEqual(try Data(contentsOf: files[1]), data)
    }

    func testExportNumbersFilesCopiedInTheSameSecond() throws {
        for width in 4...6 { store.ingestImage(png(width: width), app: ("WeChat", nil)) }
        let files = try ClipboardExporter.export(store.items, from: store, to: out, timeZone: utc)
        XCTAssertEqual(files.map(\.lastPathComponent),
                       ["WeChat 2027-01-15 08.00.00.png", "WeChat 2027-01-15 08.00.00 2.png", "WeChat 2027-01-15 08.00.00 3.png"])
    }

    func testExportNeverReplacesAnExistingFile() throws {
        let existing = out.appendingPathComponent("Notes 2027-01-15 08.00.00.txt")
        try Data("mine".utf8).write(to: existing)
        store.ingestText("hello", app: ("Notes", nil))
        _ = try ClipboardExporter.export(store.items, from: store, to: out, timeZone: utc)
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "mine")
    }

    func testExportSkipsSecrets() throws {
        store.ingestText(secret)
        store.ingestText("hello")
        let files = try ClipboardExporter.export(store.items, from: store, to: out, timeZone: utc)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(try String(contentsOf: files[0], encoding: .utf8), "hello")
    }

    func testExportSkipsKeptSecretsToo() {
        store.ingestText(secret)
        store.keep(store.items[0])
        XCTAssertTrue(ClipboardExporter.exportable(store.items, in: store).isEmpty)
    }

    func testExportIncludesEntriesMarkedNotSecret() {
        store.ingestText(secret)
        store.markNotSecret(store.items[0])
        XCTAssertEqual(ClipboardExporter.exportable(store.items, in: store).count, 1)
    }

    func testStagedFilesForDragLeaveSecretsOut() throws {
        store.ingestText(secret)
        store.ingestImage(png(width: 4))
        let files = try ClipboardExporter.stage(store.items, from: store)
        XCTAssertEqual(files.map(\.pathExtension), ["png"])
        ClipboardExporter.clearStaging()
        XCTAssertFalse(FileManager.default.fileExists(atPath: files[0].path))
    }

    func testFileNameCannotEscapeTheFolder() {
        var item = ClipboardItem(id: UUID(), kind: .text, text: "x", date: date, isPinned: false, contentHash: "h")
        item.sourceApp = "../../evil/app"
        let name = ClipboardExporter.baseName(for: item, timeZone: utc)
        XCTAssertFalse(name.contains("/"))
        XCTAssertFalse(name.hasPrefix("."))
    }

    // MARK: Delete and undo

    func testUndoRestoresOrderAndImageFiles() throws {
        let data = png(width: 4)
        store.ingestText("first")
        store.ingestImage(data)
        store.ingestText("last")
        let image = store.items[1]
        let deletion = store.delete([image])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.imageURL(for: image)!.path))
        XCTAssertEqual(store.items.count, 2)
        store.restore(deletion)
        XCTAssertEqual(store.items.map(\.kind), [.text, .image, .text])
        XCTAssertEqual(try Data(contentsOf: store.imageURL(for: image)!), data)
    }

    func testUndoDoesNotPutASecretOnDisk() {
        store.ingestText(secret)
        let deletion = store.delete(store.items)
        store.restore(deletion)
        XCTAssertEqual(store.items.count, 1)
        XCTAssertTrue(store.items[0].isMemoryOnly)
        XCTAssertTrue(store.isMasked(store.items[0]))
        XCTAssertFalse(indexText().contains(secret))
    }

    func testUndoAfterExpiryDoesNotBringASecretBack() {
        store.ingestText(secret)
        let deletion = store.delete(store.items)
        date += ClipboardHistoryStore.secretLifetime + 1
        store.restore(deletion)
        XCTAssertTrue(store.items.isEmpty)
    }

    func testUndoDoesNotDuplicateSomethingCopiedAgain() {
        store.ingestText("same")
        let deletion = store.delete(store.items)
        store.ingestText("same")
        store.restore(deletion)
        XCTAssertEqual(store.items.count, 1)
    }

    // MARK: Re-use

    func testCopyingFromHistoryKeepsOrderAndDate() {
        store.ingestText("older")
        date += 60
        store.ingestText("newer")
        let before = store.items
        date += 60
        store.copy(store.items[1])
        XCTAssertEqual(store.items, before)
    }

    func testBulkPinLeavesMemoryOnlyEntriesUnpinned() {
        store.ingestText(secret)
        store.ingestText("note")
        store.setPinned(true, for: store.items)
        XCTAssertEqual(store.items.map(\.isPinned), [true, false])
    }

    // MARK: Focus, selection, sections

    private func item(_ text: String, daysAgo: Int = 0, pinned: Bool = false) -> ClipboardItem {
        ClipboardItem(id: UUID(), kind: .text, text: text, date: date.addingTimeInterval(TimeInterval(-86_400 * daysAgo)),
                      isPinned: pinned, contentHash: text)
    }

    func testFocusMovesAndStopsAtTheEnds() {
        let items = [item("a"), item("b"), item("c")]
        var state = ClipboardBrowserState()
        XCTAssertEqual(state.focusedItem(in: items)?.text, "a")
        state.moveFocus(by: 1, in: items)
        XCTAssertEqual(state.focusedItem(in: items)?.text, "b")
        state.moveFocus(by: 10, in: items)
        XCTAssertEqual(state.focusedItem(in: items)?.text, "c")
        state.moveFocus(by: -10, in: items)
        XCTAssertEqual(state.focusedItem(in: items)?.text, "a")
    }

    func testFocusFallsBackWhenTheFocusedRowDisappears() {
        let items = [item("a"), item("b")]
        let state = ClipboardBrowserState(focusedID: items[1].id)
        XCTAssertEqual(state.focusedItem(in: [items[0]])?.text, "a")
        XCTAssertNil(state.focusedItem(in: []))
    }

    func testKeyboardNavigationContinuesFromTheLastToggledRow() {
        let items = [item("a"), item("b"), item("c")]
        var state = ClipboardBrowserState()
        state.toggle(items[1].id)
        XCTAssertEqual(state.focusedID, items[1].id)
        state.moveFocus(by: 1, in: items)
        XCTAssertEqual(state.focusedID, items[2].id)
        XCTAssertEqual(state.selection, [items[1].id])
        state.toggle(items[1].id)
        XCTAssertEqual(state.focusedID, items[1].id)
        XCTAssertTrue(state.selection.isEmpty)
    }

    func testSelectionDropsRowsThatAreNoLongerVisible() {
        let items = [item("a"), item("b")]
        var state = ClipboardBrowserState()
        state.toggle(items[0].id)
        state.toggle(items[1].id)
        state.prune(to: [items[1]])
        XCTAssertEqual(state.selection, [items[1].id])
    }

    func testSectionsPutPinnedFirstThenDays() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let items = [item("p", daysAgo: 40, pinned: true), item("a"), item("b"), item("c", daysAgo: 1), item("d", daysAgo: 10)]
        let sections = ClipboardBrowserState.sections(for: items, now: date, calendar: calendar)
        XCTAssertEqual(sections.map(\.title), ["Pinned", "Today", "Yesterday", "Jan 5"])
        XCTAssertEqual(sections.map { $0.items.count }, [1, 2, 1, 1])
    }

    func testFilters() {
        let text = item("a")
        var link = item("https://example.com"); link.kind = .link
        var photo = item("x"); photo.kind = .image
        XCTAssertEqual([text, link, photo].filter(ClipboardFilter.photos.includes).map(\.kind), [.image])
        XCTAssertEqual([text, link, photo].filter(ClipboardFilter.links.includes).map(\.kind), [.link])
        XCTAssertEqual([text, link, photo].filter(ClipboardFilter.all.includes).count, 3)
    }
}
