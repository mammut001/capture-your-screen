import Foundation
import AppKit
import CoreGraphics
import ScreenCaptureKit

/// Tracks Screen Recording permission state. Must be a class (not struct) because
/// it is stored as a `let` in CaptureCoordinator and needs shared mutability.
final class PermissionManager {
    private static let hasRequestedAccessKey = "PermissionManager.hasRequestedScreenRecordingAccess"

    /// Tracks whether we have already prompted / requested Screen Recording access.
    /// `CGPreflightScreenCaptureAccess()` returns false for both "never asked" and "denied",
    /// so we need this flag to distinguish the two states across launches.
    private var hasRequestedAccess: Bool {
        get { UserDefaults.standard.bool(forKey: Self.hasRequestedAccessKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.hasRequestedAccessKey) }
    }

    /// Check Screen Recording permission synchronously.
    /// - `.granted`: CGPreflight returns true
    /// - `.notDetermined`: CGPreflight returns false AND we haven't requested yet
    /// - `.denied`: CGPreflight returns false AND we have already requested
    var screenRecordingStatus: PermissionStatus {
        if verifiedByScreenCaptureKit || CGPreflightScreenCaptureAccess() {
            return .granted
        }
        return hasRequestedAccess ? .denied : .notDetermined
    }

    /// Set when ScreenCaptureKit itself confirmed access. `CGPreflightScreenCaptureAccess()`
    /// caches its answer per process and is often still false after the user turns
    /// the switch on (or after an update replaced the app), even though capture works.
    private(set) var verifiedByScreenCaptureKit = false

    /// Ask ScreenCaptureKit directly — the source of truth for whether capture works.
    /// Only call once access has been requested, so it never triggers a first-time prompt.
    func verifyWithScreenCaptureKit() async -> Bool {
        do {
            _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            verifiedByScreenCaptureKit = true
            hasRequestedAccess = true
            return true
        } catch {
            verifiedByScreenCaptureKit = false
            return false
        }
    }

    /// Forget a previous positive check (capture was refused after all).
    func invalidateVerification() {
        verifiedByScreenCaptureKit = false
    }

    /// Quit and reopen the app so macOS applies a newly granted permission.
    func relaunchApp() {
        let bundlePath = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }

    /// Re-evaluate TCC state. Call after returning from System Settings or when the app becomes active.
    @discardableResult
    func refresh() -> PermissionStatus {
        screenRecordingStatus
    }

    /// Request Screen Recording permission. Shows the system prompt if not yet determined.
    /// Returns true if permission is now granted.
    ///
    /// Note: On macOS, enabling Screen Recording in System Settings often does not take
    /// effect for the *currently running* process. A full quit + relaunch may still be required
    /// even when the toggle is already ON.
    @discardableResult
    func requestScreenRecordingAccess() -> Bool {
        hasRequestedAccess = true
        return CGRequestScreenCaptureAccess()
    }

    /// Open System Settings → Privacy & Security → Screen Recording.
    func openScreenRecordingSettings() {
        let urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    /// Show a blocking alert guiding the user to grant Screen Recording permission.
    @MainActor
    func showPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = "Screen Recording Permission Required"
        alert.informativeText =
            "Capture Your Screen needs Screen Recording permission to capture your screen.\n\n" +
            "1. Click Open System Settings and turn on “capture-your-screen”.\n" +
            "2. Come back and click Restart App.\n\n" +
            "If the switch is already on, just click Restart App."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Restart App")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: openScreenRecordingSettings()
        case .alertSecondButtonReturn: relaunchApp()
        default: break
        }
    }
}

enum PermissionStatus: Equatable {
    case granted
    case denied
    case notDetermined
}
