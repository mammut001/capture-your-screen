import SwiftUI
import AppKit
import ImageIO

enum PanelTab: String, CaseIterable, Identifiable {
    case screenshots, clipboard
    var id: String { rawValue }
    var title: String { self == .screenshots ? "Screenshots" : "Clipboard" }
    var icon: String { self == .screenshots ? "photo.on.rectangle" : "doc.on.clipboard" }
}

/// Clipboard tab of the menu bar panel: a list on the left, a preview of the
/// focused entry (or the multi-selection) on the right.
struct ClipboardHistoryView: View {
    @ObservedObject var store: ClipboardHistoryStore
    var onCopied: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var filter: ClipboardFilter = .all
    @State private var browser = ClipboardBrowserState()
    @State private var revealed: UUID?
    @State private var reviewing = false
    @State private var notice: Notice?
    @State private var keyMonitor: Any?
    @State private var host = WindowBox()

    init(store: ClipboardHistoryStore, initialSelection: Set<UUID> = [], onCopied: @escaping () -> Void = {}) {
        self.store = store
        self.onCopied = onCopied
        _browser = State(initialValue: ClipboardBrowserState(selection: initialSelection))
    }

    private struct Notice {
        let id = UUID()
        let message: String
        var undo: ClipboardDeletion?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Old secrets are worth reviewing even with recording switched off.
            if reviewing {
                ClipboardSecretReviewView(store: store) { reviewing = false }
            } else {
                if !store.secretsAwaitingReview.isEmpty && !store.secretReviewDismissed {
                    reviewBanner
                }
                if !store.isEnabled {
                    disabledState
                } else {
                    searchBar
                    filterChips
                    if store.isPaused { pausedBanner }
                    if store.accessDenied { deniedBanner }
                    // Re-render now and then so "gone in 8 min" counts down.
                    TimelineView(.periodic(from: .now, by: 15)) { _ in browserPane }
                    hintBar
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(WindowReader(box: host))
        .onAppear(perform: installKeyMonitor)
        .onDisappear {
            revealed = nil
            removeKeyMonitor()
        }
        .onChange(of: visibleItems.map(\.id)) { _, _ in browser.prune(to: visibleItems) }
    }

    // MARK: Data

    private var sections: [ClipboardSection] {
        ClipboardBrowserState.sections(for: store.filtered(matching: query).filter(filter.includes))
    }

    /// Listed entries in the order they appear on screen.
    private var visibleItems: [ClipboardItem] {
        sections.flatMap(\.items)
    }

    private var selectedItems: [ClipboardItem] {
        visibleItems.filter { browser.selection.contains($0.id) }
    }

    // MARK: Banners and states

    private var disabledState: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 34))
                .foregroundColor(.accentColor)
            Text("Clipboard History").font(.headline)
            Text("Remember text, links and images you copy, right next to your screenshots. Stored only on this Mac. Things that look like passwords or API keys are kept off disk where they can be recognized.")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            Button("Turn On Clipboard History") { store.isEnabled = true }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var reviewBanner: some View {
        let count = store.secretsAwaitingReview.count
        return banner(icon: "key.fill",
                      text: count == 1 ? "1 saved item looks like a secret." : "\(count) saved items look like secrets.",
                      action: "Review") { reviewing = true }
    }

    private var pausedBanner: some View {
        banner(icon: "pause.circle.fill", text: "Paused. Nothing you copy is being recorded.",
               action: "Resume") { store.isPaused = false }
    }

    private var deniedBanner: some View {
        banner(icon: "hand.raised.fill",
               text: "macOS is blocking clipboard access for this app. Allow it under Privacy & Security → Paste.",
               action: "Open Settings") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    private func banner(icon: String, text: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundColor(.orange)
            Text(text).font(.caption)
            Spacer()
            Button(action, action: perform)
                .controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
    }

    // MARK: Search and filters

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField("Search text, links, app name", text: $query)
                .textFieldStyle(.plain)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }

