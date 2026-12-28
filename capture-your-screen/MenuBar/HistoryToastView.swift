import SwiftUI
import AppKit

enum HistoryToast {
    case copiedScreenshot
    case copiedClipboardContent
    case movedToTrash(count: Int)

    var icon: String {
        switch self {
        case .copiedScreenshot: return "doc.on.doc.fill"
        case .copiedClipboardContent: return "doc.on.clipboard.fill"
        case .movedToTrash: return "trash.fill"
        }
    }

    var title: String {
        switch self {
        case .copiedScreenshot, .copiedClipboardContent: return "Copied"
        case .movedToTrash: return "Moved to Trash"
        }
    }

    var detail: String {
        switch self {
        case .copiedScreenshot: return "Screenshot copied to clipboard"
        case .copiedClipboardContent: return "Ready to paste"
        case .movedToTrash(let count): return count == 1 ? "1 screenshot" : "\(count) screenshots"
        }
    }
}

struct HistoryToastView: View {
    let toast: HistoryToast

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.icon)
                .foregroundColor(.green)
            VStack(alignment: .leading, spacing: 1) {
                Text(toast.title)
                    .font(.caption.bold())
                Text(toast.detail)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.green)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(NSColor.windowBackgroundColor))
                .shadow(radius: 6, y: 2)
        )
        .padding(.horizontal, 16)
    }
}
