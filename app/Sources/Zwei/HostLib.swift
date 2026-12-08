import AppKit
import AVFoundation
import Carbon
import CoreAudio
import CoreWLAN
import IOBluetooth
import OSAKit
import Security
import UserNotifications

extension Host {
    static let work = DispatchQueue(label: "zwei.lib", qos: .userInitiated, attributes: .concurrent)

    /// Runs `body` off the main thread and sends thrown errors in the `_err` reply field.
    static func async(_ op: String, _ q: DispatchQueue = work, _ body: @escaping ([String: Any]) throws -> Any?) {
        on(op) { a in
            q.async {
                let v: Any?
                do { v = try body(a) } catch { v = ["_err": (error as? Fail)?.msg ?? error.localizedDescription] }
                DispatchQueue.main.async { reply(a, v) }
            }
            return nil
        }
    }

    static func installLib() {
        OSA.install()
        Keychain.install()
        Speech.install()
        Notes.install()
        Native.install()
        Media.install()
        PIM.install()
        AXLib.install()
    }

    static func libPerm(_ name: String) -> String {
        switch name {
        case "calendar", "reminders", "contacts", "location": return PIM.status(name)
        default: return "unknown"
        }
    }

    static func libAsk(_ name: String) -> Bool {
        switch name {
        case "calendar", "reminders", "contacts", "location": return PIM.ask(name)
        default: return false
        }
    }
}

struct Fail: Error {
    let msg: String
    init(_ m: String) { msg = m }
}

extension Dictionary where Key == String, Value == Any {
    func path(_ k: String) -> String { (str(k) as NSString).expandingTildeInPath }
}

/// Compiled AppleScript and JXA, cached by source and run on one serial queue per target app.
enum OSA {
    final class Lane {
        let q: DispatchQueue
        var langs: [String: OSALanguageInstance] = [:]
        var scripts: [String: OSAScript] = [:]
        init(_ name: String) { q = DispatchQueue(label: "zwei.osa." + name, qos: .userInitiated) }
    }

    private static var lanes: [String: Lane] = [:]
    private static var lock = os_unfair_lock()
    private static let target = try! NSRegularExpression(pattern: #"application\s+(?:id\s+)?"([^"]+)"|Application\(\s*["']([^"']+)"#)

    static func lane(_ src: String) -> Lane {
        let ns = src as NSString
        var key = "any"
        if let m = target.firstMatch(in: src, range: NSRange(location: 0, length: min(ns.length, 4000))) {
            for i in 1...2 where m.range(at: i).location != NSNotFound { key = ns.substring(with: m.range(at: i)).lowercased() }
        }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        if let l = lanes[key] { return l }
        let l = Lane(key)
        lanes[key] = l
        return l
    }

    static func text(_ d: NSAppleEventDescriptor?) -> String {
        guard let d else { return "" }
        switch d.descriptorType {
        case typeAEList: return (0..<d.numberOfItems).map { text(d.atIndex($0 + 1)) }.joined(separator: ", ")
        case typeTrue, typeFalse, typeBoolean: return d.booleanValue ? "true" : "false"
        case typeNull: return ""
        case typeType where d.typeCodeValue == 0x6D736E67: return ""
        default: return d.stringValue ?? ""
        }
    }

    /// Runs on the lane's queue; returns stdout-like text or throws the script error.
    static func run(_ src: String, js: Bool, args: [String], lane l: Lane) throws -> String {
        let lang = js ? "JavaScript" : "AppleScript"
        let li = l.langs[lang] ?? {
            let li = OSALanguageInstance(language: OSALanguage(forName: lang)!)
            l.langs[lang] = li
            return li
        }()
        var err: NSDictionary?
        let reusable = !js || src.contains("function run")
        let key = (js ? "j" : "a") + src
        let s: OSAScript
        if reusable, let c = l.scripts[key] {
            s = c
        } else {
            s = OSAScript(source: src, from: nil, languageInstance: li, using: [])
            guard s.compileAndReturnError(&err) else { throw Fail(message(err)) }
            if reusable {
                if l.scripts.count > 256 { l.scripts.removeAll() }
                l.scripts[key] = s
            }
        }
        let list = NSAppleEventDescriptor.list()
        for (i, a) in args.enumerated() { list.insert(NSAppleEventDescriptor(string: a), at: i + 1) }
        let ev = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication),
                                        targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                        transactionID: AETransactionID(kAnyTransactionID))
        ev.setParam(list, forKeyword: keyDirectObject)
        let r = reusable ? s.executeAppleEvent(ev, error: &err) : s.executeAndReturnError(&err)
        if r == nil, let err { throw Fail(message(err)) }
        return text(r)
    }

    static func message(_ e: NSDictionary?) -> String {
        let m = e?[OSAScriptErrorMessageKey] as? String ?? e?["NSAppleScriptErrorMessage"] as? String ?? "script failed"
        let n = (e?[OSAScriptErrorNumberKey] as? NSNumber)?.intValue
        return n.map { "\(m) (\($0))" } ?? m
    }

    static func install() {
        Host.on("osa") { a in
            let src = a.str("src"), js = a.bool("js"), args = a["args"] as? [String] ?? []
            let l = lane(src)
            let timeout = a.num("timeout", 30)
            var done = false
            var lock = os_unfair_lock()
            let finish: (Any) -> Void = { v in
                os_unfair_lock_lock(&lock)
                let first = !done
                done = true
                os_unfair_lock_unlock(&lock)
                if first { DispatchQueue.main.async { Host.reply(a, v) } }
            }
            l.q.async {
                do { finish(["out": try run(src, js: js, args: args, lane: l)]) } catch { finish(["_err": (error as! Fail).msg]) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(["_err": "timed out after \(Int(timeout))s"]) }
            return nil
        }
    }
}

