import SwiftUI
import AppKit

struct MenuBarView: View {
    @EnvironmentObject var viewModel: MenuBarViewModel
    @EnvironmentObject var appDelegate: AppDelegate
    @ObservedObject private var updateController = UpdateController.shared
    @EnvironmentObject var hotkeyManager: HotkeyManager
    @Environment(\.dismiss) private var dismiss: DismissAction
    @State private var showingDatePicker: Bool = false
    @State private var searchText: String = ""
    @AppStorage("panelTab") private var panelTab: PanelTab = .screenshots
    @ObservedObject private var clipboardStore = ClipboardHistoryStore.shared
    @FocusState private var isSearchFocused: Bool

    init(showingDatePicker: Bool = false) {
        _showingDatePicker = State(initialValue: showingDatePicker)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            topBar
            statusBanners
            if panelTab == .screenshots {
                filterAndSearchSection
                historyContent
            } else {
                ClipboardHistoryView(store: clipboardStore) { viewModel.flashCopyToast() }
            }
        }
        .padding(14)
        .frame(width: 560, height: 700)
        .background(Color(NSColor.windowBackgroundColor))
        .onChange(of: panelTab) { _, _ in
            showingDatePicker = false
            viewModel.exitBatchMode()
        }
        .task { await viewModel.refreshIfNeeded() }
        // Selection mode shouldn't survive closing the panel.
        .onDisappear { viewModel.exitBatchMode() }
        .onExitCommand {
            if showingDatePicker {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) { showingDatePicker = false }
            } else if viewModel.isBatchMode {
                viewModel.exitBatchMode()
            }
        }
        .onAppear {
            hotkeyManager.ensureRegistered()
            viewModel.refreshPermissionStatus()
        }
        .overlay {
            if showingDatePicker {
                calendarOverlay
            }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 6) {
                if viewModel.showCopyToast {
                    CopyToastView()
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let msg = viewModel.errorMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.red.opacity(0.85)))
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                if viewModel.isBatchMode {
                    batchDeleteBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.bottom, 12)
            .animation(.easeInOut(duration: 0.2), value: viewModel.errorMessage)
        }
    }

    private var calendarOverlay: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.16)
                .ignoresSafeArea()
                .transition(.opacity)
                .onTapGesture {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                        showingDatePicker = false
                    }
                }

            VStack {
                calendarFloatingCard
                    .padding(.top, 48)
                    .transition(
                        .asymmetric(
                            insertion: .scale(scale: 0.94, anchor: .topTrailing).combined(with: .opacity),
                            removal: .scale(scale: 0.96, anchor: .topTrailing).combined(with: .opacity)
                        )
                    )
                Spacer()
            }
            .padding(.horizontal, 16)
        }
        .zIndex(100)
    }

    private var batchDeleteBar: some View {
        HStack(spacing: 12) {
            Text("\(viewModel.selectedForBatch.count) selected")
                .font(.caption.bold())
            Button("Select All") {
                viewModel.selectAllVisible(visibleItemIDs)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            Spacer()
            Button("Cancel") {
                viewModel.exitBatchMode()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            Button("Move to Trash") {
                viewModel.batchDelete()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(.red)
            .disabled(viewModel.selectedForBatch.isEmpty)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(NSColor.windowBackgroundColor))
                .shadow(color: Color.black.opacity(0.08), radius: 8, y: 4)
        )
        .padding(.horizontal, 12)
    }

    private var tabPicker: some View {
        Picker("", selection: $panelTab) {
            ForEach(PanelTab.allCases) { tab in
                Text(tab.title).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 230)
    }

    /// Same row on both tabs, so switching never moves the tabs.
    private var topBar: some View {
        HStack(spacing: 2) {
            tabPicker
            Spacer()
            Button(action: takeScreenshot) {
                Image(systemName: "plus.viewfinder")
                    .font(.system(size: 17, weight: .medium))
            }
            .buttonStyle(PanelIconButtonStyle())
            .help("Take Screenshot (\(viewModel.currentHotkeyDisplay))")
            .accessibilityLabel("Take Screenshot")
            // A bare-Space shortcut would swallow spaces typed into search, and
            // on the clipboard tab Space selects rows.
            .keyboardShortcut(panelTab == .screenshots && !isSearchFocused ? KeyboardShortcut(.space, modifiers: []) : nil)

            moreMenu
        }
        .background(panelShortcuts)
        .zIndex(1)
    }

    private var moreMenu: some View {
        Menu {
            if panelTab == .screenshots {
                Button(viewModel.isBatchMode ? "Done Selecting" : "Select Screenshots") {
                    if viewModel.isBatchMode { viewModel.exitBatchMode() } else { viewModel.toggleBatchMode() }
                }
            } else if clipboardStore.isEnabled {
                Button(clipboardStore.isPaused ? "Resume Clipboard Recording" : "Pause Clipboard Recording") {
                    clipboardStore.isPaused.toggle()
                }
            }
            Button("Open Screenshot Folder") { viewModel.openScreenshotFolder() }
            Divider()
            Button("Settings\u{2026}", action: openSettings)
                .keyboardShortcut(",", modifiers: .command)
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 30, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More")
    }

    /// Menu items only answer their shortcuts while the menu is open; these
    /// keep ⌘, and ⌘Q working with it closed.
    private var panelShortcuts: some View {
        Group {
            Button("Settings", action: openSettings)
                .keyboardShortcut(",", modifiers: .command)
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func openSettings() {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            appDelegate.openSettingsWindow()
        }
    }

    @ViewBuilder
    private var statusBanners: some View {
        if !viewModel.hasValidFolder {
            folderMissingBanner
                .transition(.move(edge: .top).combined(with: .opacity))
        }

        if viewModel.permissionStatus == .denied {
            permissionWarningBanner
                .transition(.move(edge: .top).combined(with: .opacity))
        }

        if let version = updateController.pendingUpdateVersion {
            updateAvailableBanner(version: version)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var filterAndSearchSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            PanelSearchField(
                prompt: viewModel.browsingByDate ? "Search this date's screenshots" : "Search screenshots",
                text: $searchText
            )
            .focused($isSearchFocused)

            quickFilterRow

            if viewModel.browsingByDate {
                selectedDateRow
            }
        }
    }

    private var quickFilterRow: some View {
        HStack(spacing: 4) {
            PanelFilterTab(title: "All", isSelected: !viewModel.browsingByDate) {
                viewModel.clearDateFilter()
                showingDatePicker = false
            }
            PanelFilterTab(title: "Today", isSelected: viewModel.isTodayFiltered) {
                viewModel.applyToday()
                showingDatePicker = false
            }
            if viewModel.yesterdayScreenshotCount > 0 || viewModel.isYesterdayFiltered {
                PanelFilterTab(title: "Yesterday", isSelected: viewModel.isYesterdayFiltered) {
                    viewModel.applyYesterday()
                    showingDatePicker = false
                }
            }

            Spacer()

            Button(action: toggleDatePicker) {
                Image(systemName: "calendar")
            }
            .buttonStyle(PanelIconButtonStyle())
            .help("Pick a date")
            .accessibilityLabel("Pick a date")
        }
    }

    @ViewBuilder
    private var selectedDateRow: some View {
        if let filterDate = viewModel.appliedDateFilter {
            HStack(spacing: 2) {
                Button {
                    viewModel.selectPreviousRecordedDate()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(viewModel.previousRecordedDate == nil)
                .help(viewModel.previousRecordedDate.map { "Previous date with captures: \(formattedDate($0))" } ?? "No earlier captures")
                .accessibilityLabel("Previous date")

                Text(dateBannerTitle(for: filterDate))
                    .font(.system(size: 12, weight: .medium))

                Button {
                    viewModel.selectNextRecordedDate()
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(viewModel.nextRecordedDate == nil)
                .help(viewModel.nextRecordedDate.map { "Next date with captures: \(formattedDate($0))" } ?? "No later captures")
                .accessibilityLabel("Next date")

                Spacer()

                Button {
                    viewModel.copyLatestScreenshot(on: filterDate)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .help("Copy latest screenshot for this date")
                .accessibilityLabel("Copy latest screenshot for this date")

                Button {
                    viewModel.clearDateFilter()
                    showingDatePicker = false
                } label: {
                    Image(systemName: "xmark")
                }
                .help("Clear date filter (show all)")
                .accessibilityLabel("Clear date filter")
            }
            .buttonStyle(PanelIconButtonStyle())
        }
    }

    @ViewBuilder
    private var historyContent: some View {
        if viewModel.browsingByDate {
            let items = viewModel.filteredHistoryItems(matching: searchText)
            historyScroll(items: items)
        } else if historyIsEmpty {
            emptyMessage(
                icon: "photo.on.rectangle",
                title: "No screenshots yet",
                detail: "Take a screenshot and it shows up here."
            )
        } else {
            let groups = HistorySectionBuilder.gridGroups(from: viewModel.historyRows(matching: searchText))
            if groups.isEmpty {
                emptyMessage(
                    icon: "magnifyingglass",
                    title: "No matching screenshots",
                    detail: "Try a filename, format, or capture time."
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 10) {
                        ForEach(groups) { group in
                            Section {
                                ForEach(group.rows) { row in
                                    switch row {
                                    case .item(let item), .pinnedItem(let item):
                                        historyTile(item: item)
                                    default:
                                        EmptyView()
                                    }
                                }
                            } header: {
                                groupHeader(group.header)
                            }
                        }
                    }
                    .padding(.bottom, viewModel.isBatchMode ? 56 : 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var gridColumns: [GridItem] {
        [GridItem(.flexible(), spacing: 10, alignment: .top), GridItem(.flexible(), spacing: 10, alignment: .top)]
    }

    private func emptyMessage<Actions: View>(
        icon: String,
        title: String,
        detail: String,
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundColor(.secondary)
            Text(title)
                .font(.headline)
            Text(detail)
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            actions()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func updateAvailableBanner(version: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 14))
                .foregroundColor(.accentColor)

            Text("Capture Your Screen \(version) is available.")
                .font(.caption)
                .foregroundColor(.primary)

            Spacer()

            Button(action: { updateController.checkForUpdates() }) {
                Text("Update")
                    .font(.caption.bold())
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.accentColor.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.accentColor.opacity(0.30), lineWidth: 1)
                )
        )
    }

    private var permissionWarningBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 14))
                .foregroundColor(.orange)

            Text("Turn on Screen Recording for this app. Already on? Restart the app.")
                .font(.caption)
                .foregroundColor(.primary)

            Spacer()

            Button(action: { viewModel.openPermissionSettings() }) {
                Text("Open Settings")
                    .font(.caption.bold())
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(action: { viewModel.relaunchApp() }) {
                Text("Restart")
                    .font(.caption.bold())
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.orange.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.orange.opacity(0.30), lineWidth: 1)
                )
        )
    }

    @ViewBuilder
    private func historyScroll(items: [ScreenshotHistoryItem]) -> some View {
        if items.isEmpty {
            emptyMessage(
                icon: searchText.isEmpty ? "calendar.badge.exclamationmark" : "magnifyingglass",
                title: searchText.isEmpty ? "No screenshots on this day" : "No matching screenshots",
                detail: searchText.isEmpty ? "Try another date or clear the filter to browse all captures." : "Try adjusting your search query."
            ) {
                if searchText.isEmpty {
                    Button("Show All Captures") { viewModel.clearDateFilter() }
                        .controlSize(.small)
                } else {
                    Button("Clear Search") { searchText = "" }
                        .controlSize(.small)
                }
            }
        } else {
            ScrollView {
                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 10) {
                    ForEach(items) { item in
                        historyTile(item: item)
                    }
                }
                .padding(.bottom, viewModel.isBatchMode ? 56 : 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func groupHeader(_ row: HistoryListRow) -> some View {
        switch row {
        case .dayHeader(let date, let title, _, _):
            DayHeader(
                title: dayLabel(for: date, fallback: title),
                onFilter: { viewModel.applyDate(date) },
                onCopyLatest: { viewModel.copyLatestScreenshot(on: date) }
            )
        case .pinnedHeader:
            DayHeader(title: "Pinned")
        default:
            EmptyView()
        }
    }

    private func dayLabel(for date: Date, fallback: String) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return fallback
    }

    private func historyTile(item: ScreenshotHistoryItem) -> some View {
        let isPinned = viewModel.isPinned(item.id)

        return ScreenshotTile(
            item: item,
            thumbnail: viewModel.thumbnail(for: item),
            isPinned: isPinned,
            isBatchMode: viewModel.isBatchMode,
            isSelected: viewModel.isBatchMode && viewModel.selectedForBatch.contains(item.id),
            onCopy: { viewModel.copyScreenshot(item) },
            onToggleSelection: {
                if !viewModel.isBatchMode { viewModel.toggleBatchMode() }
                viewModel.toggleSelection(item.id)
            },
            onShowInFinder: { viewModel.showInFinder(item) }
        )
        .contextMenu {
            if !viewModel.isBatchMode {
                Button("Copy") { viewModel.copyScreenshot(item) }
                Button("Open") { viewModel.openScreenshot(item) }
                Button("Show in Finder") { viewModel.showInFinder(item) }
                Button(isPinned ? "Unpin" : "Pin") { viewModel.togglePin(item.id) }
                Divider()
                Button("Select Multiple\u{2026}") { viewModel.toggleBatchMode(); viewModel.toggleSelection(item.id) }
                Button("Move to Trash", role: .destructive) { viewModel.deleteScreenshot(item) }
            }
        }
        .onAppear {
            viewModel.loadThumbnailIfNeeded(for: item)
        }
    }

    /// IDs of cards currently listed (respecting date filter and search).
    private var visibleItemIDs: [String] {
        if viewModel.browsingByDate {
            return viewModel.filteredHistoryItems(matching: searchText).map(\.id)
        }
        return viewModel.historyRows(matching: searchText).compactMap {
            if case .item(let item) = $0 { return item.id }
            return nil
        }
    }

    private var historyIsEmpty: Bool {
        viewModel.historySections.isEmpty
    }

    private static let mediumDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        return f
    }()

    private func formattedDate(_ date: Date) -> String {
        Self.mediumDateFormatter.string(from: date)
    }

    private func dateBannerTitle(for date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return "Today (\(formattedDate(date)))"
        }
        if cal.isDateInYesterday(date) {
            return "Yesterday (\(formattedDate(date)))"
        }
        return formattedDate(date)
    }

    private var calendarFloatingCard: some View {
        CompactCalendarView(
            visibleMonth: $viewModel.visibleMonth,
            selectedDate: $viewModel.selectedDate,
            hasActiveSelection: viewModel.browsingByDate,
            datesWithScreenshots: viewModel.datesWithScreenshots,
            firstWeekdayPreference: viewModel.firstWeekdayPreference,
            onSelectDate: { date in
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    viewModel.applyDate(date)
                    showingDatePicker = false
                }
            },
            onClearFilter: {
                withAnimation(.easeInOut(duration: 0.2)) {
                    viewModel.clearDateFilter()
                    showingDatePicker = false
                }
            },
            onClose: {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                    showingDatePicker = false
                }
            }
        )
        .frame(width: 320)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(NSColor.windowBackgroundColor))
                .shadow(color: Color.black.opacity(0.22), radius: 24, y: 12)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color(NSColor.separatorColor).opacity(0.5), lineWidth: 1)
        )
    }

    private func takeScreenshot() {
        // Without a folder the capture would fail silently after the panel
        // closes — keep the panel open and ask for a folder instead.
        guard viewModel.hasValidFolder else {
            viewModel.chooseScreenshotFolder()
            return
        }
        dismiss()
        // Freeze-frame capture grabs the live display; give the panel's
        // fade-out time to finish so it isn't baked into the screenshot.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            viewModel.startCapture()
        }
    }

    private var folderMissingBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.badge.questionmark")
                .font(.system(size: 14))
                .foregroundColor(.orange)

            Text("Choose where screenshots are saved before capturing.")
                .font(.caption)
                .foregroundColor(.primary)

            Spacer()

            Button(action: { viewModel.chooseScreenshotFolder() }) {
                Text("Choose Folder…")
                    .font(.caption.bold())
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.orange.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.orange.opacity(0.30), lineWidth: 1)
                )
        )
    }

    private func toggleDatePicker() {
        if showingDatePicker {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                showingDatePicker = false
            }
        } else {
            if let filter = viewModel.appliedDateFilter {
                viewModel.selectedDate = filter
                viewModel.visibleMonth = Calendar.current.startOfMonth(for: filter)
            } else {
                viewModel.visibleMonth = Calendar.current.startOfMonth(for: Date())
            }
            withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                showingDatePicker = true
            }
        }
    }
}

