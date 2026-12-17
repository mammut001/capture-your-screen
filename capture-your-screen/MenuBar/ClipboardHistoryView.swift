import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum PanelTab: String, CaseIterable, Identifiable {
    case screenshots, clipboard
    var id: String { rawValue }
    var title: String { self == .screenshots ? "Screenshots" : "Clipboard" }
    var icon: String { self == .screenshots ? "photo.on.rectangle" : "doc.on.clipboard" }
}

/// Clipboard tab of the menu bar panel. Clicking a row copies it back.
struct ClipboardHistoryView: View {
    @ObservedObject var store: ClipboardHistoryStore
    var onCopied: () -> Void = {}
    @State private var query = ""
    @State private var hovered: UUID?
    @State private var revealed: UUID?
    @State private var reviewing = false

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
                    if store.isPaused { pausedBanner }
                    if store.accessDenied { deniedBanner }
                    // Re-render now and then so "gone in 8 min" counts down.
                    TimelineView(.periodic(from: .now, by: 15)) { _ in list }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onDisappear { revealed = nil }
    }

    private var reviewBanner: some View {
        let count = store.secretsAwaitingReview.count
        return HStack(spacing: 8) {
            Image(systemName: "key.fill").foregroundColor(.orange)
            Text(count == 1 ? "1 saved item looks like a secret." : "\(count) saved items look like secrets.")
                .font(.caption)
            Spacer()
            Button("Review") { reviewing = true }
                .controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
    }

    private var pausedBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "pause.circle.fill").foregroundColor(.orange)
            Text("Paused. Nothing you copy is being recorded.")
                .font(.caption)
            Spacer()
            Button("Resume") { store.isPaused = false }
                .controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
    }

    // MARK: States

    private var disabledState: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 34))
                .foregroundColor(.accentColor)
            Text("Clipboard History").font(.headline)
            Text("Remember text, links and images you copy, right next to your screenshots. Stored only on this Mac. Passwords from password managers are skipped.")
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

    private var deniedBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised.fill").foregroundColor(.orange)
            Text("macOS is blocking clipboard access for this app. Allow it under Privacy & Security → Paste.")
                .font(.caption)
            Spacer()
            Button("Open Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
                    NSWorkspace.shared.open(url)
                }
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField("Search clipboard", text: $query)
                .textFieldStyle(.plain)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)
            }
            Text("\(store.items.count)")
                .font(.caption.monospacedDigit())
                .foregroundColor(.secondary)
            Button { store.isPaused.toggle() } label: {
                Image(systemName: store.isPaused ? "play.circle" : "pause.circle")
            }
            .buttonStyle(.plain)
            .foregroundColor(.secondary)
            .help(store.isPaused ? "Resume recording" : "Pause recording")
            .accessibilityLabel(store.isPaused ? "Resume recording" : "Pause recording")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }

    @ViewBuilder
    private var list: some View {
        let items = store.filtered(matching: query)
        if items.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: query.isEmpty ? "tray" : "magnifyingglass")
                    .font(.title2).foregroundColor(.secondary)
                Text(query.isEmpty ? "Copy something and it will show up here." : "No matching items")
                    .font(.caption).foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(items) { item in
                        row(item)
                    }
                }
                .padding(.bottom, 8)
            }
        }
    }

    // MARK: Row

    private func row(_ item: ClipboardItem) -> some View {
        Button {
            store.copy(item)
            onCopied()
        } label: {
            HStack(alignment: .top, spacing: 10) {
                preview(item)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title(item))
                        .font(.system(size: 12, design: item.kind == .text ? .default : .rounded))
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 6) {
                        if item.isPinned {
                            Image(systemName: "pin.fill").font(.system(size: 9)).foregroundColor(.accentColor)
                        }
                        Text(subtitle(item))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                if hovered == item.id {
                    HStack(spacing: 2) {
                        if store.isMasked(item) {
                            iconButton(revealed == item.id ? "eye.slash" : "eye", help: revealed == item.id ? "Hide" : "Reveal") {
                                revealed = revealed == item.id ? nil : item.id
                            }
                        }
                        if item.isMemoryOnly {
                            iconButton("tray.and.arrow.down", help: "Keep on this Mac") { store.keep(item) }
                        } else {
                            iconButton(item.isPinned ? "pin.slash" : "pin", help: item.isPinned ? "Unpin" : "Pin") {
                                store.togglePin(item)
                            }
                        }
                        iconButton("trash", help: "Delete") { store.delete(item) }
                    }
                }
            }
            .padding(8)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(hovered == item.id ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
            )
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hovered = inside ? item.id : (hovered == item.id ? nil : hovered)
            // A revealed secret goes back behind the mask as soon as the pointer leaves it.
            if !inside && revealed == item.id { revealed = nil }
        }
        .help("Click to copy")
        .contextMenu {
            Button("Copy") { store.copy(item); onCopied() }
            if !item.isMemoryOnly {
                Button(item.isPinned ? "Unpin" : "Pin") { store.togglePin(item) }
            }
            if store.secretFinding(for: item) != nil {
                if store.isMasked(item) {
                    Button(revealed == item.id ? "Hide" : "Reveal") { revealed = revealed == item.id ? nil : item.id }
                }
                if item.isMemoryOnly {
                    Button("Keep on This Mac") { store.keep(item) }
                }
                Button("Not a Secret") { store.markNotSecret(item) }
            }
            if item.kind == .link, let text = item.text, let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                Button("Open Link") { NSWorkspace.shared.open(url) }
            }
            Divider()
            Button("Delete", role: .destructive) { store.delete(item) }
        }
    }

    @ViewBuilder
    private func preview(_ item: ClipboardItem) -> some View {
        if item.kind == .image, let url = store.imageURL(for: item), let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        } else if store.isMasked(item) {
            Image(systemName: "key.fill")
                .font(.system(size: 15))
                .foregroundColor(.orange)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.12)))
        } else {
            Image(systemName: item.kind == .link ? "link" : (item.kind == .image ? "photo" : "text.alignleft"))
                .font(.system(size: 15))
                .foregroundColor(.accentColor)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.1)))
        }
    }

    private func iconButton(_ name: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 11)).frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .foregroundColor(.secondary)
        .help(help)
    }

    private func title(_ item: ClipboardItem) -> String {
        switch item.kind {
        case .image:
            if let size = item.imageSize { return "Image · \(Int(size.width))×\(Int(size.height))" }
            return "Image"
        default:
            var shown = item.text ?? ""
            if store.isMasked(item), revealed != item.id, let finding = store.secretFinding(for: item) {
                shown = finding.masked
            }
            return shown
                .replacingOccurrences(of: "\n", with: " ⏎ ")
                .trimmingCharacters(in: .whitespaces)
        }
    }

    private func subtitle(_ item: ClipboardItem) -> String {
        let time = Date().timeIntervalSince(item.date) < 60
            ? "Just now"
            : RelativeDateTimeFormatter().localizedString(for: item.date, relativeTo: Date())
        var parts: [String] = []
        if store.isMasked(item), let finding = store.secretFinding(for: item) {
            parts.append(finding.label)
        }
        if let app = item.sourceApp { parts.append(app) }
        if let expiresAt = item.expiresAt {
            let minutes = max(1, Int((expiresAt.timeIntervalSinceNow / 60).rounded(.up)))
            parts.append("not saved, gone in \(minutes) min")
        } else {
            parts.append(time)
        }
        return parts.joined(separator: " · ")
    }
}