enum Keychain {
    static func query(_ a: [String: Any]) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: a.str("service"),
         kSecAttrAccount as String: a.str("account")]
    }

    static func install() {
        Host.on("kc.get") { a in
            var q = query(a)
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
            return String(data: d, encoding: .utf8)
        }
        Host.on("kc.set") { a in
            let q = query(a), data = Data(a.str("value").utf8)
            var st = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if st == errSecItemNotFound {
                var add = q
                add[kSecValueData as String] = data
                if let l = a["label"] as? String { add[kSecAttrLabel as String] = l }
                st = SecItemAdd(add as CFDictionary, nil)
            }
            return st == errSecSuccess
        }
        Host.on("kc.del") { a in SecItemDelete(query(a) as CFDictionary) == errSecSuccess }
        Host.on("kc.list") { a in
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: a.str("service"),
                                    kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let list = out as? [[String: Any]] else { return [] }
            return list.compactMap { $0[kSecAttrAccount as String] as? String }
        }
    }
}

final class Speech: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = Speech()
    lazy var synth: AVSpeechSynthesizer = {
        let s = AVSpeechSynthesizer()
        s.delegate = self
        return s
    }()
    var waiting: [ObjectIdentifier: [String: Any]] = [:]

    static func install() {
        Host.on("speech.say") { a in
            let u = AVSpeechUtterance(string: a.str("text"))
            let v = a.str("voice")
            if !v.isEmpty {
                u.voice = AVSpeechSynthesisVoice(identifier: v)
                    ?? AVSpeechSynthesisVoice.speechVoices().first { $0.name.caseInsensitiveCompare(v) == .orderedSame }
                    ?? AVSpeechSynthesisVoice(language: v)
            }
            if let r = a["rate"] as? NSNumber { u.rate = AVSpeechUtteranceMinimumSpeechRate + (AVSpeechUtteranceMaximumSpeechRate - AVSpeechUtteranceMinimumSpeechRate) * r.floatValue }
            if let p = a["pitch"] as? NSNumber { u.pitchMultiplier = p.floatValue }
            if let vol = a["volume"] as? NSNumber { u.volume = vol.floatValue }
            if a.bool("interrupt", true) { shared.synth.stopSpeaking(at: .immediate) }
            shared.waiting[ObjectIdentifier(u)] = a
            shared.synth.speak(u)
            return nil
        }
        Host.on("speech.stop") { _ in shared.synth.stopSpeaking(at: .immediate) }
        Host.on("speech.busy") { _ in shared.synth.isSpeaking }
        Host.async("speech.voices") { a in
            let lang = a.str("lang").lowercased()
            return AVSpeechSynthesisVoice.speechVoices().filter { lang.isEmpty || $0.language.lowercased().hasPrefix(lang) }.map { v -> [String: Any] in
                ["id": v.identifier, "name": v.name, "lang": v.language,
                 "quality": v.quality == .premium ? "premium" : v.quality == .enhanced ? "enhanced" : "default"]
            }
        }
    }

    private func finish(_ u: AVSpeechUtterance, _ done: Bool) {
        DispatchQueue.main.async {
            if let a = self.waiting.removeValue(forKey: ObjectIdentifier(u)) { Host.reply(a, done) }
        }
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { finish(u, true) }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { finish(u, false) }
}