// MARK: - Day header

/// Plain section label in the screenshot grid. Clicking it shows only that day.
private struct DayHeader: View {
    let title: String
    var onFilter: (() -> Void)?
    var onCopyLatest: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            if let onFilter {
                Button(action: onFilter) { label }
                    .buttonStyle(.plain)
                    .help("Show only this day")
            } else {
                label
            }
            Spacer()
            if let onCopyLatest, hovering {
                Button(action: onCopyLatest) { Image(systemName: "doc.on.doc") }
                    .buttonStyle(PanelIconButtonStyle())
                    .help("Copy latest screenshot for this date")
                    .accessibilityLabel("Copy latest screenshot for this date")
            }
        }
        .frame(height: 28)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var label: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 3)
    }
}

// MARK: - Compact Calendar View

private struct CalendarDayCell: Identifiable, Equatable {
    let date: Date
    let isCurrentMonth: Bool
    let isToday: Bool
    let isSelected: Bool
    let isFuture: Bool
    let screenshotCount: Int

    var id: TimeInterval { date.timeIntervalSinceReferenceDate }
}

struct CompactCalendarView: View {
    @Binding var visibleMonth: Date
    @Binding var selectedDate: Date
    /// False while browsing "All": no day is filtered, so none should look selected.
    var hasActiveSelection: Bool = true
    let datesWithScreenshots: [Date: Int]
    let firstWeekdayPreference: Int
    let onSelectDate: (Date) -> Void
    let onClearFilter: () -> Void
    let onClose: () -> Void

