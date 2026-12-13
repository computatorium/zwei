import AppKit
import ApplicationServices

enum Tabs {
    struct Row: Decodable {
        let window: Int
        let windowIndex: Int
        let index: Int
        let tabID: String?
        let active: Bool
        let windowTitle: String
        let title: String
        let url: String

        var key: String {
            if let tabID { return "\(window):id:\(tabID)" }
            return "\(window):row:\(index):\(title.utf8.count):\(title)\(url)"
        }
    }

    static let queue = DispatchQueue(label: "zwei.switcher.tabs", qos: .userInitiated)
    private static var asked = Set<String>()

    private static let lock = NSLock()
    private static var families: [String: String] = [:]

    /// Reads which browsers script tabs, and how ("chrome", "safari" or "arc"), from the browser kits. Main thread.
    static func load() {
        let map = Core.dict("browsers.scripting").compactMapValues { $0 as? String }
        lock.withLock { families = map }
    }

    static func kind(_ id: String) -> String? { lock.withLock { families[id] } }

    static func allowed(_ id: String, ask: Bool) -> Bool {
        guard let d = NSAppleEventDescriptor(bundleIdentifier: id).aeDesc else { return false }
        let ok = AEDeterminePermissionToAutomateTarget(d, AEEventClass(typeWildCard), AEEventID(typeWildCard), false)
        if ok == noErr { return true }
        guard ask, ok == OSStatus(errAEEventWouldRequireUserConsent), !asked.contains(id) else { return false }
        asked.insert(id)
        return AEDeterminePermissionToAutomateTarget(d, AEEventClass(typeWildCard), AEEventID(typeWildCard), true) == noErr
    }

    static func list(_ id: String, ask: Bool) -> [Row]? {
        guard let family = kind(id), allowed(id, ask: ask) else { return nil }
        let script = """
        function run(argv) {
            var app = Application("\(id)"), out = [];
            if (!app.running()) return JSON.stringify(out);
            var safari = argv[0] === "safari";
            app.windows().forEach(function (w, wi) {
                var window, titles, urls, ids = [], active = -1, windowTitle = "";
                try { window = w.id(); } catch (e) { return; }
                try { ids = w.tabs.id(); } catch (e) {}
                try {
                    titles = safari ? w.tabs.name() : w.tabs.title();
                    urls = w.tabs.url();
                    if (w.id() !== window || titles.length !== urls.length) return;
                    if (ids.length && JSON.stringify(w.tabs.id()) !== JSON.stringify(ids)) return;
                } catch (e) { return; }
                try { windowTitle = w.name() || ""; } catch (e) {}
                try { active = safari ? w.currentTab().index() : w.activeTabIndex(); }
                catch (e) { try { active = ids.indexOf(w.activeTab.id()) + 1; } catch (ignored) {} }
                for (var i = 0; i < titles.length; i++) {
                    out.push({window: window, windowIndex: wi + 1, index: i + 1, title: titles[i] || "",
                              url: urls[i] || "", tabID: ids[i] == null ? null : String(ids[i]),
                              active: active === i + 1, windowTitle: windowTitle});
                }
            });
            return JSON.stringify(out);
        }
        """
        guard let json = run(script, js: true, args: [family]) else { return nil }
        return try? JSONDecoder().decode([Row].self, from: Data(json.utf8))
    }

    static func select(_ id: String, row: Row) -> Bool {
        guard let family = kind(id), allowed(id, ask: false) else { return false }
        let title = family == "safari" ? "name" : "title"
        let action: String
        switch family {
        case "safari":
            action = "set current tab of browserWindow to picked\nset index of browserWindow to 1"
        case "chrome":
            action = "set active tab index of browserWindow to hit\nset index of browserWindow to 1"
        default:
            action = "tell picked to select"
        }
        let script = """
        on run argv
            set windowID to (item 1 of argv) as integer
            set wantedID to item 2 of argv
            set wantedTitle to item 3 of argv
            set wantedURL to item 4 of argv
            tell application id "\(id)"
                if not running then return "stale"
                if not (exists window id windowID) then return "stale"
                set browserWindow to window id windowID
                set hit to 0
                set pos to 0
                considering case
                    if wantedID is not "" then
                        repeat with foundID in (id of every tab of browserWindow)
                            set pos to pos + 1
                            if (foundID as text) is wantedID then
                                set hit to pos
                                set picked to tab id (contents of foundID) of browserWindow
                                exit repeat
                            end if
                        end repeat
                    else
                        repeat with tabRef in tabs of browserWindow
                            set pos to pos + 1
                            set foundTitle to \(title) of tabRef
                            set foundURL to URL of tabRef
                            if foundTitle is missing value then set foundTitle to ""
                            if foundURL is missing value then set foundURL to ""
                            if foundTitle is wantedTitle and foundURL is wantedURL then
                                if hit is not 0 then return "stale"
                                set hit to pos
                            end if
                        end repeat
                    end if
                    if hit is 0 then return "stale"
                    set currentRef to tab hit of browserWindow
                    if wantedID is not "" then
                        if ((id of currentRef) as text) is not wantedID then return "stale"
                    else
                        set foundTitle to \(title) of currentRef
                        set foundURL to URL of currentRef
                        if foundTitle is missing value then set foundTitle to ""
                        if foundURL is missing value then set foundURL to ""
                        if foundTitle is not wantedTitle or foundURL is not wantedURL then return "stale"
                        set picked to currentRef
                    end if
                end considering
                \(action)
                activate
                return "ok"
            end tell
        end run
        """
        return run(script, js: false, args: [String(row.window), row.tabID ?? "", row.title, row.url]) == "ok"
    }

    private static func run(_ script: String, js: Bool, args: [String]) -> String? {
        let lane = OSA.lane(script)
        return lane.q.sync { try? OSA.run(script, js: js, args: args, lane: lane) }
    }
}
