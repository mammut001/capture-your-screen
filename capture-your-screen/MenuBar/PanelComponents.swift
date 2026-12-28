import SwiftUI
import AppKit

/// Borderless icon button that shows a soft background under the pointer.
struct PanelIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverLabel(configuration: configuration)
    }

    private struct HoverLabel: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(isEnabled ? .secondary : .secondary.opacity(0.35))
                .frame(width: 30, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(fillOpacity))
                )
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }

        private var fillOpacity: Double {
            guard isEnabled else { return 0 }
            if configuration.isPressed { return 0.11 }
            return hovering ? 0.06 : 0
        }
    }
}

/// Search field used by both tabs of the menu bar panel.
struct PanelSearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }
}

/// One option in a row of text-only filters. Only weight and color mark the active one.
struct PanelFilterTab: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .foregroundColor(isSelected ? .primary : .secondary)
                .padding(.horizontal, 6)
                .frame(height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A screenshot in the history grid. Clicking copies it; the other actions
/// appear under the pointer so the grid stays quiet at rest.
struct ScreenshotTile: View {
    let item: ScreenshotHistoryItem
    let thumbnail: NSImage?
    let previewFailed: Bool
    let isPinned: Bool
    let isBatchMode: Bool
    let isSelected: Bool
    let onCopy: () -> Void
    let onToggleSelection: () -> Void
    let onShowInFinder: () -> Void

    @State private var hovering: Bool

    init(item: ScreenshotHistoryItem, thumbnail: NSImage?, previewFailed: Bool, isPinned: Bool, isBatchMode: Bool, isSelected: Bool,
         initiallyHovering: Bool = false,
         onCopy: @escaping () -> Void, onToggleSelection: @escaping () -> Void, onShowInFinder: @escaping () -> Void) {
        self.item = item
        self.thumbnail = thumbnail
        self.previewFailed = previewFailed
        self.isPinned = isPinned
        self.isBatchMode = isBatchMode
        self.isSelected = isSelected
        self.onCopy = onCopy
        self.onToggleSelection = onToggleSelection
        self.onShowInFinder = onShowInFinder
        _hovering = State(initialValue: initiallyHovering)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button(action: isBatchMode ? onToggleSelection : onCopy) {
                preview
            }
            .buttonStyle(.plain)
            .help(helpText)
            .accessibilityLabel("Screenshot, \(item.displayTime)")
            .accessibilityAction(named: "Show in Finder", onShowInFinder)
            .accessibilityAction(named: isSelected ? "Deselect" : "Select", onToggleSelection)
            .overlay(alignment: .topLeading) {
                if isBatchMode || hovering { selectionButton }
            }
            .overlay(alignment: .topTrailing) {
                if hovering && !isBatchMode { hoverActions }
            }

            HStack(spacing: 5) {
                Text(item.displayTime).monospacedDigit()
                if isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9))
                        .accessibilityLabel("Pinned")
                }
            }
            .font(.system(size: 11))
            .foregroundColor(.secondary)
            .padding(.horizontal, 3)
        }
        .onHover { hovering = $0 }
    }

    private var helpText: String {
        let details = [item.formattedFileSize, item.formatLabel].compactMap { $0 }.joined(separator: " · ")
        return (isBatchMode ? "Click to select" : "Click to copy") + " · " + details
    }

    private var preview: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return ZStack {
            shape.fill(Color.primary.opacity(hovering ? 0.075 : 0.045))
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .interpolation(.medium)
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .padding(6)
            } else if previewFailed {
                VStack(spacing: 6) {
                    Image(systemName: "photo.badge.exclamationmark")
                    Text("Preview unavailable").font(.caption)
                }
                .foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        // Fixed height keeps lazy grid metrics stable while scrolling.
        .frame(maxWidth: .infinity)
        .frame(height: 148)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.accentColor, lineWidth: isSelected ? 2 : 0))
        .contentShape(shape)
    }

    private var selectionButton: some View {
        Button(action: onToggleSelection) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 18))
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                .background(Circle().fill(Color(NSColor.windowBackgroundColor).opacity(0.9)))
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isSelected ? "Deselect" : "Select")
    }

    private var hoverActions: some View {
        HStack(spacing: 0) {
            Button(action: onCopy) { Image(systemName: "doc.on.doc") }
                .help("Copy")
                .accessibilityLabel("Copy")
            Button(action: onShowInFinder) { Image(systemName: "folder") }
                .help("Show in Finder")
                .accessibilityLabel("Show in Finder")
        }
        .buttonStyle(PanelIconButtonStyle())
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(NSColor.windowBackgroundColor).opacity(0.94))
        )
        .padding(5)
    }
}
