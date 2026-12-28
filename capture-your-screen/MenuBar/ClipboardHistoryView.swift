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
    @State private var hovered: UUID?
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
    }

    // MARK: Data

    private var sections: [ClipboardSection] {
        ClipboardBrowserState.sections(for: store.filtered(matching: query).filter(filter.includes))
    }

    /// Listed entries in the order they appear on screen.
    private var visibleItems: [ClipboardItem] {
        sections.flatMap(\.items)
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
        PanelSearchField(prompt: "Search text, links, app name", text: $query)
    }

    private var filterChips: some View {
        HStack(spacing: 4) {
            ForEach(ClipboardFilter.allCases) { option in
                PanelFilterTab(title: option.title, isSelected: option == filter) {
                    filter = option
                }
            }
        }
    }

    // MARK: Split view

    private var browserPane: some View {
        let sections = self.sections
        let visible = sections.flatMap(\.items)
        return Group {
            if visible.isEmpty {
                emptyState
            } else {
                HStack(spacing: 14) {
                    list(sections, focusedID: browser.focusedItem(in: visible)?.id)
                        .frame(width: 224)
                    detail(visible)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: visible.map(\.id), initial: true) { _, _ in
            browser.prune(to: visible)
        }
        .overlay(alignment: .bottom) {
            if let notice { noticeView(notice) }
        }
    }

    private var emptyState: some View {
        let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty || filter != .all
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

    private func list(_ sections: [ClipboardSection], focusedID: UUID?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(sections) { section in
                        Text(section.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.top, section.id == sections.first?.id ? 4 : 12)
                            .padding(.bottom, 3)
                        ForEach(section.items) { item in
                            row(item, isFocused: focusedID == item.id)
                        }
                    }
                }
            }
            .onChange(of: browser.focusedID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    /// The selection circle only takes space under the pointer or while
    /// something is selected, so titles get the full row the rest of the time.
    private func row(_ item: ClipboardItem, isFocused: Bool) -> some View {
        let isSelected = browser.selection.contains(item.id)
        let showsCheckbox = hovered == item.id || !browser.selection.isEmpty
        let fill: Color = isSelected || (isFocused && browser.selection.isEmpty)
            ? Color.primary.opacity(0.07)
            : (hovered == item.id ? Color.primary.opacity(0.035) : .clear)
        return HStack(spacing: 0) {
            Button {
                leaveSearchField()
                if browser.focusedID != item.id { revealed = nil }
                browser.focusedID = item.id
            } label: {
                HStack(spacing: 9) {
                    thumbnail(item, size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rowTitle(item))
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(meta(item))
                            .font(.system(size: 10.5))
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
            .accessibilityAction(named: isSelected ? "Deselect" : "Select") { toggleSelection(item) }

            if showsCheckbox {
                Button {
                    leaveSearchField()
                    toggleSelection(item)
                } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15))
                        .foregroundColor(isSelected ? .accentColor : .secondary.opacity(0.7))
                        .frame(width: 28, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isSelected ? "Deselect (space)" : "Select (space)")
                .accessibilityLabel(isSelected ? "Deselect" : "Select")
            }
        }
        .padding(.leading, 5)
        .padding(.trailing, showsCheckbox ? 1 : 6)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(fill))
        .overlay {
            if isFocused && !browser.selection.isEmpty {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .onHover { inside in
            if inside {
                hovered = item.id
            } else if hovered == item.id {
                hovered = nil
            }
        }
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
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        } else {
            let masked = store.isMasked(item)
            Image(systemName: masked ? "key.fill" : (item.kind == .link ? "link" : (item.kind == .image ? "photo" : "text.alignleft")))
                .font(.system(size: 14))
                .foregroundColor(masked ? .orange : .secondary)
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(masked ? Color.orange.opacity(0.12) : Color.primary.opacity(0.05))
                )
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
        return VStack(alignment: .leading, spacing: 10) {
            if item.kind == .image, let url = store.imageURL(for: item) {
                ClipboardImage(url: url, maxPixels: 900, fill: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
            }

            if masked, let finding = store.secretFinding(for: item) {
                secretNotice(item, finding)
            } else if let line = detailLine(item) {
                Text(line)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 2) {
                Button("Copy") { copy(item) }
                    .buttonStyle(.borderedProminent)
                    .help("Copy (\u{21A9})")
                Spacer()
                Group {
                    if item.kind == .link, let url = url(for: item) {
                        Button { NSWorkspace.shared.open(url) } label: {
                            Image(systemName: "arrow.up.right.square")
                        }
                        .help("Open link")
                        .accessibilityLabel("Open link")
                    }
                    if !masked {
                        Button { export([item]) } label: {
                            Image(systemName: "square.and.arrow.down")
                        }
                        .help("Export\u{2026} (\u{2318}E)")
                        .accessibilityLabel("Export")
                    }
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
                .buttonStyle(PanelIconButtonStyle())
            }
        }
        .padding(.top, 4)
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
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
                .overlay(FileDragSource { stagedFiles(for: exportable, allowPartial: true) })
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
        .padding(.top, 4)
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

    private func toggleSelection(_ item: ClipboardItem) {
        revealed = nil
        browser.toggle(item.id)
    }

    private func copy(_ item: ClipboardItem) {
        finishCopy(store.copy(item))
    }

    private func finishCopy(_ success: Bool) {
        if success {
            onCopied()
        } else {
            notice = Notice(message: "Could not copy. Check that the item is still available.")
        }
    }

    private func copyAll(_ items: [ClipboardItem]) {
        let exportable = ClipboardExporter.exportable(items, in: store)
        guard !exportable.isEmpty else { return }
        if exportable.allSatisfy({ $0.kind != .image }) {
            let texts = exportable.compactMap(\.text)
            finishCopy(texts.count == exportable.count && store.copy(text: texts.joined(separator: "\n")))
        } else {
            let files = stagedFiles(for: exportable)
            guard !files.isEmpty else { return }
            finishCopy(store.copy(files: files))
        }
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

    private func stagedFiles(for items: [ClipboardItem], allowPartial: Bool = false) -> [URL] {
        do {
            let report = try ClipboardExporter.stageReport(items, from: store, allowPartial: allowPartial)
            if !report.failures.isEmpty {
                notice = Notice(message: "Prepared \(report.files.count) · \(report.failures.count) failed")
            }
            return report.files
        } catch {
            notice = Notice(message: "Could not prepare files. Check that the items are still available.")
            return []
        }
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
        var report = ClipboardExporter.exportReport(exportable, from: store, to: folder)
        report.skipped += skipped
        notice = Notice(message: report.summary)
        if !report.failures.isEmpty || report.skipped > 0 {
            // The menu has closed for the folder picker, so a toast alone isn't visible.
            let alert = NSAlert()
            alert.messageText = report.summary
            alert.alertStyle = report.failures.isEmpty ? .informational : .warning
            var details = report.failures.prefix(5).map { "\($0.name): \($0.error.localizedDescription)" }
            if report.failures.count > 5 { details.append("And \(report.failures.count - 5) more failures.") }
            if report.skipped > 0 { details.append("Masked entries are excluded from export.") }
            alert.informativeText = details.joined(separator: "\n")
            alert.runModal()
        }
        if report.failures.isEmpty { browser.selection = [] }
        if !report.files.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(report.files) }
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
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "e" {
            let visible = visibleItems
            let selectedItems = visible.filter { browser.selection.contains($0.id) }
            let targets = selectedItems.isEmpty ? browser.focusedItem(in: visible).map { [$0] } ?? [] : selectedItems
            guard !targets.isEmpty else { return false }
            export(targets)
            return true
        }
        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case 125, 126: // down, up
            let visible = visibleItems
            guard !visible.isEmpty else { return false }
            revealed = nil
            browser.moveFocus(by: event.keyCode == 125 ? 1 : -1, in: visible)
            return true
        case 36, 76: // return, keypad enter
            guard browser.selection.isEmpty, let item = browser.focusedItem(in: visibleItems) else { return false }
            copy(item)
            return true
        case 49: // space
            guard !typing, let item = browser.focusedItem(in: visibleItems) else { return false }
            toggleSelection(item)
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

    /// Photos all look alike as text, so their rows are named after the app
    /// they came from; the thumbnail says the rest.
    private func rowTitle(_ item: ClipboardItem) -> String {
        if item.kind == .image {
            return item.sourceApp ?? "Photo"
        }
        if store.isMasked(item), let finding = store.secretFinding(for: item) {
            return finding.label
        }
        var text = String((item.text ?? "").prefix(300))
            .replacingOccurrences(of: "\n", with: " \u{23CE} ")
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
        // An image row already carries its app as the title.
        var parts = item.kind == .image ? [] : [item.sourceApp].compactMap { $0 }
        if item.isMemoryOnly {
            parts.append("gone in \(minutesLeft(item)) min")
        } else if store.isMasked(item) {
            parts.append("kept, masked")
        } else {
            parts.append(time(item))
        }
        return parts.joined(separator: " \u{B7} ")
    }

    /// What the list row doesn't already say.
    private func detailLine(_ item: ClipboardItem) -> String? {
        if item.kind == .image {
            guard let size = item.imageSize else { return "PNG" }
            return "\(Int(size.width)) \u{D7} \(Int(size.height)) \u{B7} PNG"
        }
        guard item.kind == .text, let count = item.text?.count else { return nil }
        return count == 1 ? "1 character" : "\(count) characters"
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
            image = nil
            let decoded = await Task.detached(priority: .userInitiated) {
                Self.decode(url, maxPixels: maxPixels)
            }.value
            guard !Task.isCancelled else { return }
            image = decoded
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
