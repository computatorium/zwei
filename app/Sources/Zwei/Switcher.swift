import AppKit
import ApplicationServices
import Combine
import CoreImage
import ScreenCaptureKit

struct SwitchItem {
    enum Kind: String { case app, window, tab, launch }
    var kind: Kind
    var pid: pid_t = 0
    var app: NSRunningApplication?
    var path = ""
    var bundle = ""
    var name = ""
    var title = ""
    var wid: CGWindowID = 0
    var previewWindow: CGWindowID = 0
    var ax: AXUIElement?
    var minimized = false
    var hidden = false
    var depth = 0
    var badge = ""
    var pinned = false
    var count = 0
    var tab = (0, 0)

    var key: String { "\(kind.rawValue):\(pid):\(wid):\(tab.0).\(tab.1):\(path)" }
    var previewID: CGWindowID { wid == 0 ? previewWindow : wid }
    var dim: Bool { minimized || hidden || kind == .launch }

    var subtitle: String {
        switch kind {
        case .app: return hidden ? "Hidden" : count > 1 ? "\(count) windows" : ""
        case .window: return minimized ? "\(name) · Minimized" : hidden ? "\(name) · Hidden" : name
        case .tab: return "\(name) · Tab"
        case .launch: return "Open"
        }
    }

    private func hidesTitle(_ style: PreviewStyle) -> Bool { style != .clear && (kind == .window || kind == .tab) }

    func title(for style: PreviewStyle) -> String {
        guard hidesTitle(style) else { return title }
        return name.isEmpty ? (kind == .window ? "Window" : "Tab") : name
    }

    func subtitle(for style: PreviewStyle) -> String { hidesTitle(style) ? "" : subtitle }

    var dict: [String: Any] {
        var d: [String: Any] = ["kind": kind.rawValue, "title": title, "app": name, "pid": Int(pid), "path": path,
                                "minimized": minimized, "hidden": hidden, "pinned": pinned]
        if !bundle.isEmpty { d["id"] = bundle }
        if wid != 0 { d["wid"] = Int(wid) }
        if !badge.isEmpty { d["badge"] = badge }
        if kind == .tab { d["tab"] = [tab.0, tab.1] }
        return d
    }
}

enum PreviewStyle: String {
    case clear, blurred, glass

    var needsScreenRecording: Bool { self != .glass }
    func captureWidth(_ width: CGFloat) -> CGFloat { self == .blurred ? 24 : min(width, 512) }
}

struct SwitchCfg {
    var enabled = true, trigger = "cmd+tab", mode = "apps", layout = "grid", scope = "all", display = "all"
    var hidden = true, minimized = true, windowless = true, sticky = false, titles = true, badges = false
    var windowDrill = true, tabs = false, launch = true, delay = 0.12, size: CGFloat = 60, search = "key", searchKey = "/"
    var previewStyle: PreviewStyle = .clear
    var pinned: [String] = [], excluded: [String] = [], passthrough: [String] = []

    static func load() -> SwitchCfg {
        let o = Core.dict("config.get", ["prefix": "windows.switcher."])
        var c = SwitchCfg()
        func s(_ k: String, _ d: String) -> String {
            return o["windows.switcher." + k] as? String ?? d
        }
        func b(_ k: String, _ d: Bool) -> Bool { o.bool("windows.switcher." + k, d) }
        func l(_ k: String) -> [String] { (o["windows.switcher." + k] as? [Any] ?? []).map { "\($0)" }.filter { !$0.isEmpty } }
        c.enabled = b("enabled", true)
        c.trigger = s("trigger", "cmd+tab")
        c.mode = s("mode", "apps")
        c.layout = s("layout", "grid")
        c.previewStyle = PreviewStyle(rawValue: s("preview_style", "clear")) ?? .clear
        c.scope = s("scope", "all")
        c.display = s("display", "all")
        c.hidden = b("hidden", true)
        c.minimized = b("minimized", true)
        c.windowless = b("windowless", true)
        c.sticky = b("sticky", false)
        c.titles = b("titles", true)
        c.badges = b("badges", false)
        c.windowDrill = b("window_drill", true)
        c.tabs = b("tabs", false)
        c.launch = b("launch", true)
        c.delay = o.num("windows.switcher.delay", 0.12)
        c.size = CGFloat(o.num("windows.switcher.size", 60))
        c.search = s("search", "key")
        c.searchKey = s("search_key", "/")
        c.pinned = l("pinned")
        c.excluded = l("excluded")
        c.passthrough = l("passthrough")
        return c
    }

    static func matches(_ list: [String], _ app: NSRunningApplication) -> Bool {
        list.contains { matches($0, bundle: app.bundleIdentifier ?? "", name: app.localizedName ?? "", path: app.bundleURL?.path ?? "") }
    }

