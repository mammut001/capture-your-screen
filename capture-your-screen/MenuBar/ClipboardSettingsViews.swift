import SwiftUI
import AppKit
import UniformTypeIdentifiers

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
