import Combine
import Foundation
import AppKit
import CoreGraphics
import ImageIO

struct ScreenshotRecord: Identifiable, Hashable {
    let id: String
    let url: URL
    let date: Date

    var filename: String { url.lastPathComponent }

    nonisolated init(url: URL, date: Date) {
        let standardizedURL = url.standardizedFileURL
        self.id = standardizedURL.path
        self.url = standardizedURL
        self.date = date
    }

    func hash(into hasher: inout Hasher) { hasher.combine(url.standardizedFileURL.path) }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.url.standardizedFileURL.path == rhs.url.standardizedFileURL.path
    }
}

@MainActor
final class ScreenshotStore: ObservableObject {
    /// Metadata-only list (ids/urls/dates). Thumbnail pixels live in `thumbnailsByID`.
    @Published private(set) var screenshots: [ScreenshotRecord] = []
    /// Lazy preview images keyed by record id (standardized path).
    @Published private(set) var thumbnailsByID: [String: NSImage] = [:]
    @Published private(set) var failedThumbnailIDs: Set<String> = []

    let resolver: StorageResolver
    private let saveFormatProvider: @MainActor () -> SaveFormat
    private let historyLoader: (@MainActor (URL) async -> [ScreenshotRecord])?
    private let folderWatcher = FolderWatcher()
    private var scheduledRefreshTask: Task<Void, Never>?
    private let refreshInterval: TimeInterval = 1.5
    private var hasLoadedHistory = false
    private var lastRefreshAt: Date?
    private var historyRevision = UUID()
    private var pendingHistoryRevision: UUID?

    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss_SSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// Max concurrent disk→thumbnail jobs (visible cards still request lazily).
    private let maxConcurrentThumbnailLoads = 3
    private var activeThumbnailLoads = 0
    private var pendingThumbnailIDs: [String] = []

