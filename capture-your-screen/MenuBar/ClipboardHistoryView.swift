import SwiftUI
import AppKit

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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !store.isEnabled {
                disabledState
            } else {
                searchBar
                if store.accessDenied { deniedBanner }
                list
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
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
                        iconButton(item.isPinned ? "pin.slash" : "pin", help: item.isPinned ? "Unpin" : "Pin") {
                            store.togglePin(item)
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
        .onHover { hovered = $0 ? item.id : (hovered == item.id ? nil : hovered) }
        .help("Click to copy")
        .contextMenu {
            Button("Copy") { store.copy(item); onCopied() }
            Button(item.isPinned ? "Unpin" : "Pin") { store.togglePin(item) }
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
            return (item.text ?? "")
                .replacingOccurrences(of: "\n", with: " ⏎ ")
                .trimmingCharacters(in: .whitespaces)
        }
    }

    private func subtitle(_ item: ClipboardItem) -> String {
        let time = Date().timeIntervalSince(item.date) < 60
            ? "Just now"
            : RelativeDateTimeFormatter().localizedString(for: item.date, relativeTo: Date())
        if let app = item.sourceApp { return "\(app) · \(time)" }
        return time
    }
}

/// Settings section for Clipboard History.
struct ClipboardSettingsSection: View {
    @ObservedObject var store: ClipboardHistoryStore

    var body: some View {
        GroupBox(label: Label("Clipboard History", systemImage: "doc.on.clipboard")) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Remember Copied Items", isOn: $store.isEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                HStack {
                    Picker("Keep", selection: $store.limit) {
                        ForEach([50, 100, 200, 500], id: \.self) { Text("\($0) items").tag($0) }
                    }
                    .frame(width: 180)
                    .disabled(!store.isEnabled)
                    Spacer()
                    Button("Clear History") { store.clearUnpinned() }
                        .buttonStyle(.bordered)
                        .disabled(store.items.isEmpty)
                }
                Text("Stored only on this Mac. Pinned items are kept. Items marked concealed by password managers are never saved.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
