import AppKit
import Combine
import CryptoKit

/// One remembered clipboard entry. Images live as PNG files next to the index.
///
/// Fields added after 1.5.0 must be optional: an index written by an older
/// version has to keep decoding.
struct ClipboardItem: Identifiable, Codable, Equatable {
    enum Kind: String, Codable { case text, link, image }

    let id: UUID
    var kind: Kind
    var text: String?
    var imageFile: String?
    var imageSize: CGSize?
    var sourceApp: String?
    var sourceBundleID: String?
    var date: Date
    var isPinned: Bool
    let contentHash: String
    /// The user chose to keep this even though it looks like a secret.
    var isKept: Bool?
    /// The user said the detector was wrong about this one.
    var isNotSecret: Bool?
    /// Set on entries that live in memory only and disappear at this time.
    var expiresAt: Date?

    var isMemoryOnly: Bool { expiresAt != nil }
}

/// Entries removed from history, held in memory so the removal can be undone.
struct ClipboardDeletion {
    fileprivate let entries: [(index: Int, item: ClipboardItem, image: Data?, finding: ClipboardSecretDetector.Finding?)]
    var count: Int { entries.count }
}

/// An app whose copies are never recorded.
struct ClipboardExcludedApp: Codable, Equatable, Identifiable {
    let bundleID: String
    let name: String
    var id: String { bundleID }

    static let defaults: [ClipboardExcludedApp] = [
        .init(bundleID: "com.apple.Passwords", name: "Passwords"),
        .init(bundleID: "com.apple.keychainaccess", name: "Keychain Access"),
        .init(bundleID: "com.1password.1password", name: "1Password"),
        .init(bundleID: "com.agilebits.onepassword7", name: "1Password 7"),
        .init(bundleID: "com.bitwarden.desktop", name: "Bitwarden"),
    ]
}

/// Opt-in clipboard history that lives beside screenshot history.
///
/// Detection polls `changeCount`, which never triggers macOS's paste-privacy
/// prompt; contents are only read after a change, and only while enabled.
/// Our own writes (copying a screenshot, re-copying an entry) are skipped so
/// screenshots don't appear twice.
///
/// Text that looks like a credential is held in memory only, for
/// `secretLifetime`, unless the user keeps it. See `ClipboardSecretDetector`.
@MainActor
final class ClipboardHistoryStore: ObservableObject {
    static let shared = ClipboardHistoryStore()

    static let enabledKey = "clipboardHistoryEnabled"
    static let limitKey = "clipboardHistoryLimit"
    static let pausedKey = "clipboardHistoryPaused"
    static let hideSecretsKey = "clipboardHistoryHideSecrets"
    static let excludedAppsKey = "clipboardHistoryExcludedApps"
    static let maxTextLength = 50_000
    static let secretLifetime: TimeInterval = 10 * 60