    init(
        resolver: StorageResolver? = nil,
        saveFormatProvider: @escaping @MainActor () -> SaveFormat = {
            SaveFormat.preferred()
        },
        historyLoader: (@MainActor (URL) async -> [ScreenshotRecord])? = nil
    ) {
        self.resolver = resolver ?? StorageResolver()
        self.saveFormatProvider = saveFormatProvider
        self.historyLoader = historyLoader
        folderWatcher.onChange = { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleRefreshHistory()
            }
        }
    }

    // MARK: - Save

    func save(_ image: NSImage) async throws -> ScreenshotRecord {
        let folderURL = try resolver.prepareFolder()

        let now = Date()

        let folderFormatter = DateFormatter()
        folderFormatter.dateFormat = "yyyy-MM-dd"
        let dateFolderName = folderFormatter.string(from: now)
        let dateFolderURL = folderURL.appendingPathComponent(dateFolderName, isDirectory: true)

        try FileManager.default.createDirectory(at: dateFolderURL, withIntermediateDirectories: true)

        let format = saveFormatProvider()
        let filename = "Screenshot_\(dateFormatter.string(from: now)).\(format.fileExtension)"
        let fileURL = dateFolderURL.appendingPathComponent(filename)

        guard let encodedData = ScreenshotEncoding.data(from: image, format: format) else {
            throw StorageError.imageEncodingFailed
        }

        try await Task.detached(priority: .userInitiated) {
            try encodedData.write(to: fileURL, options: .atomic)
        }.value

        let thumbnail = await Task.detached(priority: .utility) {
            Self.makeThumbnailStatic(from: image)
        }.value

        let record = ScreenshotRecord(url: fileURL, date: now)
        // Saving may finish after the user switches folders. The file remains
        // saved in its original destination, but must not enter another folder's history.
        guard resolver.screenshotFolderURL?.standardizedFileURL == folderURL.standardizedFileURL else {
            return record
        }
        invalidateScanAfterLocalMutation()
        let key = thumbnailCacheKey(for: record.url)
        publishThumbnail(thumbnail, forKey: key)
        // A directory refresh can already have discovered the newly written file.
        screenshots = (screenshots.filter { $0.id != record.id } + [record])
            .sorted { $0.date > $1.date }
        startWatchingScreenshotFolder()
        return record
    }

    private struct ThumbnailTask {
        let id: UUID
        let task: Task<Void, Never>
    }

    private var thumbnailTasks: [String: ThumbnailTask] = [:]

    // MARK: - Cache Key

    private func thumbnailCacheKey(for url: URL) -> String {
        url.standardizedFileURL.path
    }

    func thumbnail(for id: String) -> NSImage? {
        thumbnailsByID[id]
    }

    // MARK: - Lazy Thumbnail Loading

    func loadThumbnail(for id: String) {
        guard let record = screenshots.first(where: { $0.id == id }) else {
            return
        }
        let key = thumbnailCacheKey(for: record.url)

        if thumbnailsByID[key] != nil {
            return
        }

        guard thumbnailTasks[key] == nil else {
            return
        }

        // Always open the bookmark **root**, never the date subfolder.
        guard resolver.ensureFolderAccess() else {
            failedThumbnailIDs.insert(key)
            return
        }

        if activeThumbnailLoads >= maxConcurrentThumbnailLoads {
            if !pendingThumbnailIDs.contains(id) {
                pendingThumbnailIDs.append(id)
            }
            return
        }

        startThumbnailTask(for: record, key: key)
    }

    private func startThumbnailTask(for record: ScreenshotRecord, key: String) {
        activeThumbnailLoads += 1
        let fileURL = record.url
        let taskID = UUID()
        let task = Task { @MainActor [weak self, fileURL, key, taskID] in
            let thumbnail = await Task.detached(priority: .utility) {
                Self.loadThumbnailFromDisk(at: fileURL)
            }.value

            guard let self else { return }
            guard self.thumbnailTasks[key]?.id == taskID else {
                // This task was cancelled/replaced while disk I/O was in flight.
                // Never let its late completion consume the replacement's slot.
                return
            }
            guard !Task.isCancelled else {
                self.finishThumbnailTaskSlot(forKey: key, taskID: taskID)
                return
            }
            if let thumbnail {
                self.finishThumbnailLoad(cacheKey: key, thumbnail: thumbnail, taskID: taskID)
            } else {
                self.failedThumbnailIDs.insert(key)
                self.finishThumbnailTaskSlot(forKey: key, taskID: taskID)
            }
        }

        thumbnailTasks[key] = ThumbnailTask(id: taskID, task: task)
    }

    /// Updates only the thumbnail map — never rewrites `screenshots`.
    private func publishThumbnail(_ thumbnail: NSImage, forKey key: String) {
        if failedThumbnailIDs.contains(key) { failedThumbnailIDs.remove(key) }
        if thumbnailsByID[key] === thumbnail { return }
        thumbnailsByID = HistorySectionBuilder.applyingThumbnail(thumbnail, for: key, to: thumbnailsByID)
    }

    private func finishThumbnailLoad(cacheKey key: String, thumbnail: NSImage, taskID: UUID) {
        publishThumbnail(thumbnail, forKey: key)
        finishThumbnailTaskSlot(forKey: key, taskID: taskID)
    }

    private func finishThumbnailTaskSlot(forKey key: String, taskID: UUID) {
        guard thumbnailTasks[key]?.id == taskID else { return }
        thumbnailTasks[key] = nil
        activeThumbnailLoads = max(0, activeThumbnailLoads - 1)
        drainPendingThumbnailLoads()
    }

    private func clearThumbnailTask(forKey key: String) {
        guard let thumbnailTask = thumbnailTasks[key] else { return }
        thumbnailTask.task.cancel()
        thumbnailTasks[key] = nil
        activeThumbnailLoads = max(0, activeThumbnailLoads - 1)
        pendingThumbnailIDs.removeAll { id in
            screenshots.first(where: { $0.id == id }).map { thumbnailCacheKey(for: $0.url) } == key
        }
    }

    private func cancelAllThumbnailTasks() {
        for thumbnailTask in thumbnailTasks.values {
            thumbnailTask.task.cancel()
        }
        thumbnailTasks.removeAll()
        failedThumbnailIDs = []
        pendingThumbnailIDs.removeAll()
        activeThumbnailLoads = 0
    }

    private func drainPendingThumbnailLoads() {
        while activeThumbnailLoads < maxConcurrentThumbnailLoads, !pendingThumbnailIDs.isEmpty {
            let nextID = pendingThumbnailIDs.removeFirst()
            guard let record = screenshots.first(where: { $0.id == nextID }) else { continue }
            let key = thumbnailCacheKey(for: record.url)
            if thumbnailsByID[key] != nil { continue }
            if thumbnailTasks[key] != nil { continue }
            startThumbnailTask(for: record, key: key)
        }
    }

    // MARK: - History

    func refreshHistory() async {
        guard !Task.isCancelled else { return }
        let revision = UUID()
        historyRevision = revision
        pendingHistoryRevision = revision
        // A cancelled/superseded scan must not make an old list look freshly loaded.
        lastRefreshAt = nil
        defer {
            if pendingHistoryRevision == revision {
                pendingHistoryRevision = nil
            }
        }

        let folderURL: URL
        do {
            folderURL = try resolver.accessFolder()
        } catch {
            cancelAllThumbnailTasks()
            screenshots = []
            thumbnailsByID = [:]
            hasLoadedHistory = true
            folderWatcher.stop()
            return
        }

        let fm = FileManager.default

        guard fm.fileExists(atPath: folderURL.path) else {
            cancelAllThumbnailTasks()
            screenshots = []
            thumbnailsByID = [:]
            hasLoadedHistory = true
            folderWatcher.stop()
            return
        }

        let records: [ScreenshotRecord]
        if let historyLoader {
            records = await historyLoader(folderURL)
        } else {
            records = await Task.detached(priority: .utility) {
                Self.readHistory(in: folderURL)
            }.value
        }

        // Detached scans outlive cancellation and can return out of order. A
        // newer scan, local save/delete, or folder switch owns the current list.
        guard !Task.isCancelled,
              historyRevision == revision,
              resolver.screenshotFolderURL?.standardizedFileURL == folderURL.standardizedFileURL else {
            return
        }

        let activeKeys = Set(records.map { thumbnailCacheKey(for: $0.url) })
        // Visible tiles may never receive another onAppear after a refresh.
        // Keep their in-flight work and discard only requests for removed files.
        for key in thumbnailTasks.keys where !activeKeys.contains(key) {
            clearThumbnailTask(forKey: key)
        }
        pendingThumbnailIDs.removeAll { !activeKeys.contains($0) }
        if !failedThumbnailIDs.isSubset(of: activeKeys) {
            failedThumbnailIDs.formIntersection(activeKeys)
        }
        let pruned = thumbnailsByID.filter { activeKeys.contains($0.key) }
        if pruned.count != thumbnailsByID.count {
            thumbnailsByID = pruned
        }

        // Only republish list when membership/order changes — not when thumbnails change.
        if !HistorySectionBuilder.membershipEquals(screenshots, records) {
            screenshots = records
        }
        drainPendingThumbnailLoads()
        hasLoadedHistory = true
        lastRefreshAt = Date()
        startWatchingScreenshotFolder(forceRestart: true)
    }

    private nonisolated static func readHistory(in folderURL: URL) -> [ScreenshotRecord] {
        let fm = FileManager.default
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss_SSS"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        var foundURLs: [URL] = []
        let enumerator = fm.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )

        while let url = enumerator?.nextObject() as? URL {
            if SaveFormat.supportedFileExtensions.contains(url.pathExtension.lowercased()),
               (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                foundURLs.append(url)
            }
        }

        return foundURLs.compactMap { url in
            let filename = url.deletingPathExtension().lastPathComponent
            guard filename.hasPrefix("Screenshot_") else { return nil }
            let datePart = String(filename.dropFirst("Screenshot_".count))
            guard let date = formatter.date(from: datePart) else { return nil }
            return ScreenshotRecord(url: url, date: date)
        }
        .sorted { $0.date > $1.date }
    }

    func refreshIfNeeded() async {
        guard hasLoadedHistory,
              let lastRefreshAt,
              Date().timeIntervalSince(lastRefreshAt) < refreshInterval else {
            await refreshHistory()
            return
        }
    }

    func refreshHistoryIfNeeded(maxAge: TimeInterval = 5) async {
        guard hasLoadedHistory,
              let lastRefreshAt,
              Date().timeIntervalSince(lastRefreshAt) < maxAge else {
            await refreshHistory()
            return
        }
    }

    func startWatchingScreenshotFolder(forceRestart: Bool = false) {
        guard let folderURL = try? resolver.accessFolder() else { return }
        let root = folderURL.standardizedFileURL

        if !forceRestart,
           folderWatcher.isWatching,
           folderWatcher.watchedFolderURL == root {
            return
        }

        folderWatcher.start(watching: root)
    }

    func restartWatchingScreenshotFolder() {
        historyRevision = UUID()
        hasLoadedHistory = false
        lastRefreshAt = nil
        cancelAllThumbnailTasks()
        screenshots = []
        thumbnailsByID = [:]
        scheduledRefreshTask?.cancel()
        scheduledRefreshTask = nil
        folderWatcher.stop()
        startWatchingScreenshotFolder(forceRestart: true)
        scheduleRefreshHistory(immediate: true)
    }

    func stopWatchingScreenshotFolder() {
        historyRevision = UUID()
        lastRefreshAt = nil
        scheduledRefreshTask?.cancel()
        scheduledRefreshTask = nil
        folderWatcher.stop()
    }

    private func scheduleRefreshHistory(immediate: Bool = false) {
        scheduledRefreshTask?.cancel()

        let delayNanoseconds: UInt64 = immediate ? 0 : 300_000_000
        scheduledRefreshTask = Task { [weak self] in
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            guard !Task.isCancelled else { return }
            await self?.refreshHistory()
        }
    }

    private func invalidateScanAfterLocalMutation() {
        historyRevision = UUID()
        guard pendingHistoryRevision != nil else { return }
        // A stale scan may contain older files not yet visible in the list.
        // Replace it with a fresh scan instead of losing that initial history.
        lastRefreshAt = nil
        scheduleRefreshHistory(immediate: true)
    }

    // MARK: - Actions

    func copyToClipboard(id: String) throws {
        guard let record = screenshots.first(where: { $0.id == id }) else {
            throw StorageError.fileNotFound
        }
        guard resolver.isFileInScreenshotFolder(record.url) else {
            throw StorageError.fileNotInScreenshotDirectory
        }
        _ = try resolver.accessFolder()
        guard let image = NSImage(contentsOf: record.url) else {
            throw StorageError.fileReadFailed(CocoaError(.fileReadUnknown))
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
        ClipboardHistoryStore.noteOwnWrite(pasteboard)
    }

    func delete(id: String) throws {
        guard let record = screenshots.first(where: { $0.id == id }) else {
            throw StorageError.fileNotFound
        }
        guard resolver.isFileInScreenshotFolder(record.url) else {
            throw StorageError.fileNotInScreenshotDirectory
        }
        _ = try resolver.accessFolder()
        let key = thumbnailCacheKey(for: record.url)

        // Update the visible state only after the file operation succeeds.
        // Move to Trash so accidental history deletions can be recovered.
        try FileManager.default.trashItem(at: record.url, resultingItemURL: nil)
        invalidateScanAfterLocalMutation()
        clearThumbnailTask(forKey: key)
        failedThumbnailIDs.remove(key)
        var nextThumbs = thumbnailsByID
        nextThumbs.removeValue(forKey: key)
        thumbnailsByID = nextThumbs

        screenshots.removeAll { thumbnailCacheKey(for: $0.url) == key }
        drainPendingThumbnailLoads()
    }

    // MARK: - Test / internal hooks

    /// Installs a metadata-only list without touching thumbnails (unit tests).
    func replaceScreenshotsForTesting(_ records: [ScreenshotRecord]) {
        screenshots = records
    }

    /// Applies one thumbnail the same way production load completion does (unit tests).
    func applyThumbnailForTesting(_ image: NSImage, id: String) {
        publishThumbnail(image, forKey: id)
    }

    var screenshotsPublishCountForTesting: Int { _screenshotsPublishCount }
    var thumbnailsPublishCountForTesting: Int { _thumbnailsPublishCount }

    private var _screenshotsPublishCount = 0
    private var _thumbnailsPublishCount = 0
    private var didInstallPublishCounters = false

    func installPublishCountersForTesting() {
        guard !didInstallPublishCounters else { return }
        didInstallPublishCounters = true
        $screenshots
            .sink { [weak self] _ in self?._screenshotsPublishCount += 1 }
            .store(in: &testingCancellables)
        $thumbnailsByID
            .sink { [weak self] _ in self?._thumbnailsPublishCount += 1 }
            .store(in: &testingCancellables)
        // Reset after initial subscription emissions.
        _screenshotsPublishCount = 0
        _thumbnailsPublishCount = 0
    }

    private var testingCancellables = Set<AnyCancellable>()

    // MARK: - Helpers

    /// ImageIO thumbnail — avoids decoding full-resolution PNG on the main actor.
    nonisolated static func loadThumbnailFromDisk(at url: URL, maxPixelSize: CGFloat = 420) -> NSImage? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(max(1, maxPixelSize)),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    nonisolated static func makeThumbnailStatic(from image: NSImage) -> NSImage {
        let targetWidth = 420
        let targetHeight = 240
        let targetSize = NSSize(width: targetWidth, height: targetHeight)
        let fit = aspectFitRect(for: image.size, in: NSRect(origin: .zero, size: targetSize))

        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return image
        }

        guard let cgContext = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: targetWidth * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }

        // Clear to transparent
        cgContext.clear(CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))

        // CoreGraphics origin is bottom-left; flip the fit rect vertically
        let flippedRect = CGRect(
            x: fit.origin.x,
            y: CGFloat(targetHeight) - fit.origin.y - fit.height,
            width: fit.width,
            height: fit.height
        )
        cgContext.draw(cgImage, in: flippedRect)

        guard let resultImage = cgContext.makeImage() else {
            return image
        }

        return NSImage(cgImage: resultImage, size: targetSize)
    }

    nonisolated private static func aspectFitRect(for sourceSize: NSSize, in bounds: NSRect) -> NSRect {
        guard sourceSize.width > 0, sourceSize.height > 0 else { return bounds }

        let widthRatio = bounds.width / sourceSize.width
        let heightRatio = bounds.height / sourceSize.height
        let scale = min(widthRatio, heightRatio)

        let drawSize = NSSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
        let origin = NSPoint(
            x: bounds.midX - (drawSize.width / 2),
            y: bounds.midY - (drawSize.height / 2)
        )
        return NSRect(origin: origin, size: drawSize)
    }
}