    private var filterChips: some View {
        let live = store.filtered(matching: "")
        return HStack(spacing: 6) {
            ForEach(ClipboardFilter.allCases) { option in
                let isOn = option == filter
                Button {
                    filter = option
                } label: {
                    HStack(spacing: 5) {
                        Text(option.title)
                        Text("\(live.filter(option.includes).count)").monospacedDigit()
                    }
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .foregroundColor(isOn ? Color(NSColor.windowBackgroundColor) : .primary)
                    .background(Capsule().fill(isOn ? Color.primary.opacity(0.85) : Color.primary.opacity(0.06)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }

    private var hintBar: some View {
        HStack {
            Text("↑↓ browse   ↩ copy   space select   ⌘E export")
            Spacer()
            Button(store.isPaused ? "Resume" : "Pause") { store.isPaused.toggle() }
                .buttonStyle(.plain)
                .foregroundColor(.accentColor)
                .help(store.isPaused ? "Resume recording" : "Pause recording")
        }
        .font(.caption2)
        .foregroundColor(.secondary)
        .padding(.horizontal, 4)
    }

    // MARK: Split view

    private var browserPane: some View {
        let sections = self.sections
        let visible = sections.flatMap(\.items)
        return Group {
            if visible.isEmpty {
                emptyState
            } else {
                HStack(spacing: 0) {
                    list(sections)
                        .frame(width: 224)
                    Divider()
                    detail(visible)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.primary.opacity(0.025))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
        .overlay(alignment: .bottom) {
            if let notice { noticeView(notice) }
        }
    }

    private var emptyState: some View {
        let searching = !query.isEmpty || filter != .all
        return VStack(spacing: 10) {
            Image(systemName: searching ? "magnifyingglass" : "tray")
                .font(.title2).foregroundColor(.secondary)
            Text(searching ? "No matching items" : "Nothing copied yet")
                .font(.headline)
            Text(searching ? "Search looks at text, links and the app you copied from." : "Copy a photo, some text or a link in any app and it lands here.")
                .font(.caption).foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            if searching {
                Button("Clear Search and Filters") { query = ""; filter = .all }
                    .controlSize(.small)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: List

    private func list(_ sections: [ClipboardSection]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(sections) { section in
                        Text(section.title)
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.top, 8)
                            .padding(.bottom, 2)
                        ForEach(section.items) { item in
                            row(item)
                        }
                    }
                }
                .padding(6)
            }
            .onChange(of: browser.focusedID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    private func row(_ item: ClipboardItem) -> some View {
        let isSelected = browser.selection.contains(item.id)
        let isFocused = browser.selection.isEmpty && browser.focusedItem(in: visibleItems)?.id == item.id
        return HStack(spacing: 0) {
            Button {
                leaveSearchField()
                browser.toggle(item.id)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundColor(isSelected ? .accentColor : .secondary.opacity(0.6))
                    .frame(width: 26, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSelected ? "Deselect" : "Select")

            Button {
                leaveSearchField()
                if browser.focusedID != item.id { revealed = nil }
                browser.focusedID = item.id
            } label: {
                HStack(spacing: 8) {
                    thumbnail(item, size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(item))
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(meta(item))
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .frame(height: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture(count: 2).onEnded { copy(item) })
        }
        .padding(.trailing, 4)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(isSelected || isFocused ? Color.accentColor.opacity(0.14) : Color.clear)
        )
        .id(item.id)
        .contextMenu { menu(for: item) }
    }

    @ViewBuilder
    private func menu(for item: ClipboardItem) -> some View {
        Button("Copy") { copy(item) }
        if item.kind == .link, let url = url(for: item) {
            Button("Open Link") { NSWorkspace.shared.open(url) }
        }
        if !store.isMasked(item) {
            Button("Export…") { export([item]) }
        }
        if !item.isMemoryOnly {
            Button(item.isPinned ? "Unpin" : "Pin") { store.togglePin(item) }
        }
        if store.secretFinding(for: item) != nil {
            Divider()
            if store.isMasked(item) {
                Button(revealed == item.id ? "Hide" : "Reveal") { toggleReveal(item) }
            }
            if item.isMemoryOnly {
                Button("Keep on This Mac") { store.keep(item) }
            }
            Button("Not a Secret") { store.markNotSecret(item) }
        }
        Divider()
        Button("Delete", role: .destructive) { delete([item]) }
    }

    @ViewBuilder
    private func thumbnail(_ item: ClipboardItem, size: CGFloat) -> some View {
        if item.kind == .image, let url = store.imageURL(for: item) {
            ClipboardImage(url: url, maxPixels: 160, fill: true)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 7))
        } else {
            let masked = store.isMasked(item)
            Image(systemName: masked ? "key.fill" : (item.kind == .link ? "link" : (item.kind == .image ? "photo" : "text.alignleft")))
                .font(.system(size: 14))
                .foregroundColor(masked ? .orange : .accentColor)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: 7).fill((masked ? Color.orange : Color.accentColor).opacity(0.12)))
        }
    }

    // MARK: Detail

    @ViewBuilder
    private func detail(_ visible: [ClipboardItem]) -> some View {
        let selected = visible.filter { browser.selection.contains($0.id) }
        if !selected.isEmpty {
            selectionDetail(selected)
        } else if let item = browser.focusedItem(in: visible) {
            singleDetail(item)
        }
    }

    private func singleDetail(_ item: ClipboardItem) -> some View {
        let masked = store.isMasked(item)
        return VStack(alignment: .leading, spacing: 12) {
            if item.kind == .image, let url = store.imageURL(for: item) {
                ClipboardImage(url: url, maxPixels: 900, fill: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.primary.opacity(0.04))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(FileDragSource { stagedFiles(for: [item]) })
                    .help("Drag to Desktop, a folder or a chat")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        textBody(item)
                        if masked {
                            Button(revealed == item.id ? "Hide" : "Reveal") { toggleReveal(item) }
                                .controlSize(.small)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
            }

            if masked, let finding = store.secretFinding(for: item) {
                secretNotice(item, finding)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(title(item))
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(detailLine(item))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 6) {
                Button("Copy") { copy(item) }
                    .buttonStyle(.borderedProminent)
                if item.kind == .link, let url = url(for: item) {
                    Button("Open") { NSWorkspace.shared.open(url) }
                }
                if !masked {
                    Button("Export…") { export([item]) }
                }
                Spacer()
                Button {
                    store.togglePin(item)
                } label: {
                    Image(systemName: item.isPinned ? "pin.slash" : "pin")
                }
                .disabled(item.isMemoryOnly)
                .help(item.isMemoryOnly ? "Keep this item before pinning it" : (item.isPinned ? "Unpin" : "Pin"))
                .accessibilityLabel(item.isPinned ? "Unpin" : "Pin")
                Button { delete([item]) } label: {
                    Image(systemName: "trash")
                }
                .help("Delete")
                .accessibilityLabel("Delete")
            }
            .controlSize(.regular)
        }
        .padding(12)
    }

    @ViewBuilder
    private func textBody(_ item: ClipboardItem) -> some View {
        let font = Font.system(size: 12, design: .monospaced)
        if store.isMasked(item), revealed != item.id, let finding = store.secretFinding(for: item) {
            Text(finding.masked).font(font)
        } else {
            Text(item.text ?? "").font(font).textSelection(.enabled)
        }
    }

    private func secretNotice(_ item: ClipboardItem, _ finding: ClipboardSecretDetector.Finding) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.isMemoryOnly
                 ? "This looks like a secret (\(finding.label)), so it isn’t saved to disk. It disappears in \(minutesLeft(item)) min, or when you quit the app."
                 : "This looks like a secret (\(finding.label)). It is stored unencrypted on this Mac, stays masked, and export skips it.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                if item.isMemoryOnly {
                    Button("Keep This One") { store.keep(item) }
                }
                Button("Not a Secret") { store.markNotSecret(item) }
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
    }

    private func selectionDetail(_ selected: [ClipboardItem]) -> some View {
        let exportable = ClipboardExporter.exportable(selected, in: store)
        let skipped = selected.count - exportable.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(selected.count) selected").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Clear") { browser.selection = [] }
                    .buttonStyle(.plain)
                    .foregroundColor(.accentColor)
                    .font(.caption)
            }
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(selected) { item in
                        Color.clear
                            .aspectRatio(1, contentMode: .fit)
                            .overlay {
                                GeometryReader { geo in thumbnail(item, size: geo.size.width) }
                            }
                            .opacity(store.isMasked(item) ? 0.5 : 1)
                    }
                }
            }
            .frame(maxHeight: .infinity)

            if !exportable.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "hand.draw")
                    Text("Drag from here to Desktop, a folder or a chat")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, minHeight: 52)
                .padding(.horizontal, 8)
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .overlay(FileDragSource { stagedFiles(for: exportable) })
            }