    static func matches(_ e: String, bundle: String, name: String, path: String) -> Bool {
        let e = e.lowercased()
        return e == bundle.lowercased() || e == name.lowercased() || e == path.lowercased()
            || (!path.isEmpty && e == ((path as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased())
    }
}

struct SwitcherCapture: Equatable {
    enum State: String {
        case off, noShortcut = "no_shortcut", invalidShortcut = "invalid_shortcut"
        case needsAccessibility = "needs_accessibility", suspended, unavailable, ready
    }

    static let canonicalPath = "/Applications/Zwei.app"
    let requested: Bool
    let trigger: String
    let trusted: Bool
    let state: State
    let appPath: String

    init(requested: Bool, trigger: String, valid: Bool, trusted: Bool, suspended: Bool, attached: Bool,
         appPath: String = Bundle.main.bundleURL.standardizedFileURL.path) {
        self.requested = requested
        self.trigger = trigger
        self.trusted = trusted
        self.appPath = appPath
        if !requested { state = .off }
        else if trigger.isEmpty { state = .noShortcut }
        else if !valid { state = .invalidShortcut }
        else if !trusted { state = .needsAccessibility }
        else if suspended { state = .suspended }
        else { state = attached ? .ready : .unavailable }
    }

    var capturing: Bool { state == .ready }

    var message: String {
        switch state {
        case .off: return "Shortcut replacement is off."
        case .noShortcut: return "Set a shortcut to enable capture. Use ⌘⇥ to replace Command-Tab."
        case .invalidShortcut: return "Choose a valid shortcut in Switcher settings."
        case .needsAccessibility: return "Allow Zwei in System Settings › Privacy & Security › Accessibility, then return to Zwei or choose Retry."
        case .suspended: return "Finish recording the shortcut to resume capture."
        case .unavailable: return "Keyboard capture is unavailable. Turn off Secure Keyboard Entry if active, then retry in Zwei › Settings › Switcher."
        case .ready: return "Capturing \(Keys.display(trigger))."
        }
    }

    var diagnostics: [String: Any] {
        var result: [String: Any] = [
            "switcher_requested": requested, "switcher_trigger": trigger,
            "switcher_capturing": capturing, "switcher_status": state.rawValue, "switcher_message": message,
        ]
        if appPath != Self.canonicalPath {
            result["switcher_running_app"] = appPath
            result["switcher_canonical_app"] = Self.canonicalPath
            result["switcher_app_location_help"] = "Open the installed copy in /Applications before granting Accessibility."
        }
        return result
    }
}

private struct TapCfg {
    var code = 48
    var mods: CGEventFlags = .maskCommand
    var search = -1
    var type = false
    var sticky = false
    var pass: Set<String> = []
}

private struct TapState {
    var id = 0
    var active = false
    var sticky = false
    var searching = false
}

struct WinRec {
    var pid: pid_t
    var wid: CGWindowID
    var title: String
    var ax: AXUIElement?
    var minimized: Bool
    var onScreen: Bool
    var frame: CGRect
}

final class Switcher: NSObject, ObservableObject {
    static let shared = Switcher()

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var tapLoop: CFRunLoop?
    private let lock = NSLock()
    private var tcfg = TapCfg()
    private var tstate = TapState()
    // A consumed key-down outlives its overlay. Only its owning session can act on repeats.
    private var consumedKeys: [Int: Int] = [:]
    private var frontNames: [String] = []
    private var frontPID: pid_t = 0
    private var captureSuspended = false
    private var captureRequested = false
    private var captureInterrupted = false
    private let isTrusted: () -> Bool
    private let makeTap: (CGEventMask, CGEventTapCallBack, UnsafeMutableRawPointer) -> CFMachPort?
    private let tapEnabled: (CFMachPort) -> Bool
    private let enableTap: (CFMachPort, Bool) -> Void
    @Published private(set) var captureStatus: SwitcherCapture?

    init(isTrusted: @escaping () -> Bool = AXIsProcessTrusted,
         makeTap: @escaping (CGEventMask, CGEventTapCallBack, UnsafeMutableRawPointer) -> CFMachPort? = { mask, callback, info in
             CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                               eventsOfInterest: mask, callback: callback, userInfo: info)
         },
         tapEnabled: @escaping (CFMachPort) -> Bool = { CGEvent.tapIsEnabled(tap: $0) },
         enableTap: @escaping (CFMachPort, Bool) -> Void = { CGEvent.tapEnable(tap: $0, enable: $1) }) {
        self.isTrusted = isTrusted
        self.makeTap = makeTap
        self.tapEnabled = tapEnabled
        self.enableTap = enableTap
    }
    private var session = 0

    private(set) var cfg = SwitchCfg()
    private var cfgLoaded = false
    private var panel: HUDPanel?
    private var backdrop: Backdrop?
    private var presentationScreen: NSScreen?
    private var capturesPreviews = false
    private let view = SwitcherView()
    private var base: [SwitchItem] = []
    private(set) var items: [SwitchItem] = []
    private var index = 0
    private(set) var active = false
    private var shown = false
    private var moved = false
    private var backwards = false
    private var searching = false
    private var query = ""
    private var drill: (pid: pid_t, tabs: Bool, origin: String)?
    private var showWork: DispatchWorkItem?
    private var mru: [pid_t] = []
    private var wmru: [CGWindowID] = []
    private var observers: [NSObjectProtocol] = []
    private var clickMonitor: Any?
    private var modTimer: Timer?
    private var refreshWork: DispatchWorkItem?
    private var refreshEpoch = 0
    private var refreshing = false
    private var refreshAgain = false
    private var refreshingBadges = false
    private var snapshotAt = Date.distantPast
    private var override: (mode: String?, layout: String?) = (nil, nil)

    private let work = DispatchQueue(label: "zwei.switcher", qos: .userInitiated)
    private let badgeWork = DispatchQueue(label: "zwei.switcher.badges", qos: .utility)
    private let actq = DispatchQueue(label: "zwei.switcher.act", qos: .userInteractive)
    private var zorderSnapshot: [(pid_t, CGWindowID)] = []
    private var snap: [WinRec] = []
    private var badges: [String: String] = [:]
    private var tabs: [pid_t: [(Int, Int, Bool, String, String)]] = [:]
    private var installed: [(String, String)] = []
    private var installedAt = Date.distantPast

    var enabled: Bool {
        if !cfgLoaded { reload(apply: false) }
        return cfg.enabled
    }

    var mode: String { override.mode ?? cfg.mode }
    var layoutKind: String { override.layout ?? cfg.layout }

    // MARK: lifecycle

    private var currentTap: CFMachPort? {
        lock.lock()
        defer { lock.unlock() }
        return tap
    }

    var capture: SwitcherCapture {
        if !cfgLoaded { reload(apply: false) }
        let trusted = isTrusted()
        lock.lock()
        let port = tapLoop != nil && !captureInterrupted ? tap : nil
        let (valid, suspended) = (tcfg.code >= 0, captureSuspended)
        lock.unlock()
        return SwitcherCapture(requested: cfg.enabled, trigger: cfg.trigger, valid: valid, trusted: trusted,
                               suspended: suspended, attached: port.map(tapEnabled) ?? false)
    }

    private func publishCapture() {
        let status = capture
        if captureStatus != status { captureStatus = status }
    }

    static func grantAccessibility() {
        AppPermissions.requestAccessibility()
        shared.start()
    }

    func start() {
        if !cfgLoaded { reload(apply: false) }
        if observers.isEmpty { observe() }
        defer { publishCapture() }
        guard cfg.enabled, tcfg.code >= 0, isTrusted() else {
            if currentTap != nil { stop() }
            return
        }
        guard !captureSuspended else { return }
        lock.lock()
        let (existing, attached, interrupted) = (tap, tapLoop != nil, captureInterrupted)
        lock.unlock()
        if let existing {
            guard attached else { return }
            if !interrupted && tapEnabled(existing) { return }
            stop()
        }
        if let front = NSWorkspace.shared.frontmostApplication { setFront(front) }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyUp.rawValue)
        let cb: CGEventTapCallBack = { _, type, event, refcon in
            let me = Unmanaged<Switcher>.fromOpaque(refcon!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                me.interruptCapture()
                return Unmanaged.passUnretained(event)
            }
            return me.handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let t = makeTap(CGEventMask(mask), cb, Unmanaged.passUnretained(self).toOpaque()),
              let src = CFMachPortCreateRunLoopSource(nil, t, 0) else { return }
        lock.lock()
        tap = t
        source = src
        captureInterrupted = false
        lock.unlock()
        let thread = Thread { [weak self] in
            guard let self else { return }
            let loop = CFRunLoopGetCurrent()
            self.lock.lock()
            guard self.tap === t else {
                self.lock.unlock()
                return
            }
            CFRunLoopAddSource(loop, src, .commonModes)
            self.enableTap(t, true)
            self.tapLoop = loop
            self.lock.unlock()
            DispatchQueue.main.async { self.publishCapture() }
            CFRunLoopRun()
            withExtendedLifetime((t, src)) {}
        }
        thread.name = "zwei-switcher"
        thread.qualityOfService = .userInteractive
        thread.start()
        refreshNow(force: true)
    }

    func stop() {
        lock.lock()
        let (t, src, loop) = (tap, source, tapLoop)
        tap = nil
        source = nil
        tapLoop = nil
        captureInterrupted = false
        consumedKeys.removeAll()
        resetTapSession()
        lock.unlock()
        if let t {
            enableTap(t, false)
            CFMachPortInvalidate(t)
        }
        if let loop {
            if let src { CFRunLoopRemoveSource(loop, src, .commonModes) }
            CFRunLoopStop(loop)
        }
        if active { cancel() }
        refreshWork?.cancel()
        refreshEpoch &+= 1
        refreshing = false
        refreshingBadges = false
        refreshAgain = false
        snap = []
        zorderSnapshot = []
        badges = [:]
        tabs = [:]
        snapshotAt = .distantPast
    }

    var tapped: Bool { capture.capturing }

    private func resetTapSession() {
        tstate = TapState(id: tstate.id + 1)
        session = tstate.id
    }

    func suspendCapture(_ suspended: Bool) {
        lock.lock()
        captureSuspended = suspended
        if suspended { resetTapSession() }
        lock.unlock()
        if suspended {
            cancel()
            publishCapture()
        } else {
            start()
        }
    }

    func reload(apply: Bool = true) {
        let old = cfg
        cfg = SwitchCfg.load()
        let changed = old.trigger != cfg.trigger || old.sticky != cfg.sticky || old.search != cfg.search || old.searchKey != cfg.searchKey
        if !cfg.badges { badges = [:] }
        if !cfg.tabs && !active { tabs = [:] }
        cfgLoaded = true
        var t = TapCfg()
        let (mods, key) = Keys.split(cfg.trigger.lowercased())
        t.code = Set(mods).count == mods.count && mods.allSatisfy { ["cmd", "alt", "ctrl", "shift"].contains($0) } ? Keys.codes[key] ?? -1 : -1
        t.mods = Host.flags(mods)
        t.search = cfg.search == "key" ? (Keys.codes[cfg.searchKey.lowercased()] ?? -1) : -1
        t.type = cfg.search == "type"
        t.sticky = cfg.sticky
        t.pass = Set(cfg.passthrough.map { $0.lowercased() })
        lock.lock()
        tcfg = t
        captureRequested = cfg.enabled
        if changed || old.enabled != cfg.enabled { resetTapSession() }
        lock.unlock()
        guard apply else { return }
        if changed || old.enabled != cfg.enabled { cancel() }
        start()
        if active {
            if old.tabs != cfg.tabs, cfg.tabs { fetchTabs(ask: false) }
            if old.badges != cfg.badges { refreshNow(force: true) }
            rebuild()
            applyTheme()
        }
    }

    // Called with the tap lock held. Pending input is discarded before the main-thread retry.
    private func interruptCaptureLocked() {
        guard !captureInterrupted else { return }
        captureInterrupted = true
        consumedKeys.removeAll()
        tstate = TapState(id: tstate.id + 1)
        DispatchQueue.main.async { self.start() }
    }

    private func interruptCapture() {
        lock.lock()
        interruptCaptureLocked()
        lock.unlock()
    }

    private func observe() {
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self.touch(app.processIdentifier)
            self.setFront(app)
            let pid = app.processIdentifier
            if self.currentTap != nil || self.active {
                self.scheduleRefresh()
                self.work.async {
                    guard AXIsProcessTrusted(), let w = AX.attr(Switcher.axApp(pid), kAXFocusedWindowAttribute),
                          CFGetTypeID(w) == AXUIElementGetTypeID(), let id = AX.id(w as! AXUIElement) else { return }
                    DispatchQueue.main.async {
                        guard self.frontPID == pid else { return }
                        self.touchWin(id)
                        if let i = self.zorderSnapshot.firstIndex(where: { $0.1 == id }), i > 0 {
                            self.zorderSnapshot.insert(self.zorderSnapshot.remove(at: i), at: 0)
                        }
                    }
                }
            }
        })
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                if name == NSWorkspace.didTerminateApplicationNotification,
                   let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                    self?.mru.removeAll { $0 == app.processIdentifier }
                    self?.tabs[app.processIdentifier] = nil
                }
                if name == NSWorkspace.didLaunchApplicationNotification,
                   let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                    SwitchIcons.warm([app])
                }
                self?.scheduleRefresh()
            })
        }
        if let front = NSWorkspace.shared.frontmostApplication { setFront(front) }
        seed()
        SwitchIcons.warm(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular })
    }

    private func setFront(_ app: NSRunningApplication) {
        frontPID = app.processIdentifier
        let path = app.bundleURL?.path
        let names = [app.bundleIdentifier, app.localizedName, path, app.bundleURL?.deletingPathExtension().lastPathComponent]
            .compactMap { $0?.lowercased() }
        lock.lock()
        frontNames = names
        lock.unlock()
    }

    private func touch(_ pid: pid_t) {
        mru.removeAll { $0 == pid }
        mru.insert(pid, at: 0)
    }

    private func touchWin(_ id: CGWindowID) {
        wmru.removeAll { $0 == id }
        wmru.insert(id, at: 0)
        if wmru.count > 300 { wmru.removeLast() }
    }

    private func seed() {
        work.async {
            let order = Switcher.zorder()
            DispatchQueue.main.async {
                if self.snapshotAt == .distantPast { self.zorderSnapshot = order }
                let seen = self.mru
                for (pid, _) in order.reversed() { self.touch(pid) }
                for (_, wid) in order.reversed() { self.touchWin(wid) }
                if let front = NSWorkspace.shared.frontmostApplication { self.touch(front.processIdentifier) }
                for pid in seen.reversed() { self.touch(pid) }
            }
        }
    }

    private func scheduleRefresh(_ delay: Double = 0.25) {
        guard active || cfg.enabled && tapped else { return }
        refreshWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.refreshNow(force: true) }
        refreshWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    // MARK: snapshot (work queue)

    static func axApp(_ pid: pid_t) -> AXUIElement {
        let e = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(e, 0.15)
        return e
    }

    static func zorder() -> [(pid_t, CGWindowID)] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0, let pid = w[kCGWindowOwnerPID as String] as? Int,
                  let id = w[kCGWindowNumber as String] as? Int else { return nil }
            return (pid_t(pid), CGWindowID(id))
        }
    }

    private func refreshNow(force: Bool = false) {
        guard active || cfg.enabled && currentTap != nil else { return }
        guard AXIsProcessTrusted(), force || Date().timeIntervalSince(snapshotAt) > 1 else { return }
        if refreshing {
            refreshAgain = refreshAgain || force
            return
        }
        refreshing = true
        let epoch = refreshEpoch
        if cfg.badges && !refreshingBadges {
            refreshingBadges = true
            badgeWork.async {
                let badges = Self.dockBadges()
                DispatchQueue.main.async {
                    guard self.refreshEpoch == epoch else { return }
                    self.refreshingBadges = false
                    guard self.cfg.badges, self.active || self.currentTap != nil else { return }
                    self.badges = badges
                    if self.active { self.rebuild() }
                }
            }
        }
        work.async {
            let pids = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
                .map(\.processIdentifier).filter { $0 != getpid() }
            let records = Self.windows(pids)
            let order = Self.zorder()
            DispatchQueue.main.async {
                guard self.refreshEpoch == epoch else { return }
                self.refreshing = false
                if self.active || self.cfg.enabled && self.currentTap != nil {
                    self.snap = records
                    self.zorderSnapshot = order
                    self.snapshotAt = Date()
                    if self.active { self.rebuild() }
                }
                if self.refreshAgain {
                    self.refreshAgain = false
                    self.refreshNow(force: true)
                }
            }
        }
    }

    static func windows(_ pids: [pid_t]) -> [WinRec] {
        let cg = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let want = Set(pids)
        var info: [CGWindowID: (pid: pid_t, frame: CGRect, on: Bool, name: String)] = [:]
        for w in cg {
            guard (w[kCGWindowLayer as String] as? Int) == 0, let p = w[kCGWindowOwnerPID as String] as? Int, want.contains(pid_t(p)),
                  let id = w[kCGWindowNumber as String] as? Int else { continue }
            var r = CGRect.zero
            if let b = w[kCGWindowBounds as String] as? NSDictionary { r = CGRect(dictionaryRepresentation: b) ?? .zero }
            if (w[kCGWindowAlpha as String] as? Double ?? 1) <= 0 { continue }
            info[CGWindowID(id)] = (pid_t(p), r, w[kCGWindowIsOnscreen as String] as? Bool ?? false, w[kCGWindowName as String] as? String ?? "")
        }
        let gate = NSLock()
        var out: [WinRec] = []
        var seen = Set<CGWindowID>()
        DispatchQueue.concurrentPerform(iterations: pids.count) { i in
            let pid = pids[i]
            var mine: [WinRec] = []
            for w in (AX.attr(axApp(pid), kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
                guard (AX.attr(w, kAXSubroleAttribute) as? String) == kAXStandardWindowSubrole as String, let id = AX.id(w) else { continue }
                let c = info[id]
                mine.append(WinRec(pid: pid, wid: id, title: AX.attr(w, kAXTitleAttribute) as? String ?? "", ax: w,
                                   minimized: AX.attr(w, kAXMinimizedAttribute) as? Bool ?? false, onScreen: c?.on ?? false,
                                   frame: c?.frame ?? AX.frame(w) ?? .zero))
            }
            gate.lock()
            out += mine
            mine.forEach { seen.insert($0.wid) }
            gate.unlock()
        }
        let remaining = info.filter { !seen.contains($0.key) && $0.value.frame.width >= 120 && $0.value.frame.height >= 80 }
        for (id, c) in remaining where c.on {
            out.append(WinRec(pid: c.pid, wid: id, title: c.name, ax: nil, minimized: false, onScreen: true, frame: c.frame))
        }
        let others = remaining.filter { !$0.value.on }
        if !others.isEmpty, let spaces = SLS.spaces(Array(others.keys)) {
            for (id, c) in others where spaces.contains(id) {
                out.append(WinRec(pid: c.pid, wid: id, title: c.name, ax: nil, minimized: false, onScreen: false, frame: c.frame))
            }
        }
        return out
    }

    static func dockBadges() -> [String: String] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return [:] }
        var out: [String: String] = [:]
        for list in (AX.attr(axApp(dock.processIdentifier), kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            for item in (AX.attr(list, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                guard let label = AX.attr(item, "AXStatusLabel") as? String, !label.isEmpty,
                      let url = AX.attr(item, kAXURLAttribute) as? URL else { continue }
                out[url.standardizedFileURL.path] = label
            }
        }
        return out
    }

    // MARK: building

    private func included(_ app: NSRunningApplication) -> Bool {
        app.activationPolicy == .regular && app.processIdentifier != getpid() && (cfg.hidden || !app.isHidden)
            && !SwitchCfg.matches(cfg.excluded, app)
    }

    private func targetScreen() -> NSScreen? {
        if cfg.display == "mouse" { return NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if let w = snap.first(where: { $0.pid == front && $0.onScreen }), let s = Switcher.screen(containing: w.frame) { return s }
        return NSScreen.main
    }

    static func screen(containing r: CGRect) -> NSScreen? {
        let h = NSScreen.screens.first?.frame.height ?? 0
        let c = CGPoint(x: r.midX, y: h - r.midY)
        return NSScreen.screens.first { $0.frame.contains(c) }
    }

    private func build() -> [SwitchItem] {
        let apps = NSWorkspace.shared.runningApplications.filter(included)
        let byPid = Dictionary(apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { a, _ in a })
        let rank = Dictionary(mru.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let needsWindowOrder = mode != "apps" || drill != nil || !query.isEmpty
            || !cfg.windowless || cfg.scope != "all" || cfg.display != "all"
        let z = needsWindowOrder ? zorderSnapshot : []
        var zr: [CGWindowID: Int] = [:]
        for (i, w) in z.enumerated() where zr[w.1] == nil { zr[w.1] = i }
        let wr = Dictionary(wmru.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let onNow = Set(z.map(\.1))
        let space = cfg.scope != "all"
        let screen = cfg.display != "all" || cfg.scope == "screen" ? targetScreen() : nil

        var wins = snap.filter { w in
            guard let app = byPid[w.pid] else { return false }
            if w.minimized && !cfg.minimized { return false }
            let on = onNow.contains(w.wid)
            if space && !(on || w.minimized || app.isHidden) { return false }
            if let screen, !w.minimized, Switcher.screen(containing: w.frame)?.frame != screen.frame { return false }
            return true
        }
        wins.sort { a, b in
            let za = zr[a.wid], zb = zr[b.wid]
            if za != nil || zb != nil { return (za ?? .max) < (zb ?? .max) }
            let ma = wr[a.wid] ?? .max, mb = wr[b.wid] ?? .max
            if ma != mb { return ma < mb }
            return (rank[a.pid] ?? .max) < (rank[b.pid] ?? .max)
        }
        var per: [pid_t: [WinRec]] = [:]
        for w in wins { per[w.pid, default: []].append(w) }
        let anyWin = Set(snap.map(\.pid))

        func appItem(_ a: NSRunningApplication) -> SwitchItem {
            var it = SwitchItem(kind: .app, pid: a.processIdentifier, app: a, path: a.bundleURL?.path ?? "", bundle: a.bundleIdentifier ?? "",
                                name: a.localizedName ?? "", title: a.localizedName ?? "")
            it.hidden = a.isHidden
            it.count = per[a.processIdentifier]?.count ?? 0
            it.previewWindow = per[a.processIdentifier]?.first?.wid ?? 0
            if cfg.badges { it.badge = badges[it.path] ?? "" }
            return it
        }
        func winItem(_ w: WinRec, _ a: NSRunningApplication, _ depth: Int) -> SwitchItem {
            var it = appItem(a)
            it.kind = .window
            it.wid = w.wid
            it.ax = w.ax
            it.title = w.title.isEmpty ? it.name : w.title
            it.minimized = w.minimized
            it.depth = depth
            if depth > 0 { it.badge = "" }
            return it
        }
        let appsOK: (NSRunningApplication) -> Bool = { a in
            if per[a.processIdentifier] != nil { return true }
            if !anyWin.contains(a.processIdentifier) { return self.cfg.windowless }
            return !space && screen == nil
        }
        let sortedApps = apps.filter(appsOK).sorted { (rank[$0.processIdentifier] ?? .max) < (rank[$1.processIdentifier] ?? .max) }

        var out: [SwitchItem] = []
        if let d = drill, let a = byPid[d.pid] {
            if d.tabs {
                out = tabItems(a, depth: 0)
            } else {
                out = (per[d.pid] ?? []).map { winItem($0, a, 0) }
            }
            return out
        }
        switch !query.isEmpty && mode == "apps" ? "grouped" : mode {
        case "windows":
            for w in wins { if let a = byPid[w.pid] { out.append(winItem(w, a, 0)) } }
            for a in sortedApps where per[a.processIdentifier] == nil { out.append(appItem(a)) }
        case "grouped":
            for a in sortedApps {
                out.append(appItem(a))
                if let ws = per[a.processIdentifier], ws.count > 1 || cfg.tabs || !query.isEmpty { out += ws.map { winItem($0, a, 1) } }
            }
        default:
            out = sortedApps.map(appItem)
        }
        if cfg.tabs { out = withTabs(out, byPid) }
        return pin(out)
    }

    private func tabItems(_ a: NSRunningApplication, depth: Int) -> [SwitchItem] {
        (tabs[a.processIdentifier] ?? []).map { t in
            var it = SwitchItem(kind: .tab, pid: a.processIdentifier, app: a, path: a.bundleURL?.path ?? "", bundle: a.bundleIdentifier ?? "",
                                name: a.localizedName ?? "", title: t.4.isEmpty ? "Untitled" : t.4)
            it.tab = (t.0, t.1)
            it.depth = depth
            it.hidden = a.isHidden
            return it
        }
    }

    private func withTabs(_ list: [SwitchItem], _ byPid: [pid_t: NSRunningApplication]) -> [SwitchItem] {
        var out: [SwitchItem] = []
        var done = Set<pid_t>()
        for (i, it) in list.enumerated() {
            out.append(it)
            guard let a = byPid[it.pid], let ts = tabs[it.pid], !ts.isEmpty, !done.contains(it.pid) else { continue }
            let last = list.lastIndex { $0.pid == it.pid } ?? i
            guard i == last else { continue }
            done.insert(it.pid)
            out += tabItems(a, depth: it.depth + 1)
        }
        return out
    }

    private func pin(_ list: [SwitchItem]) -> [SwitchItem] {
        guard !cfg.pinned.isEmpty, drill == nil else { return list }
        var groups = [[SwitchItem]](repeating: [], count: cfg.pinned.count)
        var rest: [SwitchItem] = []
        for var item in list {
            if let position = cfg.pinned.firstIndex(where: { SwitchCfg.matches($0, bundle: item.bundle, name: item.name, path: item.path) }) {
                item.pinned = true
                groups[position].append(item)
            } else { rest.append(item) }
        }
        var head: [SwitchItem] = []
        for (index, p) in cfg.pinned.enumerated() {
            if !groups[index].isEmpty { head.append(contentsOf: groups[index]) } else if let url = Switcher.resolve(p) {
                var it = SwitchItem(kind: .launch, path: url.path, name: Switcher.appName(url.path), title: Switcher.appName(url.path))
                it.pinned = true
                head.append(it)
            }
        }
        return head + rest
    }

    static func appName(_ path: String) -> String {
        FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
    }

    private static var resolved: [String: URL?] = [:]
    static func resolve(_ s: String) -> URL? {
        if let r = resolved[s] { return r }
        let u = Host.appURL(s).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        resolved[s] = u
        return u
    }

    private func initial(_ list: [SwitchItem], back: Bool) -> Int {
        guard list.count > 1 else { return 0 }
        if back { return list.count - 1 }
        let front = frontPID
        let perWindow = mode == "windows"
        let ar = Dictionary(mru.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        if !perWindow {
            return list.indices.lazy.filter {
                let item = list[$0]
                return item.pid != front && item.kind != .launch && item.depth == 0
            }.min { (ar[list[$0].pid] ?? .max) < (ar[list[$1].pid] ?? .max) } ?? 1
        }

        let z = zorderSnapshot
        let top = z.first { $0.0 == front }?.1
        let zr = Dictionary(z.enumerated().map { ($1.1, $0) }, uniquingKeysWith: { a, _ in a })
        let wr = Dictionary(wmru.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        func rec(_ it: SwitchItem) -> Int {
            let a = ar[it.pid] ?? 9_999
            if it.wid != 0 { return zr[it.wid] ?? wr[it.wid].map { 10_000 + $0 } ?? 20_000 + a }
            return 30_000 + a
        }
        return list.indices.lazy.filter {
            let it = list[$0]
            return it.kind != .launch && !(it.pid == front && (it.kind == .app || it.wid == top))
        }.min { rec(list[$0]) < rec(list[$1]) } ?? 1
    }

    // MARK: tap thread

    private static let modifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
    private static let actionKeys: Set<String> = ["q", "h", "w", "m", "n", "f"]

    private static func printable(_ chars: String) -> Bool {
        !chars.isEmpty && chars.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    private static func startsSearch(_ code: Int, _ flags: CGEventFlags, _ chars: String, _ cfg: TapCfg) -> Bool {
        if cfg.search >= 0 && code == cfg.search { return true }
        let key = Keys.names[code] ?? ""
        return cfg.type && (cfg.code < 0 || code != cfg.code) && !["`", "\\"].contains(key) && printable(chars)
            && !flags.contains(.maskAlternate) && !(flags.contains(.maskShift) && actionKeys.contains(key))
    }

    private func handle(_ type: CGEventType, _ e: CGEvent) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if type == .keyUp {
            let code = Int(e.getIntegerValueField(.keyboardEventKeycode))
            let matched = consumedKeys.removeValue(forKey: code) != nil
            return matched && captureAcceptsInputLocked && canConsume()
        }
        guard captureAcceptsInputLocked else { return false }
        let c = tcfg
        let id = tstate.id
        let flags = e.flags
        let have = flags.intersection(Self.modifiers)
        if type == .flagsChanged {
            if tstate.active && !tstate.sticky && !have.isSuperset(of: c.mods), canConsume() {
                tstate.active = false
                DispatchQueue.main.async { if self.ownsSession(id) { self.commit() } }
            }
            return false
        }
        guard type == .keyDown else { return false }
        let code = Int(e.getIntegerValueField(.keyboardEventKeycode))
        if e.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            guard let owner = consumedKeys[code], canConsume() else { return false }
            if !tstate.active || owner != id { return true }
        } else if !tstate.active {
            let triggerMods = c.mods.contains(.maskShift) ? have : have.subtracting(.maskShift)
            guard code == c.code, triggerMods == c.mods,
                  !frontNames.contains(where: c.pass.contains), canConsume() else { return false }
            let next = id + 1
            consumedKeys[code] = next
            tstate = TapState(id: next, active: true, sticky: c.sticky || c.mods.isEmpty)
            let back = !c.mods.contains(.maskShift) && flags.contains(.maskShift)
            DispatchQueue.main.async {
                guard self.session < next, self.captureAcceptsInput else { return }
                self.session = next
                self.begin(back: back)
            }
            return true
        } else {
            guard canConsume() else { return false }
            consumedKeys[code] = id
        }
        var chars = ""
        if code != c.code || tstate.searching {
            var len = 0
            var buf = [UniChar](repeating: 0, count: 16)
            e.keyboardGetUnicodeString(maxStringLength: buf.count, actualStringLength: &len, unicodeString: &buf)
            chars = String(utf16CodeUnits: buf, count: min(len, buf.count))
        }
        if !tstate.searching && Self.startsSearch(code, flags, chars, c) {
            tstate.searching = true
            tstate.sticky = true
        }
        DispatchQueue.main.async {
            if self.ownsSession(id) { self.key(code, flags, chars) }
        }
        return true
    }

    // A revocation can arrive between periodic checks. Check only candidate events.
    private func canConsume() -> Bool {
        if isTrusted() { return true }
        interruptCaptureLocked()
        return false
    }

    private var captureAcceptsInput: Bool {
        lock.lock()
        defer { lock.unlock() }
        return captureAcceptsInputLocked
    }

    private var captureAcceptsInputLocked: Bool {
        captureRequested && tcfg.code >= 0 && tapLoop != nil && !captureSuspended && !captureInterrupted
    }

    private func ownsSession(_ id: Int) -> Bool {
        session == id && captureAcceptsInput
    }

    private func checkMods() {
        guard active else { return }
        let have = CGEventSource.flagsState(.combinedSessionState).intersection(Self.modifiers)
        lock.lock()
        let release = tstate.id == session && tstate.active && !tstate.sticky && !have.isSuperset(of: tcfg.mods) && canConsume()
        if release { tstate.active = false }
        lock.unlock()
        if release { commit() }
    }

    // MARK: main thread

    func show(mode m: String? = nil, layout l: String? = nil, search: Bool = false, query q: String = "", back: Bool = false) {
        if active { finish() }
        override = (m, l)
        lock.lock()
        session = tstate.id + 1
        tstate = TapState(id: session, active: true, sticky: true, searching: search || !q.isEmpty)
        lock.unlock()
        begin(back: back, sticky: true)
        searching = search
        if !q.isEmpty { setQuery(q) }
        present()
    }

    private func begin(back: Bool, sticky: Bool = false) {
        if !cfgLoaded { reload() }
        if !sticky { override = (nil, nil) }
        active = true
        shown = false
        moved = false
        presentationScreen = nil
        backwards = back
        searching = false
        query = ""
        drill = nil
        base = build()
        items = base
        guard !items.isEmpty || sticky else {
            cancel()
            return
        }
        index = initial(items, back: back)
        showWork?.cancel()
        if !sticky {
            let work = DispatchWorkItem { [weak self] in self?.present() }
            showWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, cfg.delay), execute: work)
            modTimer?.invalidate()
            modTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.checkMods() }
        }
        if mode != "apps" || !cfg.windowless || cfg.scope != "all" || cfg.display != "all" { refreshNow() }
    }

    private var thumbWidth: CGFloat { max(160, cfg.size * 2.6) }
    private var currentLayout: String { searching ? "list" : layoutKind }

    private func rebuild() {
        let keep = items.indices.contains(index) ? items[index].key : nil
        base = build()
        apply(keep: moved || !query.isEmpty || drill != nil ? keep : nil)
    }

    private func capturePreviews() {
        guard shown, capturesPreviews else { return }
        let width = cfg.previewStyle.captureWidth(thumbWidth * 2)
        Thumbs.capture(view.previewIDs(), width: width, style: cfg.previewStyle) { [weak self] id in
            self?.view.previewArrived(id)
        }
    }

    private func apply(keep: String?) {
        if query.isEmpty {
            items = base
        } else {
            let q = Array(query.lowercased())
            var scored: [(Int, Int, SwitchItem)] = []
            for (i, it) in base.enumerated() {
                let label = it.title(for: cfg.previewStyle)
                let title = Fuzzy.score(q, label)
                let windowInAppSearch = mode == "apps" && drill == nil && it.kind == .window
                if windowInAppSearch {
                    if let title, label != it.name { scored.append((title, i, it)) }
                } else if let score = title ?? Fuzzy.score(q, it.name) {
                    scored.append((max(score, Fuzzy.score(q, it.name).map { $0 - 3 } ?? .min), i, it))
                }
            }
            scored.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
            items = scored.map { var it = $0.2; it.depth = 0; return it }
            if cfg.launch && drill == nil {
                let running = Set(base.map(\.path))
                var extra: [(Int, SwitchItem)] = []
                for (name, path) in installedApps() where !running.contains(path) {
                    if let s = Fuzzy.score(q, name) { extra.append((s, SwitchItem(kind: .launch, path: path, name: name, title: name))) }
                }
                items += extra.sorted { $0.0 > $1.0 }.prefix(6).map(\.1)
            }
        }
        if let keep, let i = items.firstIndex(where: { $0.key == keep }) {
            index = i
        } else if !query.isEmpty || drill != nil {
            index = 0
        } else {
            index = min(index, max(0, items.count - 1))
            if !moved { index = initial(items, back: backwards) }
        }
        render()
    }

    private func installedApps() -> [(String, String)] {
        if Date().timeIntervalSince(installedAt) > 300 {
            installedAt = Date()
            work.async {
                let list = Switcher.scanApps()
                DispatchQueue.main.async {
                    self.installed = list
                    if self.active && !self.query.isEmpty { self.apply(keep: nil) }
                }
            }
        }
        return installed
    }

    static func scanApps() -> [(String, String)] {
        let fm = FileManager.default
        var out: [(String, String)] = []
        var seen = Set<String>()
        func scan(_ dir: String, _ depth: Int) {
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where !name.hasPrefix(".") {
                let p = dir + "/" + name
                if name.hasSuffix(".app") {
                    let n = String(name.dropLast(4))
                    if seen.insert(n).inserted { out.append((n, p)) }
                } else if depth > 0 {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue { scan(p, depth - 1) }
                }
            }
        }
        for d in ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications", "/System/Library/CoreServices/Applications"] {
            scan(d, 1)
        }
        return out
    }

    private func startSearch() {
        searching = true
        lock.lock()
        if tstate.id == session {
            tstate.searching = true
            tstate.sticky = true
        }
        lock.unlock()
        present()
        watchClicks()
    }

    private func setQuery(_ q: String) {
        if !searching { startSearch() }
        let needsBuild = query.isEmpty != q.isEmpty
        query = q
        if needsBuild { base = build() }
        apply(keep: nil)
        if !shown { present() }
    }

    private func key(_ code: Int, _ f: CGEventFlags, _ chars: String) {
        guard active else { return }
        let k = Keys.names[code] ?? ""
        let shift = f.contains(.maskShift), alt = f.contains(.maskAlternate)
        if !searching && Self.startsSearch(code, f, chars, tcfg) {
            startSearch()
            if code == tcfg.search { return }
        }
        if code >= 0 && code == tcfg.code && !(searching && k.count == 1) {
            step(shift && !tcfg.mods.contains(.maskShift) ? -1 : 1)
            return
        }
        switch k {
        case "escape":
            if !query.isEmpty { setQuery("") } else if drill != nil { undrill() } else { cancel() }
        case "enter": commit()
        case "left": move(dx: -1, dy: 0)
        case "right": move(dx: 1, dy: 0)
        case "up": move(dx: 0, dy: -1)
        case "down":
            let limit = ((presentationScreen ?? targetScreen())?.visibleFrame.width ?? 1200) - 80
            if !cfg.windowDrill || searching || currentLayout == "list" ||
                !view.fitsSingleRow(items.count, layout: currentLayout, size: cfg.size, thumb: thumbWidth, width: limit) ||
                !drillWindows(1, multiple: true) {
                move(dx: 0, dy: 1)
            }
        case "pageup": step(-5)
        case "pagedown": step(5)
        case "`" where !searching: sameApp(shift ? -1 : 1)
        case "\\" where !searching: drillTabs()
        case "delete":
            if !query.isEmpty { setQuery(String(query.dropLast())) }
        default:
            let text = Self.printable(chars)
            if searching {
                if text { setQuery(query + chars) }
            } else if Self.actionKeys.contains(k) {
                act(k, force: alt)
            } else if let n = Int(k), n >= 1, n <= items.count {
                index = n - 1
                commit()
            } else if text, let c = chars.lowercased().first {
                let order = items.indices.map { (index + 1 + $0) % items.count }
                if let i = order.first(where: { items[$0].title(for: cfg.previewStyle).lowercased().first == c }) { select(i) }
            }
        }
    }

    func send(_ chord: String) -> Bool {
        let (mods, k) = Keys.split(chord)
        let code = Keys.codes[k] ?? -1
        let chars = k.count == 1 ? (mods.contains("shift") ? k.uppercased() : k) : k == "space" ? " " : ""
        key(code, Host.flags(mods), chars)
        return active
    }

    func step(_ d: Int) {
        guard !items.isEmpty else { return }
        moved = true
        let count = items.count
        index = (index + d % count + count) % count
        if shown, view.select(index) { capturePreviews() }
    }

    func select(_ i: Int) {
        guard items.indices.contains(i) else { return }
        moved = true
        index = i
        if shown, view.select(index) { capturePreviews() }
    }

    private func move(dx: Int, dy: Int) {
        guard !items.isEmpty else { return }
        if currentLayout == "list" || drill != nil && items.count <= view.columns {
            step(dx + dy)
            return
        }
        let cols = max(1, view.columns)
        if dy == 0 { step(dx); return }
        moved = true
        let n = index + dy * cols
        index = n < 0 ? index % cols : n >= items.count ? min(items.count - 1, index) : n
        if shown, view.select(index) { capturePreviews() }
    }

    private func drillWindows(_ direction: Int, multiple: Bool) -> Bool {
        guard drill == nil, items.indices.contains(index) else { return false }
        let item = items[index]
        guard item.kind == .app, item.count >= (multiple ? 2 : 1) else { return false }
        drill = (item.pid, false, item.key)
        base = build()
        items = base
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        index = direction < 0 ? max(0, items.count - 1) : items.count > 1 && item.pid == front ? 1 : 0
        present()
        return true
    }

    private func sameApp(_ d: Int) {
        guard items.indices.contains(index) else { return }
        if mode == "apps", drillWindows(d, multiple: false) { return }
        let pid = items[index].pid
        let same = items.indices.filter { items[$0].pid == pid && items[$0].kind != .app }
        guard !same.isEmpty else { return }
        let pos = same.firstIndex(of: index) ?? (d > 0 ? -1 : 0)
        select(same[(pos + d + same.count) % same.count])
    }

    private func drillTabs() {
        guard items.indices.contains(index), let a = items[index].app, Tabs.kind(a.bundleIdentifier ?? "") != nil else { return }
        drill = (a.processIdentifier, true, drill?.origin ?? items[index].key)
        query = ""
        base = build()
        items = base
        index = 0
        present()
        render()
        fetchTabs(ask: true, only: a)
    }

    private func undrill() {
        let origin = drill?.origin
        drill = nil
        base = build()
        items = base
        index = items.firstIndex { $0.key == origin } ?? initial(items, back: backwards)
        moved = true
        render()
    }

    private func fetchTabs(ask: Bool, only: NSRunningApplication? = nil) {
        let apps = only.map { [$0] } ?? NSWorkspace.shared.runningApplications.filter { Tabs.kind($0.bundleIdentifier ?? "") != nil }
        for a in apps {
            let pid = a.processIdentifier, id = a.bundleIdentifier ?? ""
            Tabs.queue.async {
                guard let list = Tabs.list(id, ask: ask) else { return }
                DispatchQueue.main.async {
                    self.tabs[pid] = list
                    if self.active { self.rebuild() }
                }
            }
        }
    }

    private func act(_ k: String, force: Bool) {
        guard items.indices.contains(index) else { return }
        let it = items[index]
        let app = it.app
        switch k {
        case "q":
            guard let app else { return }
            _ = force ? app.forceTerminate() : app.terminate()
        case "h":
            guard let app else { return }
            _ = app.isHidden ? app.unhide() : app.hide()
        case "n":
            guard let app else { return }
            finish()
            commitItem(it)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { _ = app.isActive ? Host.tap("cmd+n") : false }
            return
        default:
            guard let app, !app.isTerminated, it.kind == .window || it.kind == .app else { return }
            let pid = it.pid, selectedWindow = it.wid
            actq.async {
                guard !app.isTerminated else { return }
                let found: AXUIElement?
                if it.kind == .window {
                    guard selectedWindow != 0 else { return }
                    if let ax = it.ax, AX.id(ax) == selectedWindow { found = ax }
                    else { found = AX.windows(of: pid).first { AX.id($0) == selectedWindow } }
                } else {
                    let owner = Switcher.axApp(pid)
                    found = (AX.attr(owner, kAXFocusedWindowAttribute) ?? AX.attr(owner, kAXMainWindowAttribute)).map { $0 as! AXUIElement }
                }
                guard let w = found else { return }
                switch k {
                case "w":
                    if let b = AX.attr(w, kAXCloseButtonAttribute) { AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString) }
                case "m":
                    let on = AX.attr(w, kAXMinimizedAttribute) as? Bool ?? false
                    AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, on ? kCFBooleanFalse : kCFBooleanTrue)
                case "f":
                    let on = AX.attr(w, "AXFullScreen") as? Bool ?? false
                    AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, on ? kCFBooleanFalse : kCFBooleanTrue)
                default: break
                }
            }
        }
        moved = true
        scheduleRefresh(0.2)
    }

    private func present() {
        guard active else { return }
        showWork?.cancel()
        let p = panel ?? makePanel()
        panel = p
        let fresh = !shown
        if fresh { presentationScreen = targetScreen() }
        shown = true
        if fresh { applyTheme() } else { render() }
        if fresh {
            p.alphaValue = Theme.current.animate ? 0 : 1
            if !tapped { p.makeKeyAndOrderFront(nil) } else { p.orderFrontRegardless() }
            if Theme.current.animate { NSAnimationContext.runAnimationGroup { $0.duration = 0.08; p.animator().alphaValue = 1 } }
            view.armHover()
            refreshNow()
            if cfg.tabs { fetchTabs(ask: false) }
            lock.lock()
            let sticky = tstate.sticky
            lock.unlock()
            if sticky { watchClicks() }
            Host.emit("switcher.open", ["count": items.count])
        }
    }

    func applyTheme() {
        guard shown else { return }
        backdrop?.apply(Theme.current)
        render()
    }

    private func render() {
        guard shown, let p = panel else { return }
        let screen = presentationScreen ?? targetScreen() ?? NSScreen.main
        let area = screen?.visibleFrame ?? .zero
        let layout = currentLayout
        let wantsPreviews = layout == "previews" && cfg.previewStyle.needsScreenRecording
        let available = wantsPreviews && CGPreflightScreenCaptureAccess()
        if capturesPreviews && !available { Thumbs.clear() }
        capturesPreviews = available
        view.configure(layout: layout, size: cfg.size, thumb: thumbWidth, previewStyle: cfg.previewStyle, titles: cfg.titles,
                       query: query, searching: searching || !query.isEmpty,
                       hint: wantsPreviews && !available ? "Window previews need Screen Recording" : nil,
                       max: NSSize(width: area.width - 80, height: area.height - 80))
        view.items = items
        let size = view.measure()
        let y = min(area.maxY - size.height, area.midY - size.height / 2 + min(area.height * 0.06, 60))
        let frame = NSRect(x: area.midX - size.width / 2, y: y, width: size.width, height: size.height).integral
        view.frame = NSRect(origin: .zero, size: size)
        if p.frame != frame { p.setFrame(frame, display: false) }
        _ = view.select(index)
        view.needsDisplay = true
        capturePreviews()
    }

    private func makePanel() -> HUDPanel {
        let p = HUDPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.setAccessibilityLabel("App switcher")
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .popUpMenu
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.acceptsMouseMovedEvents = true
        p.animationBehavior = .none
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let b = Backdrop(frame: .zero)
        b.autoresizingMask = [.width, .height]
        b.content.addSubview(view)
        backdrop = b
        p.contentView = b
        view.onPick = { [weak self] i in
            self?.index = i
            self?.commit()
        }
        view.onMenu = { [weak self] i in self?.contextMenu(at: i) }
        view.onHover = { [weak self] i in
            self?.moved = true
            self?.index = i
        }
        view.onScroll = { [weak self] d in self?.step(d) }
        view.onFix = { [weak self] in
            self?.cancel()
            AppPermissions.requestScreenRecording()
        }
        view.onKey = { [weak self] e in
            var f = CGEventFlags()
            if e.modifierFlags.contains(.shift) { f.insert(.maskShift) }
            if e.modifierFlags.contains(.option) { f.insert(.maskAlternate) }
            if e.modifierFlags.contains(.command) { f.insert(.maskCommand) }
            if e.modifierFlags.contains(.control) { f.insert(.maskControl) }
            self?.key(Int(e.keyCode), f, e.characters ?? "")
        }
        view.icon = { it, size in SwitchIcons.get(it.path, it.app) }
        view.thumb = { Thumbs.get($0, style: $1) }
        return p
    }

    private func contextMenu(at i: Int) -> NSMenu? {
        guard active, items.indices.contains(i) else { return nil }
        let selected = items[i]
        index = i
        _ = view.select(i, reveal: false)
        lock.lock()
        if tstate.id == session { tstate.sticky = true }
        lock.unlock()
        watchClicks()
        var choices = [("Switch To", "", "arrowshape.turn.up.forward")]
        if selected.kind == .app || selected.kind == .window {
            choices.append((selected.hidden ? "Show App" : "Hide App", "h", "eye"))
            if selected.kind == .window {
                choices.append((selected.minimized ? "Restore Window" : "Minimize Window", "m", "minus.square"))
                choices.append(("Close Window", "w", "xmark.square"))
            }
            choices.append(("Quit App", "q", "power"))
        }
        let key = selected.key
        let menuItems = choices.map { ["name": $0.0, "icon": "symbol:" + $0.2] }
        return Menus.build(menuItems) { [weak self] path in
            guard let self, self.active, let action = path.first, choices.indices.contains(action),
                  let row = self.items.firstIndex(where: { $0.key == key }) else { return }
            self.index = row
            let command = choices[action].1
            if command.isEmpty { self.commit() } else { self.act(command, force: false) }
        }
    }

    private func watchClicks() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.active, let p = self.panel, !p.frame.contains(NSEvent.mouseLocation) else { return }
            self.cancel()
        }
    }

    private func finish() {
        active = false
        shown = false
        searching = false
        drill = nil
        query = ""
        override = (nil, nil)
        presentationScreen = nil
        lock.lock()
        if tstate.id == session { tstate = TapState(id: session) }
        lock.unlock()
        showWork?.cancel()
        modTimer?.invalidate()
        modTimer = nil
        if let m = clickMonitor {
            NSEvent.removeMonitor(m)
            clickMonitor = nil
        }
        panel?.orderOut(nil)
        view.items = []
        _ = view.select(0)
        base = []
        items = []
        index = 0
        capturesPreviews = false
        Thumbs.clear()
        if !cfg.tabs { tabs = [:] }
    }

    func commit() {
        guard active else { return }
        let it = items.indices.contains(index) ? items[index] : nil
        finish()
        guard let it else { return }
        commitItem(it)
    }

    func cancel() {
        guard active else { return }
        finish()
        Host.emit("switcher.close", nil)
    }

    private func commitItem(_ it: SwitchItem) {
        switch it.kind {
        case .launch:
            let c = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: it.path), configuration: c)
        case .app:
            guard let app = it.app, !app.isTerminated else { return }
            if app.isHidden { app.unhide() }
            let pid = it.pid
            let activated = app.activate(from: NSRunningApplication.current, options: [.activateAllWindows])
                || app.activate(options: [.activateAllWindows])
            if activated {
                touch(pid)
                frontPID = pid
            } else {
                let previous = NSWorkspace.shared.frontmostApplication?.processIdentifier
                actq.async {
                    guard !app.isTerminated, let top = Self.zorder().first(where: { $0.0 == pid })?.1,
                          NSWorkspace.shared.frontmostApplication?.processIdentifier == previous else { return }
                    _ = SLS.front(pid, top, all: true)
                }
            }
            if let first = snap.first(where: { $0.pid == pid }), first.minimized, let w = first.ax,
               !snap.contains(where: { $0.pid == pid && !$0.minimized }) {
                actq.async {
                    guard !app.isTerminated, !Self.zorder().contains(where: { $0.0 == pid }),
                          (AX.attr(w, kAXMinimizedAttribute) as? Bool) == true else { return }
                    AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                }
            }
        case .window:
            guard let app = it.app, !app.isTerminated else { return }
            if app.isHidden { app.unhide() }
            let (pid, wid) = (it.pid, it.wid)
            actq.async {
                guard !app.isTerminated else { return }
                let application = Self.axApp(pid)
                func select(_ window: AXUIElement) -> Bool {
                    guard AX.id(window) == wid else { return false }
                    if it.minimized { AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
                    return AX.raise(window, in: application)
                }
                var selected = it.ax.map(select) ?? false
                if !selected && !app.isTerminated {
                    selected = SLS.front(pid, wid, all: false)
                    if let windows = AX.attr(application, kAXWindowsAttribute) as? [AXUIElement],
                       let window = windows.first(where: { AX.id($0) == wid }) {
                        selected = select(window) || selected
                    }
                }
                DispatchQueue.main.async {
                    if selected && !app.isTerminated {
                        self.touch(pid)
                        self.touchWin(wid)
                        Host.emit("switcher.pick", it.dict)
                    } else {
                        Toast.show("Couldn’t switch to that window")
                    }
                }
            }
            return
        case .tab:
            guard let app = it.app, !app.isTerminated else { return }
            let (id, tab) = (app.bundleIdentifier ?? "", it.tab)
            Tabs.queue.async {
                let selected = !app.isTerminated && Tabs.select(id, window: tab.0, tab: tab.1)
                DispatchQueue.main.async {
                    if selected { self.touch(it.pid); Host.emit("switcher.pick", it.dict) }
                    else { Toast.show("Couldn’t switch to that tab") }
                }
            }
            return
        }
        let d = it.dict
        DispatchQueue.main.async { Host.emit("switcher.pick", d) }
    }

    // MARK: Lua

    func describe(fresh: Bool, mode m: String?) -> [[String: Any]] {
        if active { return items.map(\.dict) }
        if !cfgLoaded { reload() }
        if fresh || snap.isEmpty {
            let pids = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier)
            snap = Switcher.windows(pids)
            zorderSnapshot = Self.zorder()
        }
        let saved = override
        override = (m, nil)
        defer { override = saved }
        return build().map(\.dict)
    }

    var state: [String: Any] {
        lock.lock()
        let s = tstate
        lock.unlock()
        let capture = capture
        return ["active": active, "visible": shown, "enabled": capture.requested, "tap": capture.capturing, "index": index + 1, "count": items.count,
                "query": query, "searching": searching, "sticky": s.sticky, "mode": mode, "layout": layoutKind, "trigger": cfg.trigger,
                "selected": items.indices.contains(index) ? items[index].dict : NSNull(),
                "accessibility": capture.trusted, "screen": CGPreflightScreenCaptureAccess()]
    }

    var recent: [[String: Any]] {
        mru.compactMap { NSRunningApplication(processIdentifier: $0) }.filter { $0.activationPolicy == .regular }.map(Host.describe)
    }

    static func install() {
        Host.on("switcher.show") { a in
            Switcher.shared.show(mode: a["mode"] as? String, layout: a["layout"] as? String, search: a.bool("search"),
                                 query: a.str("query"), back: a.bool("back"))
            return Switcher.shared.active
        }
        Host.on("switcher.hide") { _ in Switcher.shared.cancel(); return nil }
        Host.on("switcher.state") { _ in Switcher.shared.state }
        Host.on("switcher.items") { a in Switcher.shared.describe(fresh: a.bool("fresh"), mode: a["mode"] as? String) }
        Host.on("switcher.mru") { _ in Switcher.shared.recent }
        Host.on("switcher.step") { a in
            let s = Switcher.shared
            if let to = a["to"] as? NSNumber {
                if to.intValue > 0 { s.select(to.intValue - 1) }
            } else { s.step(a.int("by", 1)) }
            return s.active ? s.index + 1 : nil
        }
        Host.on("switcher.key") { a in Switcher.shared.send(a.str("key")) }
        Host.on("switcher.query") { a in
            guard Switcher.shared.active else { return false }
            Switcher.shared.setQuery(a.str("text"))
            return true
        }
        Host.on("switcher.activate") { a in
            let s = Switcher.shared
            guard s.active else { return false }
            if let i = a["index"] as? NSNumber {
                guard i.intValue > 0, s.items.indices.contains(i.intValue - 1) else { return false }
                s.select(i.intValue - 1)
            }
            s.commit()
            return true
        }
        Host.on("switcher.reload") { _ in Switcher.shared.reload(); return nil }
        Host.on("switcher.snapshot") { a in Switcher.shared.snapshot(a.str("path")) }
    }

    func snapshot(_ path: String) -> Bool {
        guard active, shown, let p = panel, p.isVisible, let id = CGWindowID(exactly: p.windowNumber),
              !path.isEmpty, CGPreflightScreenCaptureAccess() else { return false }
        let requestedSession = session
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        Task { @MainActor in
            @MainActor func stillVisible() -> Bool {
                self.session == requestedSession && self.active && self.shown && self.panel === p && p.isVisible
            }
            guard let content = try? await SCShareableContent.currentProcess, stillVisible(),
                  let window = content.windows.first(where: { $0.windowID == id && $0.owningApplication?.processID == getpid() }) else { return }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale)
            let cfg = SCStreamConfiguration()
            cfg.width = max(1, Int((window.frame.width * scale).rounded()))
            cfg.height = max(1, Int((window.frame.height * scale).rounded()))
            cfg.ignoreShadowsSingleWindow = true
            cfg.includeChildWindows = false
            cfg.showsCursor = false
            guard let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg),
                  stillVisible(), let data = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else { return }
            try? data.write(to: url, options: .atomic)
        }
        return true
    }
}