/// Lists saved entries that look like secrets so the user can delete or keep them.
struct ClipboardSecretReviewView: View {
    @ObservedObject var store: ClipboardHistoryStore
    var onDone: () -> Void
    /// Entries the user unchecked; everything else is deleted on confirm.
    @State private var unchecked: Set<UUID> = []

    var body: some View {
        let found = store.secretsAwaitingReview
        let deleting = Set(found.map(\.id)).subtracting(unchecked)
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(found.count == 1 ? "1 saved item looks like a secret" : "\(found.count) saved items look like secrets")
                    .font(.headline)
                Text("They are stored unencrypted on this Mac. Checked items will be deleted; unchecked ones are kept and stay masked.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(found) { item in
                        row(item)
                    }
                }
            }
            Text("Deleting can’t be undone, and it doesn’t reach Time Machine backups. If a key is still in use, revoke it and make a new one.")
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Not Now") {
                    store.secretReviewDismissed = true
                    onDone()
                }
                if deleting.isEmpty {
                    Button("Keep All") {
                        store.resolveSecretReview(deleting: [])
                        onDone()
                    }
                } else {
                    Button("Delete \(deleting.count)") {
                        store.resolveSecretReview(deleting: deleting)
                        onDone()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func row(_ item: ClipboardItem) -> some View {
        let finding = store.secretFinding(for: item)
        let checked = Binding(
            get: { !unchecked.contains(item.id) },
            set: { if $0 { unchecked.remove(item.id) } else { unchecked.insert(item.id) } }
        )
        return Toggle(isOn: checked) {
            VStack(alignment: .leading, spacing: 3) {
                Text(finding?.label ?? "Secret").font(.system(size: 12, weight: .medium))
                Text(finding?.masked.replacingOccurrences(of: "\n", with: " ") ?? "")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Text(meta(item)).font(.caption2).foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 4)
        }
        .toggleStyle(.checkbox)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }

    private func meta(_ item: ClipboardItem) -> String {
        var parts = [item.sourceApp, item.date.formatted(date: .abbreviated, time: .omitted)].compactMap { $0 }
        if item.isPinned { parts.append("Pinned") }
        return parts.joined(separator: " · ")
    }
}

/// Settings section for Clipboard History.
struct ClipboardSettingsSection: View {
    @ObservedObject var store: ClipboardHistoryStore
    @State private var showingPrivacy = false
    @State private var confirmingClear = false

    var body: some View {
        GroupBox(label: Label("Clipboard History", systemImage: "doc.on.clipboard")) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Toggle("Remember Copied Items", isOn: $store.isEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    Spacer()
                    Button("Privacy…") { showingPrivacy = true }
                        .buttonStyle(.bordered)
                }
                HStack {
                    Picker("Keep", selection: $store.limit) {
                        ForEach([50, 100, 200, 500], id: \.self) { Text("\($0) items").tag($0) }
                    }
                    .frame(width: 180)
                    .disabled(!store.isEnabled)
                    Spacer()
                    Button("Clear History…") { confirmingClear = true }
                        .buttonStyle(.bordered)
                        .disabled(store.items.isEmpty)
                }
                Text("Stored only on this Mac. Things that look like API keys are masked and not saved to disk.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $showingPrivacy) {
            ClipboardPrivacyView(store: store) { showingPrivacy = false }
        }
        .confirmationDialog("Clear clipboard history?", isPresented: $confirmingClear) {
            Button("Clear, Keep Pinned Items") { store.clearUnpinned() }
            Button("Clear Everything, Including Pinned", role: .destructive) { store.clearAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can’t be undone.")
        }
    }
}

/// Privacy options for Clipboard History, shown as a sheet from Settings.
struct ClipboardPrivacyView: View {
    @ObservedObject var store: ClipboardHistoryStore
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Clipboard Privacy").font(.headline)

            VStack(alignment: .leading, spacing: 12) {
                option("Pause recording",
                       "Keeps your history, records nothing new until you turn this off.",
                       isOn: $store.isPaused)
                Divider()
                option("Hide things that look like secrets",
                       "API keys, tokens and private keys are masked, kept in memory only and removed after 10 minutes.",
                       isOn: $store.hidesSecrets)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))

            VStack(alignment: .leading, spacing: 6) {
                Text("Never record copies from").font(.subheadline.weight(.semibold))
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(store.excludedApps) { app in
                        HStack {
                            Text(app.name)
                            Spacer()
                            Button {
                                store.excludedApps.removeAll { $0.id == app.id }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.plain)
                            .foregroundColor(.secondary)
                            .help("Remove \(app.name)")
                            .accessibilityLabel("Remove \(app.name)")
                        }
                        .padding(.vertical, 6)
                        Divider()
                    }
                    Button("Add App…", action: addApp)
                        .buttonStyle(.plain)
                        .foregroundColor(.accentColor)
                        .padding(.vertical, 7)
                }
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("What this can’t catch").font(.caption.weight(.semibold))
                ForEach([
                    "A key inside a screenshot or photo.",
                    "A password or token with no recognizable format.",
                    "The system clipboard itself. A copied key stays pasteable until you copy something else.",
                    "Copies already in Time Machine or other backups.",
                ], id: \.self) { line in
                    Text(line).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))

            HStack {
                Spacer()
                Button("Done", action: onClose)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func option(_ title: String, _ detail: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle(title, isOn: isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        panel.message = "Choose an app whose copies should never be recorded."
        guard panel.runModal() == .OK, let url = panel.url,
              let bundleID = Bundle(url: url)?.bundleIdentifier,
              !store.excludedApps.contains(where: { $0.bundleID == bundleID }) else { return }
        let name = url.deletingPathExtension().lastPathComponent
        store.excludedApps.append(ClipboardExcludedApp(bundleID: bundleID, name: name))
    }
}