    /// Marker from nspasteboard.org asking clipboard managers not to record the contents.
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    @Published private(set) var items: [ClipboardItem] = []
    @Published var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            isEnabled ? start() : stop()
        }
    }
    @Published var isPaused: Bool {
        didSet { defaults.set(isPaused, forKey: Self.pausedKey) }
    }
    @Published var hidesSecrets: Bool {
        didSet { defaults.set(hidesSecrets, forKey: Self.hideSecretsKey) }
    }
    @Published var excludedApps: [ClipboardExcludedApp] {
        didSet { defaults.set(try? JSONEncoder().encode(excludedApps), forKey: Self.excludedAppsKey) }
    }
    @Published var limit: Int {
        didSet {
            defaults.set(limit, forKey: Self.limitKey)
            trim(); save()
        }
    }
    /// True when macOS is set to deny this app clipboard access.
    @Published private(set) var accessDenied = false
    /// The user put off reviewing old secret-looking entries until the next launch.
    @Published var secretReviewDismissed = false

    private let pasteboard: NSPasteboard
    private let directory: URL
    private let defaults: UserDefaults
    private let now: () -> Date
    private let frontmostApp: () -> (name: String?, bundleID: String?)
    private var timer: Timer?
    private var expiryTimer: Timer?
    private var lastChangeCount: Int
    private var ignoredChangeCount: Int?
    /// Frontmost app as of the previous poll, to catch "copy, then switch away at once".
    private var previousFrontmostBundleID: String?
    /// Detector results by entry id, so list rendering doesn't rescan text.
    private var findings: [UUID: ClipboardSecretDetector.Finding] = [:]

    init(pasteboard: NSPasteboard = .general,
         directory: URL? = nil,
         defaults: UserDefaults = .standard,
         now: @escaping () -> Date = Date.init,
         frontmostApp: @escaping () -> (name: String?, bundleID: String?) = {
             let app = NSWorkspace.shared.frontmostApplication
             return (app?.localizedName, app?.bundleIdentifier)
         }) {
        self.pasteboard = pasteboard
        self.directory = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClipboardHistory", isDirectory: true)
        self.defaults = defaults
        self.now = now
        self.frontmostApp = frontmostApp
        self.lastChangeCount = pasteboard.changeCount
        self.isEnabled = defaults.bool(forKey: Self.enabledKey)
        self.isPaused = defaults.bool(forKey: Self.pausedKey)
        self.hidesSecrets = defaults.object(forKey: Self.hideSecretsKey) as? Bool ?? true
        self.excludedApps = defaults.data(forKey: Self.excludedAppsKey)
            .flatMap { try? JSONDecoder().decode([ClipboardExcludedApp].self, from: $0) }
            ?? ClipboardExcludedApp.defaults
        let storedLimit = defaults.integer(forKey: Self.limitKey)
        self.limit = storedLimit > 0 ? storedLimit : 200
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        load()
        if isEnabled { start() }
    }

    // MARK: Monitoring

    private func start() {
        guard timer == nil else { return }
        lastChangeCount = pasteboard.changeCount  // don't import what was there before enabling
        let timer = Timer(timeInterval: 0.6, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }  // scheduled on the main run loop
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Call right after this app writes to the pasteboard.
    static func noteOwnWrite(_ pasteboard: NSPasteboard = .general) {
        shared.ignoredChangeCount = pasteboard.changeCount
    }

    func poll() {
        guard isEnabled else { return }
        let app = frontmostApp()
        let previousBundleID = previousFrontmostBundleID
        previousFrontmostBundleID = app.bundleID

        let count = pasteboard.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count
        if count == ignoredChangeCount || isPaused { return }

        if #available(macOS 15.4, *) {
            accessDenied = pasteboard.accessBehavior == .alwaysDeny
        }
        guard !accessDenied else { return }

        // `types` is metadata and does not prompt; honour the nspasteboard.org
        // conventions password managers use to hide secrets.
        let types = Set(pasteboard.types ?? [])
        let skip = [Self.concealedType,
                    NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
                    NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")]
        if skip.contains(where: types.contains) { return }

        let excluded = Set(excludedApps.map(\.bundleID))
        if [app.bundleID, previousBundleID].contains(where: { $0.map(excluded.contains) ?? false }) { return }

        let hasPicture = types.contains(.png) || types.contains(.tiff)
        if hasPicture, let text = textAccompanyingPicture(types: types) {
            ingestText(text, app: app)
        } else if hasPicture, let image = readImage() {
            ingestImage(image, app: app)
        } else if let string = pasteboard.string(forType: .string) {
            ingestText(string, app: app)
        }
    }

    /// Spreadsheets and word processors add a rendered picture of the selection
    /// next to its text. For those, the text is what was copied.
    private func textAccompanyingPicture(types: Set<NSPasteboard.PasteboardType>) -> String? {
        guard types.contains(.string) else { return nil }
        var isDocumentContent = types.contains(.tabularText) || types.contains(.rtf)
        if !isDocumentContent, types.contains(.html),
           let html = pasteboard.string(forType: .html) {
            isDocumentContent = html.range(of: "<table", options: .caseInsensitive) != nil
        }
        guard isDocumentContent, let string = pasteboard.string(forType: .string) else { return nil }
        // A picture copied out of a document leaves only U+FFFC placeholders behind.
        let visible = string.replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return visible.isEmpty ? nil : string
    }

    private func readImage() -> Data? {
        if let png = pasteboard.data(forType: .png) { return png }
        guard let tiff = pasteboard.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: Ingest

    func ingestText(_ raw: String, app: (name: String?, bundleID: String?) = (nil, nil)) {
        let text = String(raw.prefix(Self.maxTextLength))
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let hash = Self.hash(Data(text.utf8))
        let isLink = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)).map {
            ($0.scheme == "http" || $0.scheme == "https") && !text.contains(" ")
        } ?? false
        var item = ClipboardItem(id: UUID(), kind: isLink ? .link : .text, text: text, imageFile: nil, imageSize: nil,
                                 sourceApp: app.name, sourceBundleID: app.bundleID,
                                 date: now(), isPinned: false, contentHash: hash)
        // Scan what was copied, not what fits: a key past the cut still makes this a secret.
        let finding = ClipboardSecretDetector.detect(in: raw).map {
            ClipboardSecretDetector.Finding(label: $0.label, masked: String($0.masked.prefix(Self.maxTextLength)))
        }
        if finding != nil, hidesSecrets {
            item.expiresAt = now().addingTimeInterval(Self.secretLifetime)
        }
        insert(item, finding: finding)
    }

    func ingestImage(_ png: Data, app: (name: String?, bundleID: String?) = (nil, nil)) {
        let hash = Self.hash(png)
        let id = UUID()
        let file: String
        if let existing = items.first(where: { $0.contentHash == hash }),
           let url = imageURL(for: existing),
           FileManager.default.fileExists(atPath: url.path) {
            file = url.lastPathComponent
        } else {
            // A fresh filename also invalidates a failed preview for a missing file.
            file = "\(id.uuidString).png"
            do {
                try png.write(to: directory.appendingPathComponent(file), options: .atomic)
            } catch {
                return
            }
        }
        let size = NSBitmapImageRep(data: png).map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) }
        insert(ClipboardItem(id: id, kind: .image, text: nil, imageFile: file, imageSize: size,
                             sourceApp: app.name, sourceBundleID: app.bundleID,
                             date: now(), isPinned: false, contentHash: hash))
    }

    private func insert(_ new: ClipboardItem, finding: ClipboardSecretDetector.Finding? = nil) {
        var item = new
        // Copying the same thing again moves it to the top instead of duplicating,
        // and keeps what the user already decided about it.
        if let existing = items.firstIndex(where: { $0.contentHash == item.contentHash }) {
            var old = items.remove(at: existing)
            if new.kind == .image {
                old.imageFile = new.imageFile
                old.imageSize = new.imageSize
            }
            old.sourceApp = new.sourceApp
            old.sourceBundleID = new.sourceBundleID
            old.date = new.date
            if old.isMemoryOnly { old.expiresAt = new.expiresAt ?? old.expiresAt }
            item = old
        }
        findings[item.id] = finding
        items.insert(item, at: 0)
        trim()
        save()
        scheduleExpiry()
    }

    // MARK: Secrets

    /// What the detector found in this entry, unless the user said it isn't a secret.
    func secretFinding(for item: ClipboardItem) -> ClipboardSecretDetector.Finding? {
        item.isNotSecret == true ? nil : findings[item.id]
    }

    /// Whether the entry should be shown masked.
    func isMasked(_ item: ClipboardItem) -> Bool {
        guard secretFinding(for: item) != nil else { return false }
        return hidesSecrets || item.isMemoryOnly
    }

    /// Saved entries that look like secrets and that the user hasn't decided about,
    /// typically copied before this protection existed.
    var secretsAwaitingReview: [ClipboardItem] {
        guard hidesSecrets else { return [] }
        return items.filter { !$0.isMemoryOnly && $0.isKept != true && secretFinding(for: $0) != nil }
    }

    /// Saves a secret-looking entry to disk. It stays masked.
    func keep(_ item: ClipboardItem) {
        update(item.id) { $0.isKept = true; $0.expiresAt = nil }
    }

    /// Treats the entry as ordinary text from now on, including when it is copied again.
    func markNotSecret(_ item: ClipboardItem) {
        update(item.id) { $0.isNotSecret = true; $0.expiresAt = nil }
    }

    /// Applies the answer to the review of old entries: delete some, keep the rest.
    func resolveSecretReview(deleting ids: Set<UUID>) {
        let reviewed = secretsAwaitingReview
        for item in reviewed {
            if ids.contains(item.id) {
                remove(item)
            } else if let index = items.firstIndex(where: { $0.id == item.id }) {
                items[index].isKept = true
            }
        }
        save()
    }

    /// Drops memory-only entries whose time is up.
    func purgeExpired() {
        let date = now()
        let expired = items.filter { $0.expiresAt.map { $0 <= date } ?? false }
        expired.forEach(remove)
        scheduleExpiry()
    }

    private func scheduleExpiry() {
        expiryTimer?.invalidate()
        expiryTimer = nil
        guard let next = items.compactMap(\.expiresAt).min() else { return }
        let timer = Timer(timeInterval: max(1, next.timeIntervalSince(now())), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.purgeExpired() }
        }
        RunLoop.main.add(timer, forMode: .common)
        expiryTimer = timer
    }

    // MARK: Actions

    @discardableResult
    func copy(_ item: ClipboardItem) -> Bool {
        let entry = NSPasteboardItem()
        switch item.kind {
        case .text, .link:
            guard let text = item.text, entry.setString(text, forType: .string) else { return false }
            if secretFinding(for: item) != nil {
                guard entry.setData(Data(), forType: Self.concealedType) else { return false }
            }
        case .image:
            guard let data = try? imageData(for: item), entry.setData(data, forType: .png) else { return false }
        }
        return write([entry])
    }

    func imageData(for item: ClipboardItem) throws -> Data {
        guard let url = imageURL(for: item) else { throw CocoaError(.fileNoSuchFile) }
        let data = try Data(contentsOf: url)
        guard !data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    /// Puts several text entries on the pasteboard as one string.
    @discardableResult
    func copy(text: String) -> Bool {
        write([text as NSString])
    }

    /// Puts several entries on the pasteboard at once, as files.
    @discardableResult
    func copy(files urls: [URL]) -> Bool {
        write(urls.map { $0 as NSURL })
    }

    private func write(_ entries: [NSPasteboardWriting]) -> Bool {
        // Prepare all payloads before replacing the user's current clipboard.
        guard !entries.isEmpty else { return false }
        pasteboard.clearContents()
        let success = pasteboard.writeObjects(entries)
        noteWrite()
        return success
    }

    /// Our own writes are not new history. Re-using an entry also leaves its
    /// place and its date alone, so the list doesn't jump under the pointer.
    private func noteWrite() {
        ignoredChangeCount = pasteboard.changeCount
        lastChangeCount = pasteboard.changeCount
    }

    /// Memory-only entries can't be pinned: pinning means keeping. Call `keep` first.
    func togglePin(_ item: ClipboardItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }), !items[index].isMemoryOnly else { return }
        items[index].isPinned.toggle()
        save()
    }

    /// Removes the entries and returns what is needed to put them back.
    @discardableResult
    func delete(_ targets: [ClipboardItem]) -> ClipboardDeletion {
        let ids = Set(targets.map(\.id))
        let entries = items.enumerated().filter { ids.contains($0.element.id) }.map { index, item in
            (index: index, item: item,
             image: imageURL(for: item).flatMap { try? Data(contentsOf: $0) },
             finding: findings[item.id])
        }
        entries.forEach { remove($0.item) }
        save()
        scheduleExpiry()
        return ClipboardDeletion(entries: entries)
    }

    /// Puts deleted entries back where they were. A memory-only entry comes back
    /// memory-only, with its original expiry.
    func restore(_ deletion: ClipboardDeletion) {
        for entry in deletion.entries {
            // Copied again since it was deleted: the newer entry wins.
            guard !items.contains(where: { $0.contentHash == entry.item.contentHash }) else { continue }
            if let data = entry.image, let url = imageURL(for: entry.item) {
                try? data.write(to: url)
            }
            findings[entry.item.id] = entry.finding
            items.insert(entry.item, at: min(entry.index, items.count))
        }
        trim()
        save()
        purgeExpired()
    }

    func setPinned(_ pinned: Bool, for targets: [ClipboardItem]) {
        let ids = Set(targets.map(\.id))
        for index in items.indices where ids.contains(items[index].id) && !items[index].isMemoryOnly {
            items[index].isPinned = pinned
        }
        save()
    }

    /// Clears everything except pinned entries.
    func clearUnpinned() {
        items.filter { !$0.isPinned }.forEach(remove)
        save()
        scheduleExpiry()
    }

    /// Clears everything, pinned entries included.
    func clearAll() {
        items.forEach(remove)
        save()
        scheduleExpiry()
    }

    func imageURL(for item: ClipboardItem) -> URL? {
        item.imageFile.map { directory.appendingPathComponent($0) }
    }

    func filtered(matching query: String) -> [ClipboardItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let date = now()
        let live = items.filter { $0.expiresAt.map { $0 > date } ?? true }
        let base = q.isEmpty ? live : live.filter { item in
            searchableText(for: item).contains { $0.localizedCaseInsensitiveContains(q) }
        }
        return base.filter(\.isPinned) + base.filter { !$0.isPinned }
    }

    /// Masked entries are searched by what is visible, never by the hidden characters.
    private func searchableText(for item: ClipboardItem) -> [String] {
        var fields = [item.sourceApp].compactMap { $0 }
        if isMasked(item), let finding = secretFinding(for: item) {
            fields += [finding.label, finding.masked]
        } else if let text = item.text {
            fields.append(text)
        }
        return fields
    }

    // MARK: Persistence

    private var indexURL: URL { directory.appendingPathComponent("index.json") }

    private func update(_ id: UUID, _ change: (inout ClipboardItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
        save()
        scheduleExpiry()
    }

    private func trim() {
        var unpinned = items.filter { !$0.isPinned }.count
        while unpinned > limit, let last = items.lastIndex(where: { !$0.isPinned }) {
            remove(items[last])
            unpinned -= 1
        }
    }

    /// Removes the entry from memory and deletes its image file. Does not save.
    private func remove(_ item: ClipboardItem) {
        items.removeAll { $0.id == item.id }
        findings[item.id] = nil
        guard let url = imageURL(for: item) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return }
        do {
            let decoded = try JSONDecoder().decode([ClipboardItem].self, from: Data(contentsOf: indexURL))
            items = decoded.filter { !$0.isMemoryOnly }
        } catch {
            // Never let the next save() overwrite a history we failed to read.
            let stamp = Int(now().timeIntervalSince1970)
            let aside = directory.appendingPathComponent("index.unreadable-\(stamp)-\(UUID().uuidString.prefix(8)).json")
            try? FileManager.default.moveItem(at: indexURL, to: aside)
            return
        }
        for item in items {
            if let text = item.text {
                findings[item.id] = ClipboardSecretDetector.detect(in: text)
            }
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items.filter { !$0.isMemoryOnly }) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