// MARK: helpers

enum Fuzzy {
    static func score(_ q: [Character], _ s: String) -> Int? {
        guard !q.isEmpty else { return 0 }
        let t = Array(s.lowercased())
        var qi = 0, score = 0, last = -2
        for (i, c) in t.enumerated() where qi < q.count && c == q[qi] {
            let boundary = i == 0 || " -_./:·".contains(t[i - 1])
            score += boundary ? 12 : 2
            if last == i - 1 { score += 6 }
            if i == 0 { score += 8 }
            score -= min(i - last - 1, 6)
            last = i
            qi += 1
        }
        return qi == q.count ? score - t.count / 8 : nil
    }
}

enum SLS {
    private static let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static func sym<T>(_ name: String, _ t: T.Type) -> T? {
        guard let s = dlsym(h, name) ?? dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(s, to: t)
    }

    typealias Conn = @convention(c) () -> Int32
    typealias SpacesFor = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    typealias SetFront = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    typealias Post = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    typealias PSN = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus

    private static let conn = sym("SLSMainConnectionID", Conn.self)?() ?? 0
    private static let spacesFor = sym("SLSCopySpacesForWindows", SpacesFor.self)
    private static let setFront = sym("_SLPSSetFrontProcessWithOptions", SetFront.self)
    private static let post = sym("SLPSPostEventRecordTo", Post.self)
    private static let psn = sym("GetProcessForPID", PSN.self)

