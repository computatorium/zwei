import AppKit
import Contacts
import EventKit

/// Calendar, Reminders and Contacts permission state for `perm:` requirements.
enum PIM {
    private static let store = EKEventStore()
    private static let contacts = CNContactStore()
    private static let calendarQueue = DispatchQueue(label: "zwei.calendar", qos: .userInitiated)
    private static let calendarStore = EKEventStore()
    private static var calendarCache: (start: Date, end: Date, at: TimeInterval, rows: [[String: Any]])?
    private static var calendarObserver: NSObjectProtocol?
    private static var calendarRequests: [[String: Any]] = []
    private static let links = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func install() {
        Host.on("calendar.events") { args in
            guard args["_reply"] != nil else { return ["error": "Load events in a task"] }
            let days = min(90, max(1, args.int("days", 1)))
            return Host.off(args, calendarQueue) { events(days) }
        }
        Host.on("calendar.access") { args in
            guard args["_reply"] != nil else { return nil }
            let state = status("calendar")
            guard state == "unknown" else {
                DispatchQueue.main.async { Host.reply(args, ["status": state]) }
                return nil
            }
            calendarRequests.append(args)
            guard calendarRequests.count == 1 else { return nil }
            NSApp.activate()
            store.requestFullAccessToEvents { _, error in
                DispatchQueue.main.async {
                    let requests = calendarRequests
                    calendarRequests.removeAll()
                    var result = ["status": status("calendar")]
                    if error != nil, result["status"] == "unknown" {
                        result["error"] = "Could not request Calendar access"
                    }
                    requests.forEach { Host.reply($0, result) }
                }
            }
            return nil
        }
    }

    private static func events(_ days: Int) -> [String: Any] {
        let state = status("calendar")
        guard state == "granted" else {
            calendarCache = nil
            return ["status": state]
        }
        let cal = Calendar.current
        let start = cal.startOfDay(for: Date())
        guard let end = cal.date(byAdding: .day, value: days, to: start) else {
            return ["error": "Could not calculate the agenda date range"]
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let cache = calendarCache, cache.start == start, cache.end >= end, now - cache.at < 30 {
            return ["status": state, "events": cache.rows.filter {
                ($0["start"] as? TimeInterval ?? 0) < end.timeIntervalSince1970
            }]
        }
        if calendarObserver == nil {
            calendarObserver = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged,
                                                                      object: nil, queue: nil) { _ in
                calendarQueue.async {
                    calendarCache = nil
                    DispatchQueue.main.async { Host.emit("calendar.changed") }
                }
            }
        }
        let predicate = calendarStore.predicateForEvents(withStart: start, end: end, calendars: nil)
        let rows = calendarStore.events(matching: predicate).compactMap { event -> [String: Any]? in
            guard event.status != .canceled, let from = event.startDate, let to = event.endDate, from < end,
                  to > start || from == start else { return nil }
            let id = event.calendarItemExternalIdentifier ?? event.eventIdentifier ?? ""
            let location = event.location ?? ""
            let eventURL = webURL(event.url)
            let meeting = eventURL.flatMap { isMeeting($0) ? $0 : nil }
                ?? meetingURL(in: location) ?? meetingURL(in: event.notes ?? "")
            var row: [String: Any] = [
                "title": event.title ?? "", "start": from.timeIntervalSince1970, "stop": to.timeIntervalSince1970,
                "calendar": event.calendar.title, "calendar_id": event.calendar.calendarIdentifier,
                "id": id, "occurrence": (event.occurrenceDate ?? from).timeIntervalSince1970,
                "allday": event.isAllDay, "location": location,
            ]
            if let eventURL { row["url"] = eventURL.absoluteString }
            if let meeting { row["meeting_url"] = meeting.absoluteString }
            return row
        }
        let current = status("calendar")
        guard current == "granted" else {
            calendarCache = nil
            return ["status": current]
        }
        calendarCache = (start, end, now, rows)
        return ["status": state, "events": rows]
    }

    private static func webURL(_ url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host(), !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }

    private static func isMeeting(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { return false }
        let path = url.path.lowercased()
        if host == "meet.google.com" { return path.count > 1 }
        if host == "teams.microsoft.com" || host == "teams.live.com" || host == "teams.cloud.microsoft" {
            return path.hasPrefix("/l/meetup-join/") || path.hasPrefix("/meet/")
        }
        if host == "zoom.us" || host.hasSuffix(".zoom.us") || host == "zoomgov.com" || host.hasSuffix(".zoomgov.com") {
            return path.hasPrefix("/j/") || path.hasPrefix("/my/") || path.hasPrefix("/wc/") || path.hasPrefix("/s/")
        }
        if host == "webex.com" || host.hasSuffix(".webex.com") {
            return path.hasPrefix("/meet/") || path.hasPrefix("/join/") || path.hasPrefix("/j.php")
        }
        return host == "facetime.apple.com" && path.hasPrefix("/join")
    }

    private static func meetingURL(in text: String) -> URL? {
        guard !text.isEmpty else { return nil }
        return links.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .lazy.compactMap { webURL($0.url) }.first(where: isMeeting)
    }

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
