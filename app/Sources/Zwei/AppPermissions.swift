import AppKit
import ApplicationServices

enum AppPermissions {
    static func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(opts) { openPrivacyPane("Privacy_Accessibility") }
    }

    /// Asks once, as macOS shows its prompt only once; after that opens the pane where it's granted.
    static func requestScreenRecording() {
        guard !CGPreflightScreenCaptureAccess() else { return }
        let asked = "zwei.screenRecordingAsked"
        if UserDefaults.standard.bool(forKey: asked) { return openScreenRecordingSettings() }
        UserDefaults.standard.set(true, forKey: asked)
        _ = CGRequestScreenCaptureAccess()
    }

    static func openScreenRecordingSettings() { openPrivacyPane("Privacy_ScreenCapture") }

    static func openPrivacyPane(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }
}