    static func spaces(_ ids: [CGWindowID]) -> Set<CGWindowID>? {
        guard let spacesFor, conn != 0 else { return nil }
        var out = Set<CGWindowID>()
        for id in ids {
            guard let r = spacesFor(conn, 0x7, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [Any], !r.isEmpty else { continue }
            out.insert(id)
        }
        return out
    }

    static func front(_ pid: pid_t, _ wid: CGWindowID, all: Bool) -> Bool {
        guard let setFront, let post, let psn else { return false }
        var p = ProcessSerialNumber()
        guard psn(pid, &p) == noErr, setFront(&p, wid, all ? 0x100 : 0x200) == .success else { return false }
        var bytes = [UInt8](repeating: 0, count: 0xf8)
        bytes[0x04] = 0xf8
        bytes[0x3a] = 0x10
        var w = wid
        withUnsafeBytes(of: &w) { for i in 0..<4 { bytes[0x3c + i] = $0[i] } }
        for i in 0x20..<0x30 { bytes[i] = 0xff }
        bytes[0x08] = 0x01
        _ = post(&p, &bytes)
        bytes[0x08] = 0x02
        _ = post(&p, &bytes)
        return true
    }
}

enum SwitchIcons {
    private static var lock = os_unfair_lock()
    private static var cache: [String: NSImage] = [:]
    private static var pending = Set<String>()
    private static let queue = DispatchQueue(label: "zwei.switcher.icons", qos: .utility)

