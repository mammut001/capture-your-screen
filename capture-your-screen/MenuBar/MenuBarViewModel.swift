import Combine
import Foundation
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ImageIO

@MainActor
final class MenuBarViewModel: ObservableObject {
    @Published var historySections: [ScreenshotDaySection] = []
    /// Flattened header + item rows for the multi-day lazy history list.
    @Published private(set) var historyRows: [HistoryListRow] = []
    @Published var currentHotkeyDisplay: String = HotkeyConfiguration.default.displayString
    @Published var isCapturing: Bool = false
    @Published var errorMessage: String?
    @Published private(set) var historyToast: HistoryToast?

    @Published var visibleMonth: Date = Date()
    @Published var selectedDate: Date = Date()
    @Published var appliedDateFilter: Date? = nil

    @Published private(set) var permissionStatus: PermissionStatus = .notDetermined
    /// Mirrors store preview map so cards re-render without rebuilding day sections.
    @Published private(set) var thumbnailsByID: [String: NSImage] = [:]
    @Published private(set) var failedThumbnailIDs: Set<String> = []

    private let captureCoordinator: CaptureCoordinator
    private let screenshotStore: ScreenshotStore
    private let hotkeyManager: HotkeyManager
    private var cancellables = Set<AnyCancellable>()
    private let calendar = Calendar.current
    private var lastMembershipSignature: [String] = []
    /// Counts full section rebuilds (tests / diagnostics).
    private(set) var sectionRebuildCount = 0
    private var toastTask: Task<Void, Never>?

    @Published var selectedForBatch: Set<String> = []
    @Published var isBatchMode: Bool = false

    /// @AppStorage inside an ObservableObject doesn't publish, so pin toggles
    /// never re-rendered the list. Persist manually and publish instead.
    private static let pinnedIDsKey = "pinnedScreenshotIDs"
    @Published private(set) var pinnedIDs: Set<String> = Set(
        (UserDefaults.standard.string(forKey: MenuBarViewModel.pinnedIDsKey) ?? "")
            .split(separator: ",").map(String.init)
    )

    @AppStorage("firstWeekdayPreference") var firstWeekdayPreference: Int = 1
    @AppStorage("saveFormatPreference") var saveFormatPreference: SaveFormat = .png

    init(captureCoordinator: CaptureCoordinator, screenshotStore: ScreenshotStore, hotkeyManager: HotkeyManager) {
        self.captureCoordinator = captureCoordinator
        self.screenshotStore = screenshotStore
        self.hotkeyManager = hotkeyManager
        self.currentHotkeyDisplay = hotkeyManager.currentConfig.displayString
        self.permissionStatus = captureCoordinator.permissionStatus
        let today = Calendar.current.startOfDay(for: Date())
        self.selectedDate = today
        self.visibleMonth = Calendar.current.startOfMonth(for: today)

        hotkeyManager.$currentConfig
            .receive(on: RunLoop.main)
            .sink { [weak self] config in
                self?.currentHotkeyDisplay = config.displayString
            }
            .store(in: &cancellables)

        // Rebuild day sections only when the set of files changes — not per thumbnail.
        screenshotStore.$screenshots
            .receive(on: RunLoop.main)
            .sink { [weak self] records in
                self?.applyScreenshotMembership(records)
            }
            .store(in: &cancellables)

        screenshotStore.$failedThumbnailIDs.assign(to: &$failedThumbnailIDs)
        screenshotStore.$thumbnailsByID
            .receive(on: RunLoop.main)
            .sink { [weak self] thumbs in
                self?.thumbnailsByID = thumbs
            }
            .store(in: &cancellables)

        captureCoordinator.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                self?.isCapturing = (state == .capturing)
            }
            .store(in: &cancellables)

        captureCoordinator.$lastError
            .receive(on: RunLoop.main)
            .sink { [weak self] error in
                guard let error else { return }
                self?.showError(error.localizedDescription)
            }
            .store(in: &cancellables)

        captureCoordinator.$permissionStatus
            .receive(on: RunLoop.main)
            .sink { [weak self] status in
                self?.permissionStatus = status
            }
            .store(in: &cancellables)