    @State private var hoveredDate: Date? = nil

    private var calendar: Calendar {
        var cal = Calendar.current
        cal.firstWeekday = firstWeekdayPreference
        return cal
    }

    private var weekdaySymbols: [String] {
        var symbols = calendar.shortStandaloneWeekdaySymbols
        let firstIndex = (calendar.firstWeekday - 1 + symbols.count) % symbols.count
        if firstIndex > 0 {
            symbols = Array(symbols[firstIndex...] + symbols[..<firstIndex])
        }
        return symbols
    }

    private static let monthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMMM yyyy"
        return f
    }()

    private var monthTitle: String {
        Self.monthFormatter.string(from: visibleMonth)
    }

    private var isViewingCurrentMonth: Bool {
        calendar.isDate(visibleMonth, equalTo: Date(), toGranularity: .month)
    }

    private var canShowNextMonth: Bool {
        let currentMonth = calendar.startOfMonth(for: Date())
        return visibleMonth < currentMonth
    }

    private var monthCells: [CalendarDayCell] {
        guard let monthInterval = calendar.dateInterval(of: .month, for: visibleMonth) else {
            return []
        }

        let firstDayOfMonth = monthInterval.start
        let weekdayOfFirstDay = calendar.component(.weekday, from: firstDayOfMonth)
        let daysToSubtract = (weekdayOfFirstDay - calendar.firstWeekday + 7) % 7

        guard let gridStartDate = calendar.date(byAdding: .day, value: -daysToSubtract, to: firstDayOfMonth) else {
            return []
        }

        let daysInMonth = calendar.range(of: .day, in: .month, for: visibleMonth)?.count ?? 30
        let totalCellsNeeded = daysToSubtract + daysInMonth
        let numberOfWeeks = (totalCellsNeeded + 6) / 7
        let totalCells = numberOfWeeks * 7

        let today = calendar.startOfDay(for: Date())
        let startOfSelected = calendar.startOfDay(for: selectedDate)

        var cells: [CalendarDayCell] = []
        cells.reserveCapacity(totalCells)

        for i in 0..<totalCells {
            guard let cellDate = calendar.date(byAdding: .day, value: i, to: gridStartDate) else { continue }
            let normalizedDate = calendar.startOfDay(for: cellDate)
            let isCurrentMonth = calendar.isDate(normalizedDate, equalTo: visibleMonth, toGranularity: .month)
            let isToday = calendar.isDate(normalizedDate, inSameDayAs: today)
            let isSelected = hasActiveSelection && calendar.isDate(normalizedDate, inSameDayAs: startOfSelected)
            let isFuture = normalizedDate > today
            let count = datesWithScreenshots[normalizedDate] ?? 0

            cells.append(
                CalendarDayCell(
                    date: normalizedDate,
                    isCurrentMonth: isCurrentMonth,
                    isToday: isToday,
                    isSelected: isSelected,
                    isFuture: isFuture,
                    screenshotCount: count
                )
            )
        }
        return cells
    }

    var body: some View {
        VStack(spacing: 12) {
            // Month Header
            HStack {
                Text(monthTitle)
                    .font(.headline.bold())
                    .foregroundColor(.primary)

                Spacer()

                if !isViewingCurrentMonth {
                    Button(action: jumpToCurrentMonth) {
                        Text("Today's Month")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.accentColor)
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 4)
                }

                Button(action: showPreviousMonth) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
                .background(Circle().fill(Color.secondary.opacity(0.1)))

                Button(action: showNextMonth) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundColor(canShowNextMonth ? .secondary : .secondary.opacity(0.25))
                .disabled(!canShowNextMonth)
                .background(Circle().fill(Color.secondary.opacity(canShowNextMonth ? 0.1 : 0.03)))
            }

            // Weekdays + Day Cells
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 6) {
                ForEach(weekdaySymbols, id: \.self) { day in
                    Text(day)
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                }

                ForEach(monthCells) { cell in
                    dayCellView(cell: cell)
                }
            }

            Divider()
                .padding(.vertical, 2)

            // Footer shortcuts
            HStack {
                Button("Show All") {
                    onClearFilter()
                }
                .buttonStyle(.borderless)
                .font(.caption.weight(.medium))
                .foregroundColor(.accentColor)

                Spacer()

                Button("Today") {
                    let today = calendar.startOfDay(for: Date())
                    selectedDate = today
                    onSelectDate(today)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Close") {
                    onClose()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .onExitCommand {
            onClose()
        }
    }

    private func dayCellView(cell: CalendarDayCell) -> some View {
        Button(action: {
            guard !cell.isFuture else { return }
            selectedDate = cell.date
            onSelectDate(cell.date)
        }) {
            ZStack {
                if cell.isSelected {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 32, height: 32)
                } else if cell.isToday {
                    Circle()
                        .stroke(Color.accentColor, lineWidth: 1.5)
                        .frame(width: 32, height: 32)
                } else if cell.screenshotCount > 0 {
                    Circle()
                        .fill(Color.accentColor.opacity(0.10))
                        .frame(width: 32, height: 32)
                }

                if hoveredDate == cell.date && !cell.isSelected && !cell.isFuture {
                    Circle()
                        .fill(Color.primary.opacity(0.06))
                        .frame(width: 32, height: 32)
                }

                Text("\(calendar.component(.day, from: cell.date))")
                    .font(.system(size: 13, weight: cell.isSelected ? .bold : (cell.screenshotCount > 0 ? .semibold : .regular)))
                    .foregroundColor(cellTextColor(cell))

                if cell.screenshotCount > 0 {
                    Circle()
                        .fill(cell.isSelected ? Color.white : Color.accentColor)
                        .frame(width: 4, height: 4)
                        .offset(y: 10)
                }
            }
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(cell.isFuture)
        .onHover { hovering in
            if hovering {
                hoveredDate = cell.date
            } else if hoveredDate == cell.date {
                hoveredDate = nil
            }
        }
        .help(cellTooltip(cell))
    }

    private func cellTextColor(_ cell: CalendarDayCell) -> Color {
        if cell.isFuture {
            return .secondary.opacity(0.25)
        }
        if cell.isSelected {
            return .white
        }
        if !cell.isCurrentMonth {
            return .secondary.opacity(0.4)
        }
        if cell.screenshotCount > 0 {
            return .primary
        }
        return .secondary
    }

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        return f
    }()

    private func cellTooltip(_ cell: CalendarDayCell) -> String {
        let dateStr = Self.shortDateFormatter.string(from: cell.date)
        if cell.screenshotCount > 0 {
            return "\(dateStr): \(cell.screenshotCount) screenshot\(cell.screenshotCount == 1 ? "" : "s")"
        }
        return dateStr
    }

    private func showPreviousMonth() {
        guard let newMonth = calendar.date(byAdding: .month, value: -1, to: visibleMonth) else { return }
        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            visibleMonth = calendar.startOfMonth(for: newMonth)
        }
    }

    private func showNextMonth() {
        guard canShowNextMonth else { return }
        guard let newMonth = calendar.date(byAdding: .month, value: 1, to: visibleMonth) else { return }
        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            visibleMonth = calendar.startOfMonth(for: newMonth)
        }
    }

    private func jumpToCurrentMonth() {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            visibleMonth = calendar.startOfMonth(for: Date())
        }
    }
}