    static func get(_ path: String, _ app: NSRunningApplication?) -> NSImage? {
        os_unfair_lock_lock(&lock)
        let hit = cache[path]
        os_unfair_lock_unlock(&lock)
        if let hit { return hit }
        if !path.isEmpty { load(path) }
        return app?.icon ?? (path.isEmpty ? nil : NSWorkspace.shared.icon(forFile: path))
    }

    static func warm(_ apps: [NSRunningApplication]) {
        for a in apps { if let p = a.bundleURL?.path { load(p) } }
    }

    private static func load(_ path: String) {
        os_unfair_lock_lock(&lock)
        let go = cache[path] == nil && pending.insert(path).inserted
        os_unfair_lock_unlock(&lock)
        guard go else { return }
        queue.async {
            let src = NSWorkspace.shared.icon(forFile: path)
            let px = 192
            var img = src
            if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                          isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
               let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = ctx
                ctx.imageInterpolation = .high
                src.draw(in: NSRect(x: 0, y: 0, width: px, height: px), from: .zero, operation: .copy, fraction: 1)
                NSGraphicsContext.restoreGraphicsState()
                rep.size = NSSize(width: 128, height: 128)
                img = NSImage(size: NSSize(width: 128, height: 128))
                img.addRepresentation(rep)
            }
            os_unfair_lock_lock(&lock)
            if cache.count >= 96, let first = cache.keys.first { cache[first] = nil }
            cache[path] = img
            pending.remove(path)
            os_unfair_lock_unlock(&lock)
        }
    }
}