            if skipped > 0 {
                Text(skipped == 1
                     ? "1 item looks like a secret. Export, Copy All and dragging leave it out."
                     : "\(skipped) items look like secrets. Export, Copy All and dragging leave them out.")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
            }

            Button {
                export(selected)
            } label: {
                Text(exportable.count == 1 ? "Export 1 Item to Folder…" : "Export \(exportable.count) Items to Folder…")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(exportable.isEmpty)

            HStack(spacing: 6) {
                Button { copyAll(selected) } label: { Text("Copy All").frame(maxWidth: .infinity) }
                    .disabled(exportable.isEmpty)
                let allPinned = selected.allSatisfy(\.isPinned)
                Button {
                    store.setPinned(!allPinned, for: selected)
                } label: {
                    Text(allPinned ? "Unpin" : "Pin").frame(maxWidth: .infinity)
                }
                .disabled(selected.allSatisfy(\.isMemoryOnly))
                Button(role: .destructive) { delete(selected) } label: { Text("Delete").frame(maxWidth: .infinity) }
            }
        }
        .padding(12)
    }

    private func noticeView(_ notice: Notice) -> some View {
        HStack(spacing: 10) {
            Text(notice.message)
            if let deletion = notice.undo {
                Button("Undo") {
                    store.restore(deletion)
                    self.notice = nil
                }
                .buttonStyle(.plain)
                .fontWeight(.semibold)
                .foregroundColor(Color(red: 0.61, green: 0.76, blue: 1))
            }
            Button { self.notice = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .foregroundColor(.white.opacity(0.7))
                .accessibilityLabel("Dismiss")
        }
        .font(.caption)
        .foregroundColor(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Capsule().fill(Color.black.opacity(0.82)))
        .padding(.bottom, 10)
        .task(id: notice.id) {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if !Task.isCancelled { self.notice = nil }
        }
    }

    // MARK: Actions

    private func copy(_ item: ClipboardItem) {
        store.copy(item)
        onCopied()
    }

    private func copyAll(_ items: [ClipboardItem]) {
        let exportable = ClipboardExporter.exportable(items, in: store)
        guard !exportable.isEmpty else { return }
        if exportable.allSatisfy({ $0.kind != .image }) {
            store.copy(text: exportable.compactMap(\.text).joined(separator: "\n"))
        } else {
            let files = stagedFiles(for: exportable)
            guard !files.isEmpty else { return }
            store.copy(files: files)
        }
        onCopied()
    }

    private func delete(_ items: [ClipboardItem]) {
        let deletion = store.delete(items)
        browser.selection.subtract(items.map(\.id))
        notice = Notice(message: deletion.count == 1 ? "Deleted 1 item" : "Deleted \(deletion.count) items", undo: deletion)
    }

    private func toggleReveal(_ item: ClipboardItem) {
        browser.focusedID = item.id
        revealed = revealed == item.id ? nil : item.id
    }

    private func stagedFiles(for items: [ClipboardItem]) -> [URL] {
        (try? ClipboardExporter.stage(items, from: store)) ?? []
    }

    private func export(_ items: [ClipboardItem]) {
        let exportable = ClipboardExporter.exportable(items, in: store)
        guard !exportable.isEmpty else { return }
        // The menu bar panel floats above dialogs and would cover the folder
        // picker, so it closes first.
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            runExport(exportable, skipped: items.count - exportable.count)
        }
    }

    private func runExport(_ exportable: [ClipboardItem], skipped: Int) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        panel.message = exportable.count == 1 ? "Choose a folder for this item." : "Choose a folder for these \(exportable.count) items."
        // Sandboxed `.downloadsDirectory` points inside the container; start in the real one.
        if let home = getpwuid(getuid()).flatMap({ String(validatingUTF8: $0.pointee.pw_dir) }) {
            panel.directoryURL = URL(fileURLWithPath: home).appendingPathComponent("Downloads", isDirectory: true)
        }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        do {
            let files = try ClipboardExporter.export(exportable, from: store, to: folder)
            guard !files.isEmpty else { return }
            browser.selection = []
            var message = files.count == 1 ? "Exported 1 item" : "Exported \(files.count) items"
            if skipped > 0 { message += skipped == 1 ? " · 1 secret skipped" : " · \(skipped) secrets skipped" }
            notice = Notice(message: message)
            // The panel usually closes behind the open dialog; Finder is the confirmation.
            NSWorkspace.shared.activateFileViewerSelecting(files)
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    // MARK: Keyboard

    private func leaveSearchField() {
        host.window?.makeFirstResponder(nil)
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handleKey(event) ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// Returns true if the event was used.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard let window = host.window, event.window === window, window.attachedSheet == nil,
              store.isEnabled, !reviewing else { return false }
        let editor = window.firstResponder as? NSTextView
        // Leave every key to the input method while it is composing.
        if editor?.hasMarkedText() == true { return false }
        let typing = editor?.isEditable == true
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let visible = visibleItems

        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "e" {
            let targets = selectedItems.isEmpty ? browser.focusedItem(in: visible).map { [$0] } ?? [] : selectedItems
            guard !targets.isEmpty else { return false }
            export(targets)
            return true
        }
        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case 125, 126: // down, up
            guard !visible.isEmpty else { return false }
            revealed = nil
            browser.moveFocus(by: event.keyCode == 125 ? 1 : -1, in: visible)
            return true
        case 36, 76: // return, keypad enter
            guard selectedItems.isEmpty, let item = browser.focusedItem(in: visible) else { return false }
            copy(item)
            return true
        case 49: // space
            guard !typing, let item = browser.focusedItem(in: visible) else { return false }
            browser.focusedID = item.id
            browser.toggle(item.id)
            return true
        case 53: // escape
            guard !browser.selection.isEmpty else { return false }
            browser.selection = []
            return true
        default:
            return false
        }
    }

    // MARK: Text

    private func url(for item: ClipboardItem) -> URL? {
        item.text.flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private func title(_ item: ClipboardItem) -> String {
        if item.kind == .image {
            if let size = item.imageSize { return "Photo · \(Int(size.width))×\(Int(size.height))" }
            return "Photo"
        }
        if store.isMasked(item), let finding = store.secretFinding(for: item) {
            return finding.label
        }
        var text = String((item.text ?? "").prefix(300))
            .replacingOccurrences(of: "\n", with: " ⏎ ")
            .trimmingCharacters(in: .whitespaces)
        if item.kind == .link {
            for scheme in ["https://", "http://"] where text.lowercased().hasPrefix(scheme) {
                text.removeFirst(scheme.count)
            }
        }
        return text
    }

    private func minutesLeft(_ item: ClipboardItem) -> Int {
        max(1, Int(((item.expiresAt?.timeIntervalSinceNow ?? 0) / 60).rounded(.up)))
    }

    private func time(_ item: ClipboardItem) -> String {
        if Calendar.current.isDateInToday(item.date) || Calendar.current.isDateInYesterday(item.date) {
            return item.date.formatted(date: .omitted, time: .shortened)
        }
        return item.date.formatted(date: .abbreviated, time: .omitted)
    }

    private func meta(_ item: ClipboardItem) -> String {
        var parts = [item.sourceApp].compactMap { $0 }
        if item.isMemoryOnly {
            parts.append("gone in \(minutesLeft(item)) min")
        } else if store.isMasked(item) {
            parts.append("kept, masked")
        } else {
            parts.append(time(item))
        }
        return parts.joined(separator: " · ")
    }

    private func detailLine(_ item: ClipboardItem) -> String {
        [item.sourceApp, time(item), item.kind == .image ? "PNG" : nil].compactMap { $0 }.joined(separator: " · ")
    }
}

