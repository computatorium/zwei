import AppKit
import ApplicationServices

/// Accessibility scripting: elements cross to Lua as integer refs, all work runs on one serial queue.
enum AXLib {
    static let q = DispatchQueue(label: "zwei.ax", qos: .userInitiated)
    private static var refs: [Int: AXUIElement] = [:]
    private static var order: [Int] = []
    private static var next = 1

    static func ref(_ e: AXUIElement) -> Int {
        let id = next
        next += 1
        refs[id] = e
        order.append(id)
        if order.count > 4096 {
            order.prefix(1024).forEach { refs[$0] = nil }
            order.removeFirst(1024)
        }
        return id
    }

    static func attr(_ e: AXUIElement, _ k: String) -> AnyObject? { AX.attr(e, k) }

    static func plain(_ v: AnyObject?) -> Any? {
        guard let v else { return nil }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n }
        if let u = v as? URL { return u.absoluteString }
        if CFGetTypeID(v) == AXValueGetTypeID() {
            let x = v as! AXValue
            var p = CGPoint.zero, s = CGSize.zero, r = CGRect.zero, rg = CFRange()
            switch AXValueGetType(x) {
            case .cgPoint: AXValueGetValue(x, .cgPoint, &p); return ["x": p.x, "y": p.y]
            case .cgSize: AXValueGetValue(x, .cgSize, &s); return ["w": s.width, "h": s.height]
            case .cgRect: AXValueGetValue(x, .cgRect, &r); return ["x": r.minX, "y": r.minY, "w": r.width, "h": r.height]
            case .cfRange: AXValueGetValue(x, .cfRange, &rg); return ["loc": rg.location, "len": rg.length]
            default: return nil
            }
        }
        if CFGetTypeID(v) == AXUIElementGetTypeID() { return ["ref": ref(v as! AXUIElement)] }
        if let a = v as? [AnyObject] { return a.prefix(500).compactMap(plain) }
        return nil
    }

    static func describe(_ e: AXUIElement) -> [String: Any] {
        var d: [String: Any] = ["ref": ref(e)]
        let keys = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute,
                    kAXIdentifierAttribute, kAXEnabledAttribute, kAXFocusedAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXHelpAttribute]
        var vals: CFArray?
        if AXUIElementCopyMultipleAttributeValues(e, keys as CFArray, [], &vals) == .success, let vs = vals as [AnyObject]? {
            let short = ["role", "subrole", "title", "value", "desc", "id", "enabled", "focused", "pos", "size", "help"]
            for (i, v) in vs.enumerated() where CFGetTypeID(v) != AXValueGetTypeID() || AXValueGetType(v as! AXValue) != .axError {
                if i == 3, let s = v as? String, s.count > 2000 { d["value"] = String(s.prefix(2000)); continue }
                if let p = plain(v), !(p is [String: Any] && i == 3) { d[short[i]] = p }
            }
        }
        if let p = d.removeValue(forKey: "pos") as? [String: Any], let s = d.removeValue(forKey: "size") as? [String: Any],
           let x = p["x"], let y = p["y"], let w = s["w"], let h = s["h"] {
            d["frame"] = ["x": x, "y": y, "w": w, "h": h]
        }
        return d
    }

    static func element(_ a: [String: Any]) throws -> AXUIElement {
        guard AXIsProcessTrusted() else { throw Fail("Needs Accessibility access") }
        if let r = a["ref"] as? NSNumber {
            guard let e = refs[r.intValue] else { throw Fail("element \(r) is gone; find it again") }
            return e
        }
        if let pid = a["pid"] as? NSNumber { return AX.app(pid_t(pid.intValue)) }
        if !a.str("app").isEmpty {
            let want = a.str("app").lowercased()
            guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier?.lowercased() == want || $0.localizedName?.lowercased() == want })
            else { throw Fail("\(a.str("app")) isn't running") }
            return AX.app(app.processIdentifier)
        }
        guard let front = NSWorkspace.shared.frontmostApplication else { throw Fail("no front app") }
        return AX.app(front.processIdentifier)
    }

    static func matches(_ e: AXUIElement, _ f: [String: Any]) -> Bool {
        func eq(_ k: String, _ attr: String) -> Bool {
            guard let want = f[k] as? String else { return true }
            let have = (AX.attr(e, attr) as? String) ?? ""
            return f.bool("exact") ? have == want : have.range(of: want, options: [.caseInsensitive]) != nil
        }
        return eq("role", kAXRoleAttribute) && eq("subrole", kAXSubroleAttribute) && eq("title", kAXTitleAttribute)
            && eq("desc", kAXDescriptionAttribute) && eq("id", kAXIdentifierAttribute)
            && (f["value"] == nil || eq("value", kAXValueAttribute))
            && (f["text"] == nil || [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].contains {
                ((AX.attr(e, $0) as? String) ?? "").range(of: f.str("text"), options: .caseInsensitive) != nil })
    }

    /// Breadth-first search with a depth, count and time budget.
    static func find(_ root: AXUIElement, _ f: [String: Any]) -> [[String: Any]] {
        let deadline = Date().addingTimeInterval(f.num("timeout", 2))
        let limit = f.int("limit", 50), depth = f.int("depth", 12)
        var out: [[String: Any]] = []
        var level = [root], d = 0
        while !level.isEmpty, d <= depth, Date() < deadline {
            var nextLevel: [AXUIElement] = []
            for e in level {
                if d > 0 || f.bool("self"), matches(e, f) {
                    out.append(describe(e))
                    if out.count >= limit { return out }
                }
                if let kids = AX.attr(e, kAXChildrenAttribute) as? [AXUIElement] { nextLevel += kids }
                if Date() >= deadline { break }
            }
            level = nextLevel
            d += 1
        }
        return out
    }

    static func on(_ op: String, _ body: @escaping ([String: Any]) throws -> Any?) { Host.async(op, q, body) }

    static func install() {
        on("ax.focused") { _ in
            guard AXIsProcessTrusted() else { throw Fail("Needs Accessibility access") }
            let sys = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(sys, 0.5)
            guard let e = AX.element(AX.attr(sys, kAXFocusedUIElementAttribute)) else { return nil }
            return describe(e)
        }
        on("ax.find") { a in find(try element(a), a) }
        on("ax.children") { a in ((AX.attr(try element(a), kAXChildrenAttribute) as? [AXUIElement]) ?? []).prefix(a.int("limit", 200)).map(describe) }
        on("ax.describe") { a in describe(try element(a)) }
        on("ax.windows") { a in ((AX.attr(try element(a), kAXWindowsAttribute) as? [AXUIElement]) ?? []).map(describe) }
        on("ax.get") { a in
            let e = try element(a)
            if a.str("attr").isEmpty {
                var names: CFArray?
                AXUIElementCopyAttributeNames(e, &names)
                return names as? [String] ?? []
            }
            return plain(AX.attr(e, a.str("attr")))
        }
        on("ax.actions") { a in
            var names: CFArray?
            AXUIElementCopyActionNames(try element(a), &names)
            return names as? [String] ?? []
        }
        on("ax.press") { a in
            let r = AXUIElementPerformAction(try element(a), (a["action"] as? String ?? kAXPressAction) as CFString)
            guard r == .success else { throw Fail("action failed (\(r.rawValue))") }
            return true
        }
        on("ax.set") { a in
            let e = try element(a)
            let k = a["attr"] as? String ?? kAXValueAttribute
            let v: CFTypeRef
            switch a["value"] {
            case let b as NSNumber where CFGetTypeID(b) == CFBooleanGetTypeID(): v = b.boolValue ? kCFBooleanTrue : kCFBooleanFalse
            case let n as NSNumber: v = n
            default: v = a.str("value") as CFString
            }
            let r = AXUIElementSetAttributeValue(e, k as CFString, v)
            guard r == .success else { throw Fail("can't set \(k) (\(r.rawValue))") }
            return true
        }
        on("ax.parent") { a in AX.element(AX.attr(try element(a), kAXParentAttribute)).map { describe($0) } }
        on("ax.at") { a in
            guard AXIsProcessTrusted() else { throw Fail("Needs Accessibility access") }
            var e: AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(a.num("x")), Float(a.num("y")), &e) == .success, let e else { return nil }
            return describe(e)
        }
    }
}