enum Thumbs {
    private static var cache: [CGWindowID: NSImage] = [:]
    private static var requested = Set<CGWindowID>()
    private static var style: PreviewStyle?
    private static var width: CGFloat = 0
    private static var busy = false
    private static var pending: (() -> Void)?
    private static var generation = 0
    private static let blurWork = DispatchQueue(label: "zwei.switcher.thumbnails", qos: .userInitiated)
    private static let context = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])

    static func clear() {
        generation += 1
        pending = nil
        cache.removeAll()
        requested.removeAll()
    }

    static func get(_ id: CGWindowID, style: PreviewStyle) -> NSImage? {
        self.style == style ? cache[id] : nil
    }

    static func visibleIDs(_ ids: some Sequence<CGWindowID>, selected: CGWindowID) -> Set<CGWindowID> {
        var result = Set<CGWindowID>()
        if selected != 0 { result.insert(selected) }
        for id in ids where id != 0 {
            result.insert(id)
            if result.count >= 24 { break }
        }
        return result
    }

    static func capture(_ ids: Set<CGWindowID>, width: CGFloat, style: PreviewStyle, arrived: @escaping (CGWindowID) -> Void) {
        guard style.needsScreenRecording else { clear(); return }
        if self.style != style || self.width != width {
            clear()
            self.style = style
            self.width = width
        }
        let missing = ids.subtracting(requested)
        if ids.count != requested.count || !missing.isEmpty {
            requested.formIntersection(ids)
            cache = cache.filter { ids.contains($0.key) }
        }
        guard !missing.isEmpty else { pending = nil; return }
        if busy {
            pending = { capture(ids, width: width, style: style, arrived: arrived) }
            return
        }
        busy = true
        requested = ids
        let current = generation
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) { content, _ in
            DispatchQueue.main.async {
                guard generation == current else { finishCapture(); return }
                let group = DispatchGroup()
                for w in content?.windows ?? [] where missing.contains(w.windowID) && requested.contains(w.windowID) && w.frame.width > 1 {
                    group.enter()
                    let f = SCContentFilter(desktopIndependentWindow: w)
                    let c = SCStreamConfiguration()
                    let scale = min(1, width / max(w.frame.width, w.frame.height, 1))
                    c.width = max(16, Int(w.frame.width * scale))
                    c.height = max(16, Int(w.frame.height * scale))
                    c.showsCursor = false
                    c.ignoreShadowsSingleWindow = true
                    SCScreenshotManager.captureImage(contentFilter: f, configuration: c) { img, _ in
                        func deliver(_ img: CGImage?) {
                            DispatchQueue.main.async {
                                defer { group.leave() }
                                let id = w.windowID
                                if generation == current, requested.contains(id), let img {
                                    cache[id] = NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))
                                    arrived(id)
                                }
                            }
                        }
                        if style == .blurred, let img {
                            blurWork.async { deliver(blur(img)) }
                        } else { deliver(img) }
                    }
                }
                group.notify(queue: .main) { finishCapture() }
            }
        }
    }

    static func blur(_ image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        let scale = min(1, 24 / max(input.extent.width, input.extent.height))
        let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let blurred = small.clampedToExtent().applyingGaussianBlur(sigma: 6)
        return context.createCGImage(blurred, from: small.extent.integral)
    }

    private static func finishCapture() {
        busy = false
        let next = pending
        pending = nil
        next?()
    }
}

