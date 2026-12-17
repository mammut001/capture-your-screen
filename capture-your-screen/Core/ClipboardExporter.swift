import Foundation

/// Writes clipboard history entries out as ordinary files.
@MainActor
enum ClipboardExporter {
    /// Entries that may leave the app in bulk. Masked secrets never do.
    static func exportable(_ items: [ClipboardItem], in store: ClipboardHistoryStore) -> [ClipboardItem] {
        items.filter { !store.isMasked($0) }
    }

    /// Writes each exportable entry into `folder` and returns the created files.
    /// Existing files are never replaced; a number is appended to the name instead.
    static func export(_ items: [ClipboardItem], from store: ClipboardHistoryStore, to folder: URL,
                       timeZone: TimeZone = .current) throws -> [URL] {
        let fm = FileManager.default
        var written: [URL] = []
        for item in exportable(items, in: store) {
            let data: Data
            let ext: String
            switch item.kind {
            case .image:
                guard let source = store.imageURL(for: item), let bytes = try? Data(contentsOf: source) else { continue }
                data = bytes
                ext = "png"
            case .text, .link:
                data = Data((item.text ?? "").utf8)
                ext = "txt"
            }

            let base = baseName(for: item, timeZone: timeZone)
            var url = folder.appendingPathComponent("\(base).\(ext)")
            var n = 2
            while fm.fileExists(atPath: url.path) {
                url = folder.appendingPathComponent("\(base) \(n).\(ext)")
                n += 1
            }
            try data.write(to: url, options: .withoutOverwriting)
            written.append(url)
        }
        return written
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
    static func stage(_ items: [ClipboardItem], from store: ClipboardHistoryStore) throws -> [URL] {
        let folder = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try export(items, from: store, to: folder)
    }

    /// Removes files staged by earlier runs. Call at launch.
    static func clearStaging() {
        try? FileManager.default.removeItem(at: stagingRoot)
    }
}
