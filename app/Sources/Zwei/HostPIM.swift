import AppKit
import Contacts
import EventKit

/// Calendar, Reminders and Contacts permission state for `perm:` requirements.
enum PIM {
    private static let store = EKEventStore()
    private static let contacts = CNContactStore()

    static func status(_ name: String) -> String {
        switch name {
        case "calendar", "reminders":
            switch EKEventStore.authorizationStatus(for: name == "calendar" ? .event : .reminder) {
            case .fullAccess: return "granted"
            case .notDetermined: return "unknown"
            case .writeOnly: return "limited"
            default: return "denied"
            }
        case "contacts":
            switch CNContactStore.authorizationStatus(for: .contacts) {
            case .authorized, .limited: return "granted"
            case .notDetermined: return "unknown"
            default: return "denied"
            }
        default: return "unknown"
        }
    }

    /// Prompts once when undetermined; returns false when the user must go to Settings.
    static func ask(_ name: String) -> Bool {
        guard status(name) == "unknown" else { return false }
        NSApp.activate()
        switch name {
        case "calendar": store.requestFullAccessToEvents { _, _ in }
        case "reminders": store.requestFullAccessToReminders { _, _ in }
        case "contacts": contacts.requestAccess(for: .contacts) { _, _ in }
        default: return false
        }
        return true
    }
}