enum Tabs {
    static let queue = DispatchQueue(label: "zwei.switcher.tabs", qos: .userInitiated)
    private static var asked = Set<String>()

    static func kind(_ id: String) -> String? {
        switch id {
        case "com.apple.Safari", "com.apple.SafariTechnologyPreview": return "safari"
        case "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "com.brave.Browser", "com.microsoft.edgemac",
             "com.vivaldi.Vivaldi", "org.chromium.Chromium", "com.operasoftware.Opera": return "chrome"
        case "company.thebrowser.Browser": return "arc"
        default: return nil
        }
    }

    static func allowed(_ id: String, ask: Bool) -> Bool {
        guard let d = NSAppleEventDescriptor(bundleIdentifier: id).aeDesc else { return false }
        let ok = AEDeterminePermissionToAutomateTarget(d, AEEventClass(typeWildCard), AEEventID(typeWildCard), false)
        if ok == noErr { return true }
        guard ask, ok == OSStatus(errAEEventWouldRequireUserConsent), !asked.contains(id) else { return false }
        asked.insert(id)
        return AEDeterminePermissionToAutomateTarget(d, AEEventClass(typeWildCard), AEEventID(typeWildCard), true) == noErr
    }

    static func list(_ id: String, ask: Bool) -> [(Int, Int, Bool, String, String)]? {
        guard let k = kind(id), allowed(id, ask: ask) else { return nil }
        let title = k == "safari" ? "name" : "title"
        let cur = k == "safari" ? "index of current tab of w" : k == "chrome" ? "active tab index of w" : "0"
        let script = """
        set d to character id 9
        set out to ""
        tell application id "\(id)"
          repeat with wi from 1 to count of windows
            try
              set w to window wi
              set ns to \(title) of every tab of w
              set c to 0
              try
                set c to \(cur)
              end try
              set wn to ""
              try
                set wn to name of w
              end try
              repeat with ti from 1 to count of ns
                set out to out & (wi as text) & d & (ti as text) & d & ((ti = c) as text) & d & wn & d & (item ti of ns) & linefeed
              end repeat
            end try
          end repeat
        end tell
        return out
        """
        guard let text = run(script) else { return nil }
        return text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
            guard f.count == 5, let w = Int(f[0]), let t = Int(f[1]) else { return nil }
            return (w, t, f[2] == "true", f[3], f[4])
        }
    }

    static func select(_ id: String, window w: Int, tab t: Int) -> Bool {
        guard let k = kind(id) else { return false }
        let body: String
        switch k {
        case "safari": body = "set current tab of window \(w) to tab \(t) of window \(w)\nset index of window \(w) to 1"
        case "chrome": body = "set active tab index of window \(w) to \(t)\nset index of window \(w) to 1"
        default: body = "tell tab \(t) of window \(w) to select"
        }
        return run("tell application id \"\(id)\"\n\(body)\nactivate\nend tell") != nil
    }

    private static func run(_ script: String) -> String? {
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let kill = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: kill)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        kill.cancel()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}

// MARK: view

private final class SwitchAXItem: NSAccessibilityElement {
    var pick: (() -> Bool)?

    override func accessibilityPerformPress() -> Bool { pick?() ?? false }
}

final class SwitcherView: NSView {
    var items: [SwitchItem] = []
    private var selected = 0
    var onPick: ((Int) -> Void)?
    var onMenu: ((Int) -> NSMenu?)?
    var onHover: ((Int) -> Void)?
    var onScroll: ((Int) -> Void)?
    var onFix: (() -> Void)?
    var onKey: ((NSEvent) -> Void)?
    var icon: ((SwitchItem, CGFloat) -> NSImage?)?
    var thumb: ((CGWindowID, PreviewStyle) -> NSImage?)?
    private(set) var columns = 1

    private var kind = "grid"
    private var size: CGFloat = 60
    private var thumbW: CGFloat = 200
    private var previewStyle: PreviewStyle = .clear
    private var titles = true
    private var query = ""
    private var searching = false
    private var hint: String?
    private var limit = NSSize(width: 1200, height: 800)
    private var rects: [NSRect] = []
    private var offset: CGFloat = 0
    private var viewport: CGFloat = 0
    private var armed = false
    private var lastMouse = NSPoint.zero

    private let pad: CGFloat = 12
    private var head: CGFloat { searching ? 50 : 0 }
    private var foot: CGFloat { hint == nil ? 0 : 34 }
    private var bodyRect: NSRect { NSRect(x: 0, y: head, width: bounds.width, height: bounds.height - head - foot) }
    private var rowH: CGFloat { 46 }
    private var cell: NSSize {
        let height = kind == "previews" ? thumbW * 0.625 + 20 + (titles ? 22 : 0) : size + 22 + (titles ? 18 : 0)
        return NSSize(width: cellWidth(layout: kind, size: size, thumb: thumbW), height: height)
    }

    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityLabel() -> String? { "App switcher" }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityChildren() -> [Any]? {
        let clip = bodyRect
        return items.indices.compactMap { i -> SwitchAXItem? in
            guard rects.indices.contains(i) else { return nil }
            let rect = frame(i).intersection(clip)
            guard !rect.isEmpty else { return nil }
            let item = items[i]
            let element = SwitchAXItem()
            element.setAccessibilityRole(.button)
            let title = item.title(for: previewStyle)
            let subtitle = item.subtitle(for: previewStyle)
            element.setAccessibilityLabel(subtitle.isEmpty ? title : title + ", " + subtitle)
            if let window { element.setAccessibilityFrame(window.convertToScreen(convert(rect, to: nil))) }
            element.setAccessibilityParent(self)
            element.setAccessibilitySelected(i == selected)
            element.pick = { [weak self] in
                guard let self, let current = self.items.firstIndex(where: { $0.key == item.key }) else { return false }
                self.onPick?(current)
                return true
            }
            return element
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func configure(layout: String, size: CGFloat, thumb: CGFloat, previewStyle: PreviewStyle, titles: Bool, query: String, searching: Bool, hint: String?, max: NSSize) {
        kind = layout
        self.size = size
        thumbW = thumb
        self.previewStyle = previewStyle
        self.titles = titles
        self.query = query
        self.searching = searching
        self.hint = hint
        limit = max
    }

    func fitsSingleRow(_ count: Int, layout: String, size: CGFloat, thumb: CGFloat, width: CGFloat) -> Bool {
        CGFloat(count) * cellWidth(layout: layout, size: size, thumb: thumb) + pad * 2 <= width
    }

    private func cellWidth(layout: String, size: CGFloat, thumb: CGFloat) -> CGFloat {
        layout == "previews" ? thumb + 20 : size + 22
    }

    func measure() -> NSSize {
        rects = []
        let n = items.count
        var w: CGFloat, body: CGFloat
        if kind == "list" {
            w = min(560, limit.width)
            let rows = max(1, min(n, Int((limit.height - head - foot - pad * 2) / rowH), 12))
            for i in 0..<n { rects.append(NSRect(x: pad, y: CGFloat(i) * rowH, width: w - pad * 2, height: rowH)) }
            body = CGFloat(rows) * rowH
            columns = 1
        } else {
            let c = cell
            columns = max(1, min(max(n, 1), Int((limit.width - pad * 2) / c.width)))
            let rows = Int(ceil(Double(max(n, 1)) / Double(columns)))
            let vis = max(1, min(rows, Int((limit.height - head - foot - pad * 2) / c.height)))
            w = pad * 2 + CGFloat(columns) * c.width
            for i in 0..<n {
                rects.append(NSRect(x: pad + CGFloat(i % columns) * c.width, y: CGFloat(i / columns) * c.height, width: c.width, height: c.height))
            }
            body = CGFloat(vis) * c.height
        }
        if n == 0 { body = 44 }
        if searching || hint != nil {
            let want = max(w, min(searching ? 560 : 420, limit.width))
            if kind != "list" { rects = rects.map { $0.offsetBy(dx: (want - w) / 2, dy: 0) } }
            w = want
        }
        viewport = body
        return NSSize(width: ceil(w), height: ceil(head + foot + pad * 2 + body))
    }

    func select(_ i: Int, reveal: Bool = true) -> Bool {
        let old = selected
        selected = i
        guard rects.indices.contains(i), items.indices.contains(i) else {
            setAccessibilityValue("")
            needsDisplay = true
            return false
        }
        setAccessibilityValue(items[i].title(for: previewStyle))
        let previousOffset = offset
        let r = rects[i]
        if reveal {
            if r.minY < offset { offset = r.minY } else if r.maxY > offset + viewport { offset = r.maxY - viewport }
            offset = max(0, offset)
        }
        let scrolled = offset != previousOffset
        if scrolled {
            setNeedsDisplay(bodyRect)
        } else if old != i {
            if rects.indices.contains(old) { invalidateCell(old) }
            invalidateCell(i)
        }
        return scrolled
    }

    func previewIDs() -> Set<CGWindowID> {
        let visible = rects.indices.lazy.filter { self.frame($0).intersects(self.bodyRect) }.map { self.items[$0].previewID }
        let focused = items.indices.contains(selected) ? items[selected].previewID : 0
        return Thumbs.visibleIDs(visible, selected: focused)
    }

    func previewArrived(_ id: CGWindowID) {
        guard kind == "previews" else { return }
        for i in rects.indices where items.indices.contains(i) && items[i].previewID == id {
            invalidateCell(i)
        }
    }

    private func invalidateCell(_ i: Int) {
        let dirty = frame(i).intersection(bodyRect)
        if !dirty.isEmpty { setNeedsDisplay(dirty) }
    }

    func armHover() {
        armed = false
        lastMouse = NSEvent.mouseLocation
        window?.makeFirstResponder(self)
    }

    private func frame(_ i: Int) -> NSRect { rects[i].offsetBy(dx: 0, dy: head + pad - offset) }

    private var accentSel: Bool { Theme.current.selection == "accent" }

    private func text(_ s: String, _ r: NSRect, _ font: NSFont, _ color: NSColor, center: Bool = false) {
        let para = NSMutableParagraphStyle()
        para.alignment = center ? .center : .left
        para.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: para])
            .draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func badge(_ s: String, at p: NSPoint, right: Bool = false) {
        guard !s.isEmpty else { return }
        let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let w = max(18, (s as NSString).size(withAttributes: [.font: font]).width + 10)
        let r = NSRect(x: right ? p.x - w : p.x - w / 2, y: p.y, width: w, height: 18)
        NSColor.systemRed.setFill()
        NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9).fill()
        text(s, r.insetBy(dx: 0, dy: 2), font, .white, center: true)
    }

