import Foundation

enum ClipboardFilter: String, CaseIterable, Identifiable {
    case all, photos, text, links

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .photos: return "Photos"
        case .text: return "Text"
        case .links: return "Links"
        }
    }

    func includes(_ item: ClipboardItem) -> Bool {
        switch self {
        case .all: return true
        case .photos: return item.kind == .image
        case .text: return item.kind == .text
        case .links: return item.kind == .link
        }
    }
}

struct ClipboardSection: Identifiable {
    let title: String
    let items: [ClipboardItem]
    var id: String { title }
}

/// Focus and multi-selection for the clipboard list, kept apart from the view
/// so the rules can be tested.
struct ClipboardBrowserState: Equatable {
    var focusedID: UUID?
    var selection: Set<UUID> = []

    /// The entry shown in the preview: the focused one if it is still listed, else the first.
    func focusedItem(in visible: [ClipboardItem]) -> ClipboardItem? {
        visible.first { $0.id == focusedID } ?? visible.first
    }

    mutating func moveFocus(by delta: Int, in visible: [ClipboardItem]) {
        guard let current = focusedItem(in: visible),
              let index = visible.firstIndex(where: { $0.id == current.id }) else { return }
        focusedID = visible[min(max(index + delta, 0), visible.count - 1)].id
    }

    mutating func toggle(_ id: UUID) {
        focusedID = id
        if selection.remove(id) == nil { selection.insert(id) }
    }

    /// Selection never includes rows the user can't see, so bulk actions
    /// can't touch something hidden by a filter, a search or expiry.
    mutating func prune(to visible: [ClipboardItem]) {
        selection.formIntersection(visible.map(\.id))
    }

    static func sections(for items: [ClipboardItem], now: Date = Date(), calendar: Calendar = .current) -> [ClipboardSection] {
        var sections: [ClipboardSection] = []
        let pinned = items.filter(\.isPinned)
        if !pinned.isEmpty { sections.append(ClipboardSection(title: "Pinned", items: pinned)) }

        var order: [Date] = []
        var groups: [Date: [ClipboardItem]] = [:]
        for item in items where !item.isPinned {
            let day = calendar.startOfDay(for: item.date)
            if groups[day] == nil { order.append(day) }
            groups[day, default: []].append(item)
        }
        sections += order.map { day in
            ClipboardSection(title: dayTitle(for: day, now: now, calendar: calendar), items: groups[day] ?? [])
        }
        return sections
    }

    static func dayTitle(for date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = calendar.isDate(date, equalTo: now, toGranularity: .year) ? "MMM d" : "MMM d, yyyy"
        return formatter.string(from: date)
    }
}
