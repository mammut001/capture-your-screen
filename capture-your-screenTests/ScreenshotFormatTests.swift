import XCTest
import AppKit
import UniformTypeIdentifiers
import Combine
@testable import capture_your_screen

@MainActor
final class ScreenshotFormatTests: XCTestCase {
    func testFailedPreviewCanRetryAfterImageIsRepaired() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ScreenshotStore(resolver: try makeResolver(for: root))
        defer { store.stopWatchingScreenshotFolder() }
        let folder = root.appendingPathComponent("2026-08-04")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Screenshot_2026-08-04_09-00-00_001.png")
        try Data().write(to: url)
        await store.refreshHistory()
        let id = try XCTUnwrap(store.screenshots.first?.id)
        let failed = expectation(description: "Preview marked unavailable")
        let failure = store.$failedThumbnailIDs.first { $0.contains(id) }.sink { _ in failed.fulfill() }
        defer { failure.cancel() }
        store.loadThumbnail(for: id)
        await fulfillment(of: [failed], timeout: 3)

        try XCTUnwrap(ScreenshotEncoding.pngData(from: makeSolidImage())).write(to: url)
        let loaded = expectation(description: "Repaired preview loaded")
        let success = store.$thumbnailsByID.first { $0[id] != nil }.sink { _ in loaded.fulfill() }
        defer { success.cancel() }
        store.loadThumbnail(for: id)
        await fulfillment(of: [loaded], timeout: 3)
        XCTAssertFalse(store.failedThumbnailIDs.contains(id))
    }

    func testHistoryCopyRejectsEmptyInvalidAndTruncatedImages() async throws {
        let url = temporaryDirectory().appendingPathExtension("png")
        defer { try? FileManager.default.removeItem(at: url) }
        let png = try XCTUnwrap(ScreenshotEncoding.pngData(from: makeSolidImage()))
        for data in [Data(), Data("not an image".utf8), Data(png.prefix(20))] {
            try data.write(to: url)
            let image = await MenuBarViewModel.loadImageDataFromDisk(at: url)
            XCTAssertNil(image)
        }
    }

    func testHistoryCopyUsesActualFormatAndPreservesOriginalBytes() async throws {
        let url = temporaryDirectory().appendingPathExtension("png")
        defer { try? FileManager.default.removeItem(at: url) }
        for format in SaveFormat.allCases {
            let data = try XCTUnwrap(ScreenshotEncoding.data(from: makeSolidImage(), format: format))
            try data.write(to: url)
            let image = await MenuBarViewModel.loadImageDataFromDisk(at: url)
            XCTAssertEqual(image?.data, data)
            XCTAssertEqual(image?.type, format == .png ? UTType.png.identifier : UTType.jpeg.identifier)
        }
    }

    func testJPEGPreferenceWritesJPEGAndPublishesMatchingRecord() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let resolver = try makeResolver(for: root)
        let store = ScreenshotStore(
            resolver: resolver,
            saveFormatProvider: { .jpeg }
        )
        defer { store.stopWatchingScreenshotFolder() }

        let record = try await store.save(makeSolidImage())
        let data = try Data(contentsOf: record.url)

        XCTAssertEqual(record.url.pathExtension, "jpg")
        XCTAssertEqual(Array(data.prefix(2)), [0xFF, 0xD8], "JPEG must start with its SOI marker")
        XCTAssertNotNil(NSImage(data: data))
        XCTAssertEqual(store.screenshots.map(\.id), [record.id])
        XCTAssertNotNil(store.thumbnail(for: record.id))
    }

    func testHistoryRefreshRecognizesPNGJPGAndJPEG() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let resolver = try makeResolver(for: root)
        let store = ScreenshotStore(resolver: resolver)
        defer { store.stopWatchingScreenshotFolder() }

        let dayFolder = root.appendingPathComponent("2026-08-04", isDirectory: true)
        try FileManager.default.createDirectory(at: dayFolder, withIntermediateDirectories: true)
        let names = [
            "Screenshot_2026-08-04_09-00-00_001.png",
            "Screenshot_2026-08-04_09-00-00_002.jpg",
            "Screenshot_2026-08-04_09-00-00_003.jpeg"
        ]
        for name in names {
            try Data([0x00]).write(to: dayFolder.appendingPathComponent(name))
        }
        try Data([0x00]).write(
            to: dayFolder.appendingPathComponent("Screenshot_2026-08-04_09-00-00_004.gif")
        )
        try FileManager.default.createDirectory(
            at: dayFolder.appendingPathComponent("Screenshot_2026-08-04_09-00-00_005.png"),
            withIntermediateDirectories: true
        )

        await store.refreshHistory()

        XCTAssertEqual(Set(store.screenshots.map { $0.url.pathExtension.lowercased() }), ["png", "jpg", "jpeg"])
        XCTAssertEqual(store.screenshots.count, 3)
    }

    func testSaveFormatPreferenceDefaultsSafely() {
        let suiteName = "ScreenshotFormatTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(SaveFormat.preferred(in: defaults), .png)
        defaults.set("jpeg", forKey: SaveFormat.preferenceKey)
        XCTAssertEqual(SaveFormat.preferred(in: defaults), .jpeg)
        defaults.set("unsupported", forKey: SaveFormat.preferenceKey)
        XCTAssertEqual(SaveFormat.preferred(in: defaults), .png)
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("cys-format-tests-\(UUID().uuidString)", isDirectory: true)
    }

    private func makeResolver(for root: URL) throws -> StorageResolver {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let storage = MockBookmarkStorage()
        let provider = MockBookmarkProvider()
        let bookmarkData = Data("format-test-bookmark".utf8)
        provider.onCreate = { _ in bookmarkData }
        provider.onResolve = { _ in (root, false) }

        let resolver = StorageResolver(
            defaults: storage,
            bookmarkProvider: provider,
            securityAccess: MockSecurityScopedAccess()
        )
        try resolver.saveBookmark(for: root)
        return resolver
    }

    private func makeSolidImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 64, height: 40))
        image.lockFocus()
        NSColor.systemPurple.setFill()
        NSRect(x: 0, y: 0, width: 64, height: 40).fill()
        image.unlockFocus()
        return image
    }
}
