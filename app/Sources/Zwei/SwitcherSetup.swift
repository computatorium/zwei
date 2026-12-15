import AppKit
import ApplicationServices
import CoreGraphics
import SwiftUI

struct SwitcherSetup: View {
    @ObservedObject private var switcher = Switcher.shared
    @State private var review = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            statusView
            Button("Review Window Access…") { review = true }
                .controlSize(.small)
        }
        .sheet(isPresented: $review) { WindowAccess() }
        .onAppear { switcher.start() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in switcher.start() }
    }

    @ViewBuilder private var statusView: some View {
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
                            Button("Allow Accessibility…", action: Switcher.grantAccessibility)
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

private struct WindowAccess: View {
    @Environment(\.dismiss) private var dismiss
    @State private var accessibility = false
    @State private var screen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Window Access").font(.title2.bold())
            permission("Accessibility", granted: accessibility, icon: "accessibility",
                       detail: "Replace Command-Tab and select, move or resize windows.") {
                if accessibility { AppPermissions.openPrivacyPane("Privacy_Accessibility") }
                else { Switcher.grantAccessibility() }
            }
            Divider()
            permission("Screen Recording", granted: screen, icon: "rectangle.dashed.badge.record",
                       detail: "Show clear or blurred window previews. The Glass style works without this access.") {
                if screen { AppPermissions.openScreenRecordingSettings() }
                else { AppPermissions.requestScreenRecording() }
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text("Running Copy").font(.headline)
                let path = Bundle.main.bundleURL.path
                Text(path).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled).help(path)
                Text("If access is missing after an update, remove the older entry in System Settings and add this copy.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                Spacer()
                Button("Check Again", action: check)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 472)
        .onAppear(perform: check)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in check() }
    }

    private func permission(_ name: String, granted: Bool, icon: String, detail: String,
                            action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.title2).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.headline)
                Label(granted ? "Granted" : "Not granted", systemImage: granted ? "checkmark.circle.fill" : "minus.circle")
                    .foregroundStyle(granted ? Color.green : Color.secondary)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(granted ? "Settings…" : "Allow…") { action(); check() }
                .accessibilityLabel(granted ? "Open \(name) settings" : "Allow \(name)")
        }
    }

    private func check() {
        accessibility = AXIsProcessTrusted()
        screen = CGPreflightScreenCaptureAccess()
        Switcher.shared.start()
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
                ViewThatFits(in: .horizontal) {
                    HStack { actions }.fixedSize()
                    VStack(alignment: .leading) { actions }
                }
                .buttonStyle(.bordered)
            }
        }
        .font(.callout)
        .onAppear(perform: recheck)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in recheck() }
    }

    @ViewBuilder private var actions: some View {
        Button("Allow Screen Recording…") { AppPermissions.requestScreenRecording(); recheck() }
        Button("System Settings", action: AppPermissions.openScreenRecordingSettings)
        Button("Check Access", action: recheck)
    }

    private func recheck() { granted = CGPreflightScreenCaptureAccess() }
}
