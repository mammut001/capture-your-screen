import Foundation

/// Writes clipboard history entries out as ordinary files.
@MainActor
enum ClipboardExporter {
    /// Entries that may leave the app in bulk. Masked secrets never do.
    static func exportable(_ items: [ClipboardItem], in store: ClipboardHistoryStore) -> [ClipboardItem] {
        items.filter { !store.isMasked($0) }
    }

    struct Report {
        var files: [URL] = []
        var skipped = 0
        var failures: [(name: String, error: Error)] = []

        var summary: String {
            var message = files.count == 1 ? "Exported 1 item" : "Exported \(files.count) items"
            if skipped > 0 { message += skipped == 1 ? " · 1 secret skipped" : " · \(skipped) secrets skipped" }
            if !failures.isEmpty { message += " · \(failures.count) failed" }
            return message
        }
    }

    /// Continue after individual file errors so the user can see what succeeded.
    static func exportReport(_ items: [ClipboardItem], from store: ClipboardHistoryStore, to folder: URL,
                             timeZone: TimeZone = .current) -> Report {
        let fm = FileManager.default
        let eligible = exportable(items, in: store)
        var report = Report(skipped: items.count - eligible.count)
        for item in eligible {
            let ext = item.kind == .image ? "png" : "txt"
            let base = baseName(for: item, timeZone: timeZone)
            var url = folder.appendingPathComponent("\(base).\(ext)")
            var n = 2
            while fm.fileExists(atPath: url.path) {
                url = folder.appendingPathComponent("\(base) \(n).\(ext)")
                n += 1
            }
            do {
                let data: Data
                switch item.kind {
                case .image:
                    data = try store.imageData(for: item)
                case .text, .link:
                    guard let text = item.text else { throw CocoaError(.fileReadCorruptFile) }
                    data = Data(text.utf8)
                }
                try data.write(to: url, options: .withoutOverwriting)
                report.files.append(url)
            } catch {
                report.failures.append((url.lastPathComponent, error))
            }
        }
        return report
    }

    static func export(_ items: [ClipboardItem], from store: ClipboardHistoryStore, to folder: URL,
                       timeZone: TimeZone = .current) throws -> [URL] {
        let report = exportReport(items, from: store, to: folder, timeZone: timeZone)
        if let failure = report.failures.first { throw failure.error }
        return report.files
    }

    /// "WeChat 2026-12-17 14.32.05"
    static func baseName(for item: ClipboardItem, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        var source = (item.sourceApp ?? "Clipboard")
            .components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        if source.isEmpty || source.hasPrefix(".") { source = "Clipboard" }
        return "\(source.prefix(60)) \(formatter.string(from: item.date))"
    }

    // MARK: Staging for drag and multi-item copy

    private static var stagingRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ClipboardExport", isDirectory: true)
    }

    /// Writes the entries into a fresh temporary folder, for handing to another app
    /// by drag or on the pasteboard.
    static func stageReport(_ items: [ClipboardItem], from store: ClipboardHistoryStore,
                            allowPartial: Bool) throws -> Report {
        let folder = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let report = exportReport(items, from: store, to: folder)
        if report.files.isEmpty || (!allowPartial && !report.failures.isEmpty) {
            try? FileManager.default.removeItem(at: folder)
            if let failure = report.failures.first { throw failure.error }
        }
        return report
    }

    static func stage(_ items: [ClipboardItem], from store: ClipboardHistoryStore) throws -> [URL] {
        try stageReport(items, from: store, allowPartial: false).files
    }

    /// Removes files staged by earlier runs. Call at launch.
    static func clearStaging() {
        try? FileManager.default.removeItem(at: stagingRoot)
    }
}
