import AppKit
import CoreGraphics
import SwiftUI

struct SwitcherSetup: View {
    @ObservedObject private var switcher = Switcher.shared

    var body: some View {
        if let status = switcher.captureStatus {
            VStack(alignment: .leading, spacing: 6) {
                Text(status.message)
                    .foregroundStyle(.secondary)
                if status.state == .needsAccessibility {
                    Text("If Zwei is already enabled in Accessibility, remove that entry and add the installed copy again.")
                        .foregroundStyle(.secondary)
                    if status.appPath != SwitcherCapture.canonicalPath {
                        Text("Running from \(status.appPath). If you installed Zwei in Applications, open that copy before granting access.")
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                if status.state == .needsAccessibility || status.state == .unavailable {
                    HStack {
                        if status.state == .needsAccessibility {
                            Button("Open Accessibility Settings", action: Switcher.grantAccessibility)
                        }
                        Button("Retry") { switcher.start() }
                    }
                    .buttonStyle(.bordered)
                }
            }
            .font(.callout)
        }
    }
}

struct SwitcherPreviewSetup: View {
    @State private var granted: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if granted == true {
                Text("Screen Recording access is enabled for window previews.")
                    .foregroundStyle(.secondary)
            } else if granted == false {
                Text("Window previews need Screen Recording. Enable Zwei in System Settings › Privacy & Security › Screen & System Audio Recording.")
                    .foregroundStyle(.secondary)
                Text("If Zwei is missing or an older copy is enabled, add the copy you use. Quit and reopen Zwei if macOS asks.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Allow Screen Recording…") {
                        AppPermissions.requestScreenRecording()
                        recheck()
                    }
                    Button("System Settings", action: AppPermissions.openScreenRecordingSettings)
                    Button("Check Access", action: recheck)
                }
                .buttonStyle(.bordered)
            }
        }
        .font(.callout)
        .onAppear(perform: recheck)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in recheck() }
    }

    private func recheck() { granted = CGPreflightScreenCaptureAccess() }
}
