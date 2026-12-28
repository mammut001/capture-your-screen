import Foundation
import AppKit

enum HistoryEmptyState {
    case noCaptures, emptyDay, noMatches

    init(query: String, browsingByDate: Bool) {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self = browsingByDate ? .emptyDay : .noCaptures
        } else {
            self = .noMatches
        }
    }
}

/// One row in the default multi-day history scroll list.
/// Flattening headers + cards lets `LazyVStack` virtualize each card independently
/// instead of materializing an entire day at once.
enum HistoryListRow: Identifiable, Equatable {
    case dayHeader(date: Date, title: String, subtitle: String, count: Int)
    case item(ScreenshotHistoryItem)
    /// "Pinned" group shown above the day sections; items also stay in their day.
    case pinnedHeader(count: Int)
    case pinnedItem(ScreenshotHistoryItem)

    var id: String {
        switch self {
        case .pinnedHeader:
            return "pinned-header"
        case .pinnedItem(let item):
            return "pinned-\(item.id)"
        case .dayHeader(let date, _, _, _):
            return "day-\(date.timeIntervalSinceReferenceDate)"
        case .item(let item):
            return "item-\(item.id)"
        }
    }
}

/// A header and the screenshots listed under it in the grid.
struct HistoryGridGroup: Identifiable, Equatable {
    let header: HistoryListRow
    var rows: [HistoryListRow]

    var id: String { header.id }
}

/// Pure helpers for history list structure. Thumbnail images are intentionally
/// not part of section identity — previews live in a separate map.
enum HistorySectionBuilder {
    /// Stable membership signature for the screenshot set (order-sensitive ids).
    static func membershipSignature(for records: [ScreenshotRecord]) -> [String] {
        records.map(\.id)
    }

    /// Whether two record lists represent the same set of files in the same order.
    static func membershipEquals(_ lhs: [ScreenshotRecord], _ rhs: [ScreenshotRecord]) -> Bool {
        membershipSignature(for: lhs) == membershipSignature(for: rhs)
    }

    /// Group records into day sections without embedding thumbnail images.
    /// Every item is retained in its calendar-day section (no truncation).
    static func sections(
        from records: [ScreenshotRecord],
        calendar: Calendar = .current
    ) -> [ScreenshotDaySection] {
        let items = records.map { $0.toHistoryItem() }
        let groupedByDay = Dictionary(grouping: items) { item in
            calendar.startOfDay(for: item.date)
        }

        return groupedByDay
            .map { date, dayItems in
                ScreenshotDaySection(
                    date: date,
                    items: dayItems.sorted { $0.date > $1.date }
                )
            }
            .sorted { $0.date > $1.date }
    }

    /// Flatten day sections into lazy-scroll rows: one header per day, then every item.
    static func flatRows(from sections: [ScreenshotDaySection]) -> [HistoryListRow] {
        var rows: [HistoryListRow] = []
        rows.reserveCapacity(sections.reduce(0) { $0 + 1 + $1.items.count })
        for section in sections {
            rows.append(
                .dayHeader(
                    date: section.date,
                    title: section.title,
                    subtitle: section.subtitle,
                    count: section.items.count
                )
            )
            for item in section.items {
                rows.append(.item(item))
            }
        }
        return rows
    }

    /// Filters complete day sections so a search never leaves orphan headers.
    /// Rebuilding rows from the filtered sections also keeps per-day counts accurate.
    static func filteredRows(
        from sections: [ScreenshotDaySection],
        matching query: String
    ) -> [HistoryListRow] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedQuery.isEmpty else { return flatRows(from: sections) }

        let filteredSections = sections.compactMap { section -> ScreenshotDaySection? in
            let matchingItems = section.items.filter { item in
                item.filename.lowercased().contains(normalizedQuery)
                    || item.displayTime.lowercased().contains(normalizedQuery)
            }
            guard !matchingItems.isEmpty else { return nil }
            return ScreenshotDaySection(date: section.date, items: matchingItems)
        }
        return flatRows(from: filteredSections)
    }

    /// Splits flat rows into header + items groups for the two-column grid.
    static func gridGroups(from rows: [HistoryListRow]) -> [HistoryGridGroup] {
        var groups: [HistoryGridGroup] = []
        for row in rows {
            switch row {
            case .dayHeader, .pinnedHeader:
                groups.append(HistoryGridGroup(header: row, rows: []))
            case .item, .pinnedItem:
                guard !groups.isEmpty else { continue }
                groups[groups.count - 1].rows.append(row)
            }
        }
        return groups
    }

    /// Apply one thumbnail into a map without touching list structure.
    static func applyingThumbnail(
        _ image: NSImage,
        for id: String,
        to map: [String: NSImage]
    ) -> [String: NSImage] {
        var next = map
        next[id] = image
        return next
    }
}