    private func highlight(_ r: NSRect) {
        let radius = Theme.clampedRadius(Theme.current.selectionRadius, for: r.size)
        let t = Theme.current
        let path = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        switch t.selection {
        case "accent":
            Theme.accentPair(t.custom).0.setFill()
            path.fill()
        case "outline":
            t.accent.setStroke()
            path.lineWidth = 2
            path.stroke()
        default:
            NSColor.labelColor.withAlphaComponent(0.11).setFill()
            path.fill()
        }
    }

    override func draw(_ dirty: NSRect) {
        let t = Theme.current
        if searching, dirty.minY <= head {
            let r = NSRect(x: pad + 6, y: 12, width: bounds.width - pad * 2 - 12, height: 24)
            if let g = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .medium)) {
                Icons.draw(g, in: NSRect(x: r.minX, y: r.minY + 3, width: 17, height: 17), tint: .secondaryLabelColor, alpha: 1)
            }
            let font = t.font(16, .regular)
            let tr = NSRect(x: r.minX + 26, y: r.minY + 2, width: r.width - 26, height: 22)
            if query.isEmpty {
                text("Search windows and apps", tr, font, .tertiaryLabelColor)
            } else {
                text(query, tr, font, .labelColor)
            }
            let w = query.isEmpty ? 0 : (query as NSString).size(withAttributes: [.font: font]).width
            t.accent.setFill()
            NSRect(x: min(tr.maxX, tr.minX + w + 1), y: tr.minY + 1, width: 2, height: 19).fill()
            NSColor.separatorColor.setFill()
            NSRect(x: pad, y: head - 1, width: bounds.width - 2 * pad, height: 1).fill()
        }
        let clip = bodyRect.intersection(dirty)
        if !clip.isEmpty {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: clip).addClip()
            if items.isEmpty {
                text(searching ? "No matches" : "No windows", NSRect(x: pad, y: head + pad + 12, width: bounds.width - pad * 2, height: 20),
                     t.font(13, .medium), .secondaryLabelColor, center: true)
            }
            for i in items.indices {
                let r = frame(i)
                guard r.intersects(clip), needsToDraw(r) else { continue }
                switch kind {
                case "list": drawRow(i, r)
                case "previews": drawPreview(i, r)
                default: drawCell(i, r)
                }
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        if let hint, dirty.maxY >= bounds.height - foot {
            let y = bounds.height - foot
            NSColor.separatorColor.setFill()
            NSRect(x: 0, y: y, width: bounds.width, height: 1).fill()
            let font = t.font(12, .regular)
            text(hint, NSRect(x: pad + 6, y: y + 9, width: bounds.width - 150, height: 16), font, .secondaryLabelColor)
            text("Allow…", NSRect(x: bounds.width - pad - 90, y: y + 9, width: 84, height: 16), t.font(12, .semibold), t.accent)
        }
    }

    private func drawIcon(_ it: SwitchItem, _ r: NSRect) {
        let img = icon?(it, r.width) ?? NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
        img?.draw(in: r, from: .zero, operation: .sourceOver, fraction: it.dim ? 0.5 : 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }

    private func drawCell(_ i: Int, _ r: NSRect) {
        let it = items[i]
        let sel = i == selected
        if sel { highlight(r.insetBy(dx: 3, dy: 3)) }
        let ir = NSRect(x: r.midX - size / 2, y: r.minY + 11, width: size, height: size)
        drawIcon(it, ir)
        if it.kind == .window || it.kind == .tab, let g = NSImage(systemSymbolName: it.kind == .tab ? "square.on.square" : "macwindow", accessibilityDescription: nil) {
            let s: CGFloat = max(16, size * 0.26)
            let br = NSRect(x: ir.maxX - s + 2, y: ir.maxY - s + 2, width: s, height: s)
            NSColor.windowBackgroundColor.withAlphaComponent(0.9).setFill()
            NSBezierPath(roundedRect: br, xRadius: s * 0.28, yRadius: s * 0.28).fill()
            Icons.draw(g, in: br.insetBy(dx: s * 0.18, dy: s * 0.18), tint: .secondaryLabelColor, alpha: 1)
        }
        badge(it.badge, at: NSPoint(x: ir.maxX - 4, y: ir.minY - 4))
        if it.pinned { pinDot(NSPoint(x: ir.minX + 4, y: ir.minY + 2), selected: sel) }
        if titles {
            let color: NSColor = sel && accentSel ? Theme.current.onAccent : (it.dim ? .secondaryLabelColor : .labelColor)
            text(it.title(for: previewStyle), NSRect(x: r.minX + 6, y: ir.maxY + 6, width: r.width - 12, height: 16), Theme.current.font(11, sel ? .semibold : .medium), color, center: true)
        }
    }

    private func pinDot(_ p: NSPoint, selected: Bool) {
        let t = Theme.current
        (selected && accentSel ? t.onAccent : t.accent).setFill()
        NSBezierPath(ovalIn: NSRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)).fill()
    }

    private func drawPreview(_ i: Int, _ r: NSRect) {
        let it = items[i]
        let sel = i == selected
        if sel { highlight(r.insetBy(dx: 3, dy: 3)) }
        let box = NSRect(x: r.minX + 10, y: r.minY + 10, width: thumbW, height: thumbW * 0.625)
        let img = previewStyle == .glass || it.previewID == 0 ? nil : thumb?(it.previewID, previewStyle)
        let glass = img == nil || previewStyle == .blurred
        let tile = NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10)
        if glass {
            let bg: NSColor = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? .controlBackgroundColor : .labelColor.withAlphaComponent(0.06)
            bg.setFill()
            tile.fill()
        }
        if let img {
            let iw = img.size.width, ih = img.size.height
            let s = min(box.width / iw, box.height / ih)
            let tr = NSRect(x: box.midX - iw * s / 2, y: box.midY - ih * s / 2, width: iw * s, height: ih * s)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: tr, xRadius: 8, yRadius: 8).addClip()
            img.draw(in: tr, from: .zero, operation: .sourceOver, fraction: glass ? (it.dim ? 0.25 : 0.5) : (it.dim ? 0.55 : 1),
                     respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            NSGraphicsContext.restoreGraphicsState()
            if !glass {
                let s: CGFloat = 30
                drawIcon(it, NSRect(x: tr.minX + 6, y: tr.maxY - s - 6, width: s, height: s))
            }
        }
        if glass {
            NSColor.separatorColor.setStroke()
            tile.stroke()
            let s = min(box.height * 0.6, size)
            drawIcon(it, NSRect(x: box.midX - s / 2, y: box.midY - s / 2, width: s, height: s))
        }
        badge(it.badge, at: NSPoint(x: box.maxX - 2, y: box.minY - 4), right: true)
        if it.pinned { pinDot(NSPoint(x: box.minX + 6, y: box.minY + 6), selected: sel) }
        if titles {
            let color: NSColor = sel && accentSel ? Theme.current.onAccent : (it.dim ? .secondaryLabelColor : .labelColor)
            text(it.title(for: previewStyle), NSRect(x: r.minX + 10, y: box.maxY + 6, width: thumbW, height: 16), Theme.current.font(12, sel ? .semibold : .medium), color, center: true)
        }
    }

    private func drawRow(_ i: Int, _ r: NSRect) {
        let it = items[i]
        let sel = i == selected
        if sel { highlight(r.insetBy(dx: 0, dy: 2)) }
        let x = r.minX + 10 + CGFloat(it.depth) * 22
        let s: CGFloat = it.depth > 0 ? 22 : 28
        drawIcon(it, NSRect(x: x, y: r.midY - s / 2, width: s, height: s))
        let ink = Theme.current.onAccent
        let fg: NSColor = sel && accentSel ? ink : (it.dim ? .secondaryLabelColor : .labelColor)
        let dimc: NSColor = sel && accentSel ? ink.withAlphaComponent(ink.alphaComponent * 0.75) : .secondaryLabelColor
        var right = r.maxX - 10
        if !it.badge.isEmpty {
            badge(it.badge, at: NSPoint(x: right, y: r.midY - 9), right: true)
            right -= 44
        }
        if i < 9 && !searching {
            text("\(i + 1)", NSRect(x: right - 18, y: r.midY - 8, width: 18, height: 16), Theme.current.font(11, .medium),
                 sel && accentSel ? dimc : .tertiaryLabelColor, center: true)
            right -= 24
        }
        let tx = x + s + 10
        let title = it.title(for: previewStyle)
        let sub = it.subtitle(for: previewStyle)
        let tw = right - tx
        if sub.isEmpty || !titles {
            text(title, NSRect(x: tx, y: r.midY - 9, width: tw, height: 18), Theme.current.font(13, .medium), fg)
        } else {
            text(title, NSRect(x: tx, y: r.minY + 6, width: tw, height: 18), Theme.current.font(13, .medium), fg)
            text(sub, NSRect(x: tx, y: r.minY + 24, width: tw, height: 15), Theme.current.font(11, .regular), dimc)
        }
        if it.pinned { pinDot(NSPoint(x: r.minX + 5, y: r.midY), selected: sel) }
    }

    private func hit(_ e: NSEvent) -> Int? {
        let p = convert(e.locationInWindow, from: nil)
        guard p.y >= head, p.y <= bounds.height - foot else { return nil }
        return items.indices.first { frame($0).contains(p) }
    }

    override func mouseMoved(with e: NSEvent) {
        let m = NSEvent.mouseLocation
        if !armed {
            if hypot(m.x - lastMouse.x, m.y - lastMouse.y) < 3 { return }
            armed = true
        }
        if let i = hit(e), i != selected {
            _ = select(i, reveal: false)
            onHover?(i)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let i = hit(event) else { return nil }
        return onMenu?(i)
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if hint != nil, p.y > bounds.height - foot {
            onFix?()
            return
        }
        if let i = hit(e) { onPick?(i) }
    }

    private var wheel: CGFloat = 0

    override func scrollWheel(with e: NSEvent) {
        wheel += e.scrollingDeltaY + e.scrollingDeltaX
        let unit: CGFloat = e.hasPreciseScrollingDeltas ? 24 : 1
        while abs(wheel) >= unit {
            onScroll?(wheel > 0 ? -1 : 1)
            wheel -= wheel > 0 ? unit : -unit
        }
    }

    override func keyDown(with e: NSEvent) { onKey?(e) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }
}
