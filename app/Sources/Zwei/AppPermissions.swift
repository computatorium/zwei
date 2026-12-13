import AppKit
import ApplicationServices

enum AppPermissions {
    /// Shows the system prompt the first time, then opens the pane where it's granted, so only one UI appears.
    static func requestAccessibility() {
        guard !AXIsProcessTrusted() else { return }
        guard firstAsk("zwei.accessibilityAsked") else { return openPrivacyPane("Privacy_Accessibility") }
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    /// Asks once, as macOS shows its prompt only once; after that opens the pane where it's granted.
    static func requestScreenRecording() {
        guard !CGPreflightScreenCaptureAccess() else { return }
        guard firstAsk("zwei.screenRecordingAsked") else { return openScreenRecordingSettings() }
        _ = CGRequestScreenCaptureAccess()
    }

    private static func firstAsk(_ key: String) -> Bool {
        if UserDefaults.standard.bool(forKey: key) { return false }
        UserDefaults.standard.set(true, forKey: key)
        return true
    }

    static func openScreenRecordingSettings() { openPrivacyPane("Privacy_ScreenCapture") }

    static func openPrivacyPane(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }
}