/// An image file from history, decoded off the main thread at roughly display size.
private struct ClipboardImage: View {
    let url: URL
    let maxPixels: Int
    let fill: Bool
    @State private var image: CGImage?

    var body: some View {
        GeometryReader { geo in
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: fill ? .fill : .fit)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
            } else {
                Image(systemName: "photo")
                    .foregroundColor(.secondary)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .task(id: url) {
            let url = url, maxPixels = maxPixels
            image = await Task.detached(priority: .userInitiated) {
                Self.decode(url, maxPixels: maxPixels)
            }.value
        }
    }

    nonisolated private static func decode(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// Holds the window a SwiftUI view ended up in.
private final class WindowBox {
    weak var window: NSWindow?
}

private struct WindowReader: NSViewRepresentable {
    let box: WindowBox

    final class Reader: NSView {
        var box: WindowBox?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            box?.window = window
        }
    }

    func makeNSView(context: Context) -> Reader {
        let view = Reader()
        view.box = box
        return view
    }

    func updateNSView(_ view: Reader, context: Context) {
        view.box = box
        box.window = view.window
    }
}

/// Transparent area that starts a file drag. SwiftUI's `onDrag` carries a single
/// item; this hands over one dragging item per file.
private struct FileDragSource: NSViewRepresentable {
    let files: () -> [URL]

    final class Source: NSView, NSDraggingSource {
        var files: () -> [URL] = { [] }
        private var mouseDownEvent: NSEvent?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            mouseDownEvent = event
        }

        override func mouseDragged(with event: NSEvent) {
            guard let down = mouseDownEvent,
                  hypot(event.locationInWindow.x - down.locationInWindow.x,
                        event.locationInWindow.y - down.locationInWindow.y) > 4 else { return }
            mouseDownEvent = nil
            let urls = files()
            guard !urls.isEmpty else { return }
            let origin = convert(down.locationInWindow, from: nil)
            let items = urls.enumerated().map { index, url in
                let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                let offset = CGFloat(min(index, 6)) * 4
                item.setDraggingFrame(NSRect(x: origin.x - 24 + offset, y: origin.y - 24 - offset, width: 48, height: 48),
                                      contents: NSWorkspace.shared.icon(forFile: url.path))
                return item
            }
            beginDraggingSession(with: items, event: down, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            .copy
        }
    }

    func makeNSView(context: Context) -> Source {
        let view = Source()
        view.files = files
        return view
    }

    func updateNSView(_ view: Source, context: Context) {
        view.files = files
    }
}
