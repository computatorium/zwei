import AppKit
import Contacts
import CoreLocation
import EventKit

/// Calendar and Reminders (EventKit), Contacts and one-shot location.
enum PIM {
    static let store = EKEventStore()
    static let contacts = CNContactStore()
    static let q = DispatchQueue(label: "zwei.pim", qos: .userInitiated)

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
        case "location":
            switch Locator.shared.mgr.authorizationStatus {
            case .authorizedAlways: return "granted"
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
        case "location": Locator.shared.mgr.requestWhenInUseAuthorization()
        default: return false
        }
        return true
    }

    static func need(_ name: String) throws {
        guard status(name) == "granted" else { throw Fail("Needs \(name == "calendar" ? "Calendar" : name == "reminders" ? "Reminders" : "Contacts") access") }
    }

    static func date(_ v: Any?) -> Date? { (v as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } }
    static func unix(_ d: Date?) -> Any { d.map { Int($0.timeIntervalSince1970) } ?? NSNull() }

    static func hex(_ c: CGColor?) -> String {
        guard let c = c, let s = c.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let p = s.components, p.count >= 3 else { return "" }
        return String(format: "#%02X%02X%02X", Int(p[0] * 255), Int(p[1] * 255), Int(p[2] * 255))
    }

    static func calendars(_ kind: EKEntityType, _ names: [String]?) -> [EKCalendar]? {
        guard let names, !names.isEmpty else { return nil }
        let want = Set(names.map { $0.lowercased() })
        return store.calendars(for: kind).filter { want.contains($0.title.lowercased()) || want.contains($0.calendarIdentifier.lowercased()) }
    }

    /// The named calendar or list; nil when unnamed, an error when the name matches none.
    static func pick(_ kind: EKEntityType, _ name: String?) throws -> EKCalendar? {
        guard let name, !name.isEmpty else { return nil }
        guard let c = calendars(kind, [name])?.first else {
            throw Fail("no \(kind == .event ? "calendar" : "list") named \(name)")
        }
        return c
    }

    static func cal(_ c: EKCalendar) -> [String: Any] {
        ["id": c.calendarIdentifier, "title": c.title, "color": hex(c.cgColor), "writable": c.allowsContentModifications,
         "source": c.source?.title ?? ""]
    }

    static func event(_ e: EKEvent) -> [String: Any] {
        var d: [String: Any] = ["id": e.calendarItemIdentifier, "title": e.title ?? "", "start": unix(e.startDate), "stop": unix(e.endDate),
                                "allday": e.isAllDay, "calendar": e.calendar?.title ?? "", "color": hex(e.calendar?.cgColor)]
        if let l = e.location, !l.isEmpty { d["location"] = l }
        if let n = e.notes, !n.isEmpty { d["notes"] = n }
        if let u = e.url { d["url"] = u.absoluteString }
        if e.hasRecurrenceRules { d["recurring"] = true }
        if let a = e.attendees, !a.isEmpty { d["attendees"] = a.compactMap { $0.name } }
        return d
    }

    static func reminder(_ r: EKReminder) -> [String: Any] {
        var d: [String: Any] = ["id": r.calendarItemIdentifier, "title": r.title ?? "", "list": r.calendar?.title ?? "", "done": r.isCompleted,
                                "priority": r.priority]
        if let due = r.dueDateComponents, let dt = Calendar.current.date(from: due) {
            d["due"] = unix(dt)
            d["allday"] = due.hour == nil
        }
        if let n = r.notes, !n.isEmpty { d["notes"] = n }
        if let c = r.completionDate { d["completed"] = unix(c) }
        return d
    }

    static func person(_ c: CNContact) -> [String: Any] {
        var d: [String: Any] = ["id": c.identifier, "name": CNContactFormatter.string(from: c, style: .fullName) ?? c.organizationName,
                                "first": c.givenName, "last": c.familyName, "org": c.organizationName,
                                "emails": c.emailAddresses.map { $0.value as String },
                                "phones": c.phoneNumbers.map { $0.value.stringValue }]
        if c.isKeyAvailable(CNContactBirthdayKey), let b = c.birthday { d["birthday"] = String(format: "%04d-%02d-%02d", b.year ?? 0, b.month ?? 0, b.day ?? 0) }
        if c.isKeyAvailable(CNContactJobTitleKey), !c.jobTitle.isEmpty { d["job"] = c.jobTitle }
        if c.isKeyAvailable(CNContactPostalAddressesKey), let a = c.postalAddresses.first {
            d["address"] = CNPostalAddressFormatter.string(from: a.value, style: .mailingAddress).replacingOccurrences(of: "\n", with: ", ")
        }
        return d
    }

    static let keys: [CNKeyDescriptor] = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName)] + [
        CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey, CNContactEmailAddressesKey, CNContactPhoneNumbersKey,
        CNContactBirthdayKey, CNContactJobTitleKey, CNContactPostalAddressesKey, CNContactIdentifierKey,
    ].map { $0 as CNKeyDescriptor }

    static func install() {
        Host.async("cal.calendars", q) { a in
            let kind: EKEntityType = a.str("kind") == "reminder" ? .reminder : .event
            try need(kind == .reminder ? "reminders" : "calendar")
            return store.calendars(for: kind).map(cal)
        }
        Host.async("cal.events", q) { a in
            try need("calendar")
            let from = date(a["from"]) ?? Date(), to = date(a["to"]) ?? from.addingTimeInterval(86400)
            let pred = store.predicateForEvents(withStart: from, end: to, calendars: calendars(.event, a["calendars"] as? [String]))
            let text = a.str("query").lowercased()
            var out = store.events(matching: pred)
            if !text.isEmpty { out = out.filter { ($0.title ?? "").lowercased().contains(text) || ($0.location ?? "").lowercased().contains(text) } }
            out.sort { $0.startDate < $1.startDate }
            let lim = a.int("limit", 0)
            return (lim > 0 ? Array(out.prefix(lim)) : out).map(event)
        }
        Host.async("cal.add", q) { a in
            try need("calendar")
            let e = EKEvent(eventStore: store)
            e.title = a.str("title")
            guard let s = date(a["start"]) else { throw Fail("an event needs a start") }
            e.startDate = s
            e.endDate = date(a["stop"]) ?? s.addingTimeInterval(a.num("secs", 3600))
            e.isAllDay = a.bool("allday")
            if let l = a["location"] as? String { e.location = l }
            if let n = a["notes"] as? String { e.notes = n }
            if let u = a["url"] as? String { e.url = URL(string: u) }
            e.calendar = try pick(.event, a["calendar"] as? String) ?? store.defaultCalendarForNewEvents
            for m in a["alarms"] as? [NSNumber] ?? [] { e.addAlarm(EKAlarm(relativeOffset: -m.doubleValue)) }
            try store.save(e, span: .thisEvent, commit: true)
            return e.calendarItemIdentifier
        }
        Host.async("cal.remove", q) { a in
            try need("calendar")
            guard let e = store.calendarItem(withIdentifier: a.str("id")) as? EKEvent else { throw Fail("no event \(a.str("id"))") }
            try store.remove(e, span: .thisEvent, commit: true)
            return true
        }
        Host.on("rem.list") { a in
            do { try need("reminders") } catch {
                Host.reply(a, ["_err": (error as! Fail).msg])
                return nil
            }
            let cals = calendars(.reminder, a["lists"] as? [String])
            let pred: NSPredicate
            switch a.str("state") {
            case "done": pred = store.predicateForCompletedReminders(withCompletionDateStarting: date(a["from"]), ending: date(a["to"]), calendars: cals)
            case "all": pred = store.predicateForReminders(in: cals)
            default: pred = store.predicateForIncompleteReminders(withDueDateStarting: date(a["from"]), ending: date(a["to"]), calendars: cals)
            }
            store.fetchReminders(matching: pred) { rs in
                let out = (rs ?? []).map(reminder).sorted {
                    let (x, y) = ($0["due"] as? Int ?? .max, $1["due"] as? Int ?? .max)
                    return x != y ? x < y : ($0["title"] as? String ?? "") < ($1["title"] as? String ?? "")
                }
                DispatchQueue.main.async { Host.reply(a, out) }
            }
            return nil
        }
        Host.async("rem.add", q) { a in
            try need("reminders")
            let r = EKReminder(eventStore: store)
            r.title = a.str("title")
            r.calendar = try pick(.reminder, a["list"] as? String) ?? store.defaultCalendarForNewReminders()
            if let d = date(a["due"]) {
                r.dueDateComponents = Calendar.current.dateComponents(a.bool("allday") ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute], from: d)
                if !a.bool("allday") { r.addAlarm(EKAlarm(absoluteDate: d)) }
            }
            if let n = a["notes"] as? String { r.notes = n }
            r.priority = a.int("priority", 0)
            try store.save(r, commit: true)
            return r.calendarItemIdentifier
        }
        Host.async("rem.done", q) { a in
            try need("reminders")
            let id = a.str("id").replacingOccurrences(of: "x-apple-reminder://", with: "")
            guard let r = store.calendarItem(withIdentifier: id) as? EKReminder else { throw Fail("no reminder \(id)") }
            r.isCompleted = a.bool("done", true)
            try store.save(r, commit: true)
            return true
        }
        Host.async("contacts.find", q) { a in
            try need("contacts")
            let text = a.str("query")
            let pred: NSPredicate?
            if text.isEmpty { pred = nil }
            else if text.contains("@") { pred = CNContact.predicateForContacts(matchingEmailAddress: text) }
            else if text.allSatisfy({ "+0123456789 ()-".contains($0) }) { pred = CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: text)) }
            else { pred = CNContact.predicateForContacts(matchingName: text) }
            let lim = a.int("limit", 0)
            var out: [[String: Any]] = []
            if let pred {
                out = try contacts.unifiedContacts(matching: pred, keysToFetch: keys).map(person)
            } else {
                let r = CNContactFetchRequest(keysToFetch: keys)
                r.sortOrder = .userDefault
                try contacts.enumerateContacts(with: r) { c, stop in
                    out.append(person(c))
                    if lim > 0, out.count >= lim { stop.pointee = true }
                }
            }
            return lim > 0 ? Array(out.prefix(lim)) : out
        }
        Host.async("contacts.add", q) { a in
            try need("contacts")
            let c = CNMutableContact()
            c.givenName = a.str("first")
            c.familyName = a.str("last")
            c.organizationName = a.str("org")
            c.emailAddresses = (a["emails"] as? [String] ?? []).map { CNLabeledValue(label: CNLabelHome, value: $0 as NSString) }
            c.phoneNumbers = (a["phones"] as? [String] ?? []).map { CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: $0)) }
            let save = CNSaveRequest()
            save.add(c, toContainerWithIdentifier: nil)
            try contacts.execute(save)
            return c.identifier
        }
        Host.on("location.get") { a in
            Locator.shared.get(a)
            return nil
        }
    }
}

