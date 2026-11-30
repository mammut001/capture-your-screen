import AppKit
import Combine
import Sparkle

/// In-app updates via Sparkle 2 (same approach as Kanjo).
///
/// The feed is `appcast.xml` uploaded next to each GitHub release. This is a
/// menu bar app (`LSUIElement`), so a scheduled check that finds an update
/// would otherwise open Sparkle's window behind every other app. With gentle
/// reminders we instead show an "Update available" row in the menu bar panel;
/// clicking it brings Sparkle's window to the front.
///
/// Only starts from a real `.app` whose Info.plist has a feed URL and a public key.
@MainActor
final class UpdateController: NSObject, ObservableObject {
    static let shared = UpdateController()

    let isActive: Bool

    @Published private(set) var canCheckForUpdates = false
    @Published var automaticallyChecksForUpdates = false {
        didSet {
            guard updaterController?.updater.automaticallyChecksForUpdates != automaticallyChecksForUpdates else { return }
            updaterController?.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
    }
    @Published private(set) var lastUpdateCheckDate: Date?
    /// Version found by a scheduled check that the user has not looked at yet.
    @Published private(set) var pendingUpdateVersion: String?

    private var updaterController: SPUStandardUpdaterController?
    private var cancellables = Set<AnyCancellable>()

    private override init() {
        let info = Bundle.main.infoDictionary
        let feed = (info?["SUFeedURL"] as? String) ?? ""
        let key = (info?["SUPublicEDKey"] as? String) ?? ""
        isActive = Bundle.main.bundleURL.pathExtension == "app"
            && feed.hasPrefix("https://")
            && !key.isEmpty
            && NSClassFromString("XCTestCase") == nil
        super.init()
        guard isActive else { return }

        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: self
        )
        updaterController = controller
        let updater = controller.updater
        canCheckForUpdates = updater.canCheckForUpdates
        automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        lastUpdateCheckDate = updater.lastUpdateCheckDate

        updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.canCheckForUpdates = $0 }
            .store(in: &cancellables)
        updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                guard let self, self.automaticallyChecksForUpdates != value else { return }
                self.automaticallyChecksForUpdates = value
            }
            .store(in: &cancellables)
        updater.publisher(for: \.lastUpdateCheckDate)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.lastUpdateCheckDate = $0 }
            .store(in: &cancellables)
    }

    /// User-initiated check; also brings an already-found update to the front.
    func checkForUpdates() {
        guard let updater = updaterController?.updater else { return }
        pendingUpdateVersion = nil
        NSApp.activate(ignoringOtherApps: true)
        updater.checkForUpdates()
    }

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }
}

extension UpdateController: SPUStandardUserDriverDelegate {
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        // Right after launch Sparkle can show its window in focus; otherwise
        // we surface the update as a row in the menu bar panel.
        immediateFocus
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard !state.userInitiated, !handleShowingUpdate else { return }
        let version = update.displayVersionString
        MainActor.assumeIsolated { self.pendingUpdateVersion = version }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { self.pendingUpdateVersion = nil }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { self.pendingUpdateVersion = nil }
    }
}