        applyScreenshotMembership(screenshotStore.screenshots)
        thumbnailsByID = screenshotStore.thumbnailsByID
        checkMigration()
    }

    // MARK: - Thumbnail Loading

    func thumbnail(for item: ScreenshotHistoryItem) -> NSImage? {
        thumbnailsByID[item.id] ?? screenshotStore.thumbnail(for: item.id)
    }

    func loadThumbnailIfNeeded(for item: ScreenshotHistoryItem) {
        guard thumbnail(for: item) == nil else { return }
        screenshotStore.loadThumbnail(for: item.id)
    }

    // MARK: - Actions

    func startCapture() {
        refreshPermissionStatus()
        captureCoordinator.startCapture()
    }

    @discardableResult
    func refreshPermissionStatus() -> PermissionStatus {
        let status = captureCoordinator.refreshPermissionStatus()
        permissionStatus = status
        return status
    }

    func relaunchApp() {
        captureCoordinator.permissionManager.relaunchApp()
    }

    func openPermissionSettings() {
        captureCoordinator.permissionManager.openScreenRecordingSettings()
    }

    func openScreenshotFolder() {
        let folderURL: URL
        do {
            folderURL = try screenshotStore.resolver.accessFolder()
        } catch {
            showError(error.localizedDescription)
            return
        }

        // Reveal the newest capture so Finder lands where the user just was.
        if let latest = screenshotStore.screenshots.max(by: { $0.date < $1.date }),
           FileManager.default.fileExists(atPath: latest.url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([latest.url])
            return
        }

        let folderFormatter = DateFormatter()
        folderFormatter.dateFormat = "yyyy-MM-dd"
        folderFormatter.locale = Locale(identifier: "en_US_POSIX")
        let dateFolderName = folderFormatter.string(from: Date())
        let todayFolderURL = folderURL.appendingPathComponent(dateFolderName, isDirectory: true)
        let targetURL = FileManager.default.fileExists(atPath: todayFolderURL.path) ? todayFolderURL : folderURL

        if !FileManager.default.fileExists(atPath: targetURL.path) {
            do {
                try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: true)
            } catch {
                showError("Could not create folder: \(error.localizedDescription)")
                return
            }
        }

        NSWorkspace.shared.activateFileViewerSelecting([targetURL])
    }

    func copyScreenshot(_ item: ScreenshotHistoryItem) {
        Task {
            await copyScreenshotAsync(at: item.url)
        }
    }

    func copyLatestScreenshot(on date: Date) {
        guard let item = historySections.first(where: { Calendar.current.isDate($0.date, inSameDayAs: date) })?.items.first else {
            showError("Could not copy — file not found.")
            return
        }
        Task {
            await copyScreenshotAsync(at: item.url)
        }
    }

    private func showError(_ message: String) {
        errorMessage = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.errorMessage == message { self?.errorMessage = nil }
        }
    }

    func showInFinder(_ item: ScreenshotHistoryItem) {
        guard screenshotStore.resolver.isFileInScreenshotFolder(item.url) else {
            showError("File is not in the screenshots folder.")
            return
        }
        do {
            _ = try screenshotStore.resolver.accessFolder()
        } catch {
            showError(error.localizedDescription)
            return
        }
        guard FileManager.default.fileExists(atPath: item.url.path) else {
            showError("File not found.")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func openScreenshot(_ item: ScreenshotHistoryItem) {
        guard FileManager.default.fileExists(atPath: item.url.path) else {
            showError("File not found.")
            return
        }
        NSWorkspace.shared.open(item.url)
    }

    func deleteScreenshot(_ item: ScreenshotHistoryItem) {
        moveToTrash([item.id])
    }

    var hasValidFolder: Bool {
        screenshotStore.resolver.hasValidFolder
    }

    var screenshotFolderDisplay: String {
        guard screenshotStore.resolver.hasValidFolder,
              let url = screenshotStore.resolver.screenshotFolderURL else {
            return "No folder selected"
        }
        return url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    func chooseScreenshotFolder(startingAt startURL: URL? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose a folder to save screenshots.\nYou can point this to iCloud Drive or any other location."

        if let startURL {
            panel.directoryURL = startURL
        } else if let oldPath = screenshotStore.resolver.oldPathString {
            panel.directoryURL = URL(fileURLWithPath: oldPath)
        } else if let currentURL = screenshotStore.resolver.screenshotFolderURL {
            panel.directoryURL = currentURL
        } else {
            let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            panel.directoryURL = pictures
        }

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try screenshotStore.resolver.saveBookmark(for: url)
            clearDateFilter()
            screenshotStore.restartWatchingScreenshotFolder()
            objectWillChange.send()
        } catch {
            showError(error.localizedDescription)
        }
    }

    /// Opens the chooser at ~/Pictures/Screenshots (or ~/Pictures). The current bookmark is only
    /// replaced if the user confirms, so cancelling keeps the existing folder.
    func resetToDefaultFolder() {
        // Sandboxed `.picturesDirectory` points inside the app container, so
        // resolve the real home directory instead.
        let realHome = getpwuid(getuid()).flatMap { String(validatingUTF8: $0.pointee.pw_dir) }
            ?? NSHomeDirectory()
        let pictures = URL(fileURLWithPath: realHome).appendingPathComponent("Pictures", isDirectory: true)
        let suggested = pictures.appendingPathComponent("Screenshots", isDirectory: true)
        let start = FileManager.default.fileExists(atPath: suggested.path) ? suggested : pictures
        chooseScreenshotFolder(startingAt: start)
    }

    func refresh() async {
        await screenshotStore.refreshIfNeeded()
        applyScreenshotMembership(screenshotStore.screenshots)
    }

    func refreshIfNeeded() async {
        await screenshotStore.refreshIfNeeded()
        applyScreenshotMembership(screenshotStore.screenshots)
    }

    func forceRefresh() async {
        await screenshotStore.refreshHistory()
        applyScreenshotMembership(screenshotStore.screenshots)
    }

    // MARK: - Calendar / Date Filter

    func moveVisibleMonth(by delta: Int) {
        guard let newMonth = Calendar.current.date(byAdding: .month, value: delta, to: visibleMonth) else { return }
        visibleMonth = Calendar.current.startOfMonth(for: newMonth)
    }

    func selectDate(_ date: Date) {
        selectedDate = calendar.startOfDay(for: date)
        visibleMonth = calendar.startOfMonth(for: selectedDate)
    }

    func applySelectedDateFilter() {
        appliedDateFilter = calendar.startOfDay(for: selectedDate)
    }

    func applyDate(_ date: Date) {
        selectDate(date)
        applySelectedDateFilter()
    }

    func clearDateFilter() {
        appliedDateFilter = nil
        let today = calendar.startOfDay(for: Date())
        selectedDate = today
        visibleMonth = calendar.startOfMonth(for: today)
    }

    func selectToday() {
        let today = calendar.startOfDay(for: Date())
        selectedDate = today
        visibleMonth = calendar.startOfMonth(for: today)
    }

    func applyToday() {
        selectToday()
        applySelectedDateFilter()
    }

    func selectYesterday() {
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: Date()) else { return }
        selectedDate = calendar.startOfDay(for: yesterday)
        visibleMonth = calendar.startOfMonth(for: selectedDate)
    }

    func applyYesterday() {
        selectYesterday()
        applySelectedDateFilter()
    }

    var browsingByDate: Bool {
        appliedDateFilter != nil
    }

    var isTodayFiltered: Bool {
        guard let filter = appliedDateFilter else { return false }
        return calendar.isDateInToday(filter)
    }

    var isYesterdayFiltered: Bool {
        guard let filter = appliedDateFilter else { return false }
        return calendar.isDateInYesterday(filter)
    }

    var todayScreenshotCount: Int {
        let today = calendar.startOfDay(for: Date())
        return datesWithScreenshots[today] ?? 0
    }

    var yesterdayScreenshotCount: Int {
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: Date()) else { return 0 }
        return datesWithScreenshots[calendar.startOfDay(for: yesterday)] ?? 0
    }

    /// Sorted unique dates that contain screenshots, newest first.
    var recordedDays: [Date] {
        datesWithScreenshots.keys.sorted(by: >)
    }

    /// Day with screenshots chronologically before the active date filter.
    var previousRecordedDate: Date? {
        guard let current = appliedDateFilter else { return nil }
        return recordedDays.first(where: { $0 < current })
    }

    /// Day with screenshots chronologically after the active date filter.
    var nextRecordedDate: Date? {
        guard let current = appliedDateFilter else { return nil }
        return recordedDays.last(where: { $0 > current })
    }

    func selectPreviousRecordedDate() {
        if let prev = previousRecordedDate {
            applyDate(prev)
        }
    }

    func selectNextRecordedDate() {
        if let next = nextRecordedDate {
            applyDate(next)
        }
    }

    /// Reuses the prebuilt day sections so SwiftUI re-renders don't re-stat files.
    var filteredHistoryItems: [ScreenshotHistoryItem] {
        guard let filterDate = appliedDateFilter else {
            return historySections.flatMap(\.items)
        }
        return historySections.first(where: { calendar.isDate($0.date, inSameDayAs: filterDate) })?.items ?? []
    }

    func filteredHistoryItems(matching query: String) -> [ScreenshotHistoryItem] {
        let items = filteredHistoryItems
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return items }
        return items.filter { item in
            item.filename.lowercased().contains(trimmed) ||
            item.displayTime.lowercased().contains(trimmed)
        }
    }

    var datesWithScreenshots: [Date: Int] {
        Dictionary(uniqueKeysWithValues: historySections.map { ($0.date, $0.items.count) })
    }

    // MARK: - Internal

    /// Rebuilds day sections only when membership (ids/order) changes.
    func applyScreenshotMembership(_ records: [ScreenshotRecord]) {
        let signature = HistorySectionBuilder.membershipSignature(for: records)
        guard signature != lastMembershipSignature else { return }
        lastMembershipSignature = signature
        rebuildSections(from: records)
    }

    func rebuildSections() {
        rebuildSections(from: screenshotStore.screenshots)
        lastMembershipSignature = HistorySectionBuilder.membershipSignature(for: screenshotStore.screenshots)
    }

    private func rebuildSections(from records: [ScreenshotRecord]) {
        sectionRebuildCount += 1
        let sections = HistorySectionBuilder.sections(from: records, calendar: calendar)
        historySections = sections
        historyRows = HistorySectionBuilder.flatRows(from: sections)
    }

    func historyRows(matching query: String) -> [HistoryListRow] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return pinnedRows + historyRows
        }
        return HistorySectionBuilder.filteredRows(from: historySections, matching: query)
    }

    /// Pinned captures surface above the day list (newest first).
    private var pinnedRows: [HistoryListRow] {
        guard !pinnedIDs.isEmpty else { return [] }
        let pinned = historySections.flatMap(\.items).filter { pinnedIDs.contains($0.id) }
        guard !pinned.isEmpty else { return [] }
        return [.pinnedHeader(count: pinned.count)] + pinned.map { .pinnedItem($0) }
    }

    func updateHotkeyDisplay(_ display: String) {
        currentHotkeyDisplay = display
    }

    // MARK: - Migration

    private func checkMigration() {
        guard screenshotStore.resolver.hasOldPathData && !screenshotStore.resolver.hasMigrationBeenShown else { return }
        screenshotStore.resolver.markMigrationShown()

        guard let oldPath = screenshotStore.resolver.oldPathString else { return }
        let oldURL = URL(fileURLWithPath: oldPath)
        let exists = FileManager.default.fileExists(atPath: oldPath)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }

            let alert = NSAlert()
            alert.messageText = "Screenshot Folder Access Updated"
            if exists {
                alert.informativeText = "Your previous screenshot folder was \"\(oldPath)\".\n\nTo keep saving screenshots to this location, please confirm it in the folder selection dialog."
            } else {
                alert.informativeText = "Your previous screenshot folder \"\(oldPath)\" was not found.\n\nPlease choose a new folder to save screenshots."
            }
            alert.alertStyle = .informational
            alert.addButton(withTitle: "Select Folder")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)

            if alert.runModal() == .alertFirstButtonReturn {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.allowsMultipleSelection = false
                panel.canCreateDirectories = true
                panel.prompt = "Choose"
                panel.message = "Choose a folder to save screenshots."
                if exists {
                    panel.directoryURL = oldURL
                } else {
                    let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
                    panel.directoryURL = pictures
                }

                if panel.runModal() == .OK, let url = panel.url {
                    do {
                        try self.screenshotStore.resolver.saveBookmark(for: url)
                        self.screenshotStore.resolver.clearOldPathData()
                        self.screenshotStore.restartWatchingScreenshotFolder()
                        self.objectWillChange.send()
                    } catch {
                        self.showError(error.localizedDescription)
                    }
                }
            } else {
                self.screenshotStore.resolver.clearOldPathData()
            }
        }
    }

    private func copyScreenshotAsync(at url: URL) async {
        // Security scope must be opened on the bookmarked **root**, not the day subfolder.
        do {
            _ = try screenshotStore.resolver.accessFolder()
        } catch {
            showError(error.localizedDescription)
            return
        }

        guard screenshotStore.resolver.isFileInScreenshotFolder(url) else {
            showError("Could not copy — file is outside the screenshots folder.")
            return
        }

        guard let image = await Self.loadImageDataFromDisk(at: url) else {
            showError("Could not copy — file not found or unreadable.")
            return
        }

        guard writeImageDataToPasteboard(image.data, type: image.type) else {
            showError("Could not copy the screenshot to the clipboard.")
            return
        }
        showToast(.copiedScreenshot)
    }

    nonisolated static func loadImageDataFromDisk(at url: URL) async -> (data: Data, type: String)? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                // Check the actual representation before replacing the pasteboard.
                guard let data = try? Data(contentsOf: url),
                      let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let type = CGImageSourceGetType(source) as String?,
                      type == UTType.png.identifier || type == UTType.jpeg.identifier,
                      CGImageSourceGetCount(source) > 0,
                      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
                      CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: (data, type))
            }
        }
    }

    @discardableResult
    private func writeImageDataToPasteboard(_ data: Data, type: String) -> Bool {
        let pasteboard = NSPasteboard.general
        let item = NSPasteboardItem()
        guard item.setData(data, forType: NSPasteboard.PasteboardType(type)) else { return false }
        pasteboard.clearContents()
        let ok = pasteboard.writeObjects([item])
        ClipboardHistoryStore.noteOwnWrite(pasteboard)
        return ok
    }

    func flashCopyToast() { showToast(.copiedClipboardContent) }

    private func showToast(_ toast: HistoryToast) {
        toastTask?.cancel()
        withAnimation(.easeInOut(duration: 0.3)) {
            historyToast = toast
        }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.3)) {
                historyToast = nil
            }
        }
    }

    func toggleBatchMode() {
        isBatchMode.toggle()
        selectedForBatch.removeAll()
    }

    func visibleScreenshotIDs(matching query: String) -> Set<String> {
        Set(filteredHistoryItems(matching: query).lazy.map(\.id))
    }

    func selectAllVisible(_ ids: Set<String>) {
        selectedForBatch = ids
    }

    func retainVisibleSelection(_ ids: Set<String>) {
        guard !selectedForBatch.isSubset(of: ids) else { return }
        selectedForBatch.formIntersection(ids)
    }

    func exitBatchMode() {
        isBatchMode = false
        selectedForBatch.removeAll()
    }

    func toggleSelection(_ id: String) {
        if selectedForBatch.contains(id) {
            selectedForBatch.remove(id)
        } else {
            selectedForBatch.insert(id)
        }
    }

    func batchDelete(matching query: String) {
        // Recheck at action time in case the panel hasn't rendered a filter change yet.
        retainVisibleSelection(visibleScreenshotIDs(matching: query))
        guard !selectedForBatch.isEmpty else { return }
        let ids = selectedForBatch
        exitBatchMode()
        moveToTrash(ids)
    }

    private func moveToTrash(_ ids: Set<String>) {
        var moved = 0
        var failure: Error?
        for id in ids {
            do {
                try screenshotStore.delete(id: id)
                setPinned(id, false)
                moved += 1
            } catch {
                failure = error
            }
        }
        if moved > 0 {
            showToast(.movedToTrash(count: moved))
        }
        if let failure {
            showError(failure.localizedDescription)
        }
    }

    func togglePin(_ id: String) {
        setPinned(id, !pinnedIDs.contains(id))
    }

    func isPinned(_ id: String) -> Bool {
        pinnedIDs.contains(id)
    }

    private func setPinned(_ id: String, _ pinned: Bool) {
        guard pinnedIDs.contains(id) != pinned else { return }
        if pinned { pinnedIDs.insert(id) } else { pinnedIDs.remove(id) }
        UserDefaults.standard.set(pinnedIDs.sorted().joined(separator: ","), forKey: Self.pinnedIDsKey)
    }

    func exportHistoryToJSON() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "screenshot-history.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let records = screenshotStore.screenshots.map { record -> [String: Any] in
            var dict: [String: Any] = [
                "path": record.url.path,
                "filename": record.filename,
                "date": ISO8601DateFormatter().string(from: record.date),
            ]
            if let size = (try? FileManager.default.attributesOfItem(atPath: record.url.path)[.size] as? Int64) {
                dict["fileSizeBytes"] = size
            }
            return dict
        }

        let payload: [String: Any] = [
            "exportedAt": ISO8601DateFormatter().string(from: Date()),
            "count": records.count,
            "screenshots": records,
        ]

        do {
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url)
        } catch {
            showError(error.localizedDescription)
        }
    }
}

extension Calendar {
    func startOfMonth(for date: Date) -> Date {
        let components = dateComponents([.year, .month], from: date)
        return self.date(from: components) ?? date
    }
}