// MARK: - Settings View

struct SettingsView: View {
    private var updateStatusText: String {
        var text = "Version \(updateController.currentVersion)"
        if let date = updateController.lastUpdateCheckDate {
            text += " · Last checked \(date.formatted(.relative(presentation: .named)))"
        }
        return text
    }

    @EnvironmentObject var viewModel: MenuBarViewModel
    @EnvironmentObject var hotkeyManager: HotkeyManager
    @EnvironmentObject var launchAtLoginManager: LaunchAtLoginManager
    @State private var showHotkeySettings: Bool = false
    @ObservedObject private var updateController = UpdateController.shared
    var onClose: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            GroupBox(label: Label("General", systemImage: "slider.horizontal.3")) {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Launch at Login", isOn: $launchAtLoginManager.isEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    Text("Automatically start the app when you sign in.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if updateController.isActive {
                GroupBox(label: Label("Updates", systemImage: "arrow.down.circle")) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Toggle("Check for Updates Automatically", isOn: $updateController.automaticallyChecksForUpdates)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                            Spacer()
                            Button("Check Now") { updateController.checkForUpdates() }
                                .buttonStyle(.bordered)
                                .disabled(!updateController.canCheckForUpdates)
                        }
                        Text(updateStatusText)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            ClipboardSettingsSection(store: ClipboardHistoryStore.shared)

            GroupBox(label: Label("Screenshot Shortcut", systemImage: "keyboard")) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Current Shortcut")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Text(viewModel.currentHotkeyDisplay)
                                .font(.system(.title3, design: .monospaced).bold())
                                .foregroundColor(.primary)
                        }
                        Spacer()
                        Button("Customize…") {
                            showHotkeySettings = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                    }
                    .padding(.vertical, 6)
                }
                .padding(.horizontal, 4)
                .sheet(isPresented: $showHotkeySettings) {
                    HotkeySettingsView()
                        .environmentObject(hotkeyManager)
                }
            }

            GroupBox(label: Label("Save Location", systemImage: "folder")) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Current Path")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Text(viewModel.screenshotFolderDisplay)
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 240, alignment: .leading)
                        }
                        Spacer()
                        Button("Browse…") {
                            viewModel.chooseScreenshotFolder()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                    }
                    .padding(.vertical, 4)

                    HStack(spacing: 4) {
                        Text("Suggested: ~/Pictures/Screenshots")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("Use Suggested Folder\u{2026}") {
                            viewModel.resetToDefaultFolder()
                        }
                        .font(.caption2)
                        .buttonStyle(.plain)
                        .foregroundColor(.accentColor)
                    }
                }
                .padding(.horizontal, 4)
            }

            GroupBox(label: Label("Calendar", systemImage: "calendar")) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("First Weekday", selection: $viewModel.firstWeekdayPreference) {
                        Text("Sunday").tag(1)
                        Text("Monday").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 240)
                    Text("Changes take effect immediately in the date picker.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox(label: Label("Image Format", systemImage: "photo")) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Save Format", selection: $viewModel.saveFormatPreference) {
                        Text("PNG").tag(SaveFormat.png)
                        Text("JPEG").tag(SaveFormat.jpeg)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 200)
                    Text("PNG preserves quality; JPEG produces smaller files.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox(label: Label("Export", systemImage: "square.and.arrow.up")) {
                VStack(alignment: .leading, spacing: 10) {
                    Button("Export History to JSON…") {
                        viewModel.exportHistoryToJSON()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    Text("Exports screenshot paths and metadata to a JSON file.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Text("Tip: You can point save location to iCloud Drive or any other folder.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .italic()
                Spacer()
                Button("Done") { onClose() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        // Let height follow content; a fixed 420pt clipped the six groups.
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }
}