/// Notifications with reply fields and schedules.
enum Notes {
    private static var cats: Set<String> = []

    static func install() {
        Host.on("notify.post") { a in
            let c = UNUserNotificationCenter.current()
            if !Notifier.authorized { Notifier.request() }
            let n = UNMutableNotificationContent()
            n.title = a.str("title")
            n.subtitle = a.str("subtitle")
            n.body = a.str("body")
            if !a.str("sound").isEmpty { n.sound = .default }
            if let t = a["thread"] as? String { n.threadIdentifier = t }
            let actions = a["actions"] as? [String] ?? []
            let reply = a.str("reply")
            if !actions.isEmpty || !reply.isEmpty {
                let id = "zwei.n." + (actions + [reply]).joined(separator: "\u{1f}")
                if !cats.contains(id) {
                    var acts: [UNNotificationAction] = actions.map { UNNotificationAction(identifier: $0, title: $0) }
                    if !reply.isEmpty {
                        acts.insert(UNTextInputNotificationAction(identifier: "reply", title: reply, options: [], textInputButtonTitle: reply,
                                                                  textInputPlaceholder: a.str("placeholder")), at: 0)
                    }
                    cats.insert(id)
                    c.getNotificationCategories { have in
                        c.setNotificationCategories(have.filter { $0.identifier != id }
                            .union([UNNotificationCategory(identifier: id, actions: acts, intentIdentifiers: [])]))
                    }
                }
                n.categoryIdentifier = id
            }
            var trigger: UNNotificationTrigger?
            if let at = a["at"] as? NSNumber {
                let d = Date(timeIntervalSince1970: at.doubleValue)
                let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
                trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            } else if let s = a["after"] as? NSNumber, s.doubleValue > 0 {
                trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, s.doubleValue), repeats: a.bool("repeat") && s.doubleValue >= 60)
            }
            c.add(UNNotificationRequest(identifier: a.str("id"), content: n, trigger: trigger))
            return a.str("id")
        }
        Host.on("notify.cancel") { a in
            let c = UNUserNotificationCenter.current()
            if let id = a["id"] as? String {
                c.removePendingNotificationRequests(withIdentifiers: [id])
            } else {
                c.removeAllPendingNotificationRequests()
            }
            return nil
        }
        Host.on("notify.pending") { a in
            UNUserNotificationCenter.current().getPendingNotificationRequests { rs in
                let out = rs.map { r -> [String: Any] in
                    var d: [String: Any] = ["id": r.identifier, "title": r.content.title, "body": r.content.body]
                    if let t = r.trigger as? UNCalendarNotificationTrigger, let at = t.nextTriggerDate() { d["at"] = at.timeIntervalSince1970 }
                    if let t = r.trigger as? UNTimeIntervalNotificationTrigger, let at = t.nextTriggerDate() { d["at"] = at.timeIntervalSince1970 }
                    return d
                }
                DispatchQueue.main.async { Host.reply(a, out) }
            }
            return nil
        }
    }
}