final class Locator: NSObject, CLLocationManagerDelegate {
    static let shared = Locator()
    lazy var mgr: CLLocationManager = {
        let m = CLLocationManager()
        m.delegate = self
        m.desiredAccuracy = kCLLocationAccuracyHundredMeters
        return m
    }()
    private var waiting: [[String: Any]] = []
    private var last: CLLocation?
    private let geo = CLGeocoder()

    func get(_ a: [String: Any]) {
        guard PIM.status("location") == "granted" else { return Host.reply(a, ["_err": "Needs Location access"]) }
        if let l = last, -l.timestamp.timeIntervalSinceNow < a.num("max_age", 60) { return send(l, [a]) }
        waiting.append(a)
        if waiting.count == 1 { mgr.requestLocation() }
        DispatchQueue.main.asyncAfter(deadline: .now() + a.num("timeout", 10)) { [weak self] in
            guard let self, let i = self.waiting.firstIndex(where: { ($0["_reply"] as? NSNumber) == (a["_reply"] as? NSNumber) }) else { return }
            self.waiting.remove(at: i)
            Host.reply(a, ["_err": "timed out"])
        }
    }

    private func send(_ l: CLLocation, _ list: [[String: Any]]) {
        var d: [String: Any] = ["lat": l.coordinate.latitude, "lon": l.coordinate.longitude, "accuracy": l.horizontalAccuracy,
                                "at": Int(l.timestamp.timeIntervalSince1970)]
        if l.verticalAccuracy >= 0 { d["alt"] = l.altitude }
        guard list.contains(where: { $0.bool("address") }) else { return list.forEach { Host.reply($0, d) } }
        geo.reverseGeocodeLocation(l) { ps, _ in
            if let p = ps?.first {
                d["address"] = [p.name, p.locality, p.administrativeArea, p.country].compactMap { $0 }.joined(separator: ", ")
                d["city"] = p.locality ?? ""
                d["country"] = p.isoCountryCode ?? ""
            }
            DispatchQueue.main.async { list.forEach { Host.reply($0, d) } }
        }
    }

    func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        guard let l = locs.last else { return }
        last = l
        let list = waiting
        waiting = []
        DispatchQueue.main.async { self.send(l, list) }
    }

    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        let list = waiting
        waiting = []
        DispatchQueue.main.async { list.forEach { Host.reply($0, ["_err": error.localizedDescription]) } }
    }
}
