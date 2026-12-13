import AppKit
import ApplicationServices
import CoreAudio
import UniformTypeIdentifiers
import UserNotifications

extension Host {
    static func quicklook(_ path: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
        p.arguments = ["-p", (path as NSString).expandingTildeInPath]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    static func emit(_ name: String, _ data: Any? = nil) {
        var args: [String: Any] = ["name": name]
        if let data { args["data"] = data }
        Core.call("event", args)
    }

    static func reply(_ args: [String: Any], _ value: Any?) {
        guard let id = args["_reply"] as? NSNumber else { return }
        Core.call("host.reply", ["id": id, "value": value ?? NSNull()])
    }

    /// Runs `work` on `q` and replies on the main thread when Lua called with `host_async`; inline otherwise.
    static func off(_ a: [String: Any], _ q: DispatchQueue = AX.q, _ work: @escaping () -> Any?) -> Any? {
        guard a["_reply"] != nil else { return work() }
        q.async {
            let r = work()
            DispatchQueue.main.async { reply(a, r) }
        }
        return nil
    }

    static func install() {
        installUI()
        installApps()
        installWindows()
        installInput()
        installSystem()
        installFiles()
        installFileOps()
        installNL()
        PIM.install()
        Switcher.install()
        installLib()
    }

    // MARK: UI

    private static func installUI() {
        on("ui.secret") { a in SecretPrompt.show(a); return nil }
        on("ui.secret.cancel") { a in SecretPrompt.cancel(a.int("id")); return nil }
        on("ui.show") { a in
            Launcher.shared.show(query: a["query"] as? String, keep: a.bool("keep"))
            return nil
        }
        on("ui.hide") { _ in Launcher.shared.hide(); return nil }
        on("ui.visible") { _ in Launcher.shared.visible }
        on("ui.toggle") { _ in Launcher.shared.toggle(); return nil }
        on("ui.query") { a in
            Launcher.shared.header.field.stringValue = a.str("text")
            Launcher.shared.scheduleRefresh(view: false)
            return nil
        }
        on("ui.refresh") { a in
            Launcher.shared.scheduleRefresh(view: a.bool("view"))
            return nil
        }
        on("ui.redraw") { a in
            Redraw.request(menu: a["menu"] as? String, tree: a.bool("tree"))
            return nil
        }
        later("ui.toast") { a in Toast.show(a.str("text"), icon: a.str("icon"), kind: a.str("kind"), secs: a.num("secs", 0)) }
        later("ui.largetype") { a in LargeType.show(a.str("text")) }
        on("text.measure") { a in
            let font = UI.textStyle(a.str("style"), size: CGFloat(a.num("size", 0)), weight: a.str("weight"), design: a.str("design")).font
            let s = NSAttributedString(string: a.str("text"), attributes: [.font: font])
            let w = a.num("w", 0)
            let r = s.boundingRect(with: CGSize(width: w > 0 ? w : 10_000, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading])
            return ["w": ceil(r.width), "h": ceil(r.height)]
        }
        later("settings.open") { a in Settings.shared.show(page: a["page"] as? String) }
        later("flows.open") { a in FlowEditor.open(a["path"] as? String) }
        later("flows.source") { a in PluginSourceEditor.open(path: a.str("path"), root: a.str("root")) }
        on("flow.trace") { a in
            FlowEditor.trace(a)
            return nil
        }
        on("menu.add") { a in MenuBar.shared.add(a); return nil }
        on("menu.set") { a in MenuBar.shared.set(a); return nil }
        on("menu.remove") { a in MenuBar.shared.remove(a.str("id")); return nil }
        on("bar") { a in MenuBar.shared.op(a) }
        on("reset") { _ in
            SecretPrompt.reset()
            Hotkeys.reset()
            MenuBar.shared.reset()
            Observers.reset()
            Events.reset()
            Watchers.reset()
            return nil
        }
        later("config.changed") { a in AppDelegate.shared?.configChanged(a.str("key")) }
        on("core.call") { a in Core.call(a.str("method"), a.dict("args")) }
        on("app.bundle") { _ in Bundle.main.bundleIdentifier == nil ? nil : Bundle.main.bundlePath }
        later("app.terminate") { _ in NSApp.terminate(nil) }
        on("login.unregister") { _ in (try? AppDelegate.login(false)) != nil }
        on("status") { _ in
            let shortcut = LauncherShortcut.shared.status
            let capture = Switcher.shared.capture
            return ["accessibility": capture.trusted ? "granted" : "missing",
             "launcher_shortcut": shortcut.active ?? "", "requested_shortcut": shortcut.requested,
             "macos": ProcessInfo.processInfo.operatingSystemVersionString,
             "memory_mb": Double(Self.residentMemory()) / 1_048_576].merging(capture.diagnostics) { _, new in new }
        }
        on("observe") { a in
            Observers.start(a.str("name"))
            return nil
        }
        on("edit") { a in
            let path = a.str("path")
            let line = a.int("line", 0)
            let at = "\(path):\(max(line, 1))"
            for (cli, args) in [("zed", [at]), ("code", ["-g", at])] {
                if let bin = which(cli) {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: bin)
                    p.arguments = args
                    if (try? p.run()) != nil { return true }
                }
            }
            NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                    configuration: NSWorkspace.OpenConfiguration())
            return true
        }
        on("quicklook") { a in
            quicklook(a.str("path"))
            return nil
        }
    }

    /// A command on PATH or in the usual install folders, which a GUI app's PATH leaves out.
    static func which(_ name: String) -> String? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        return (path.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin"])
            .map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func residentMemory() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? info.resident_size : 0
    }

    // MARK: apps

    static func describe(_ app: NSRunningApplication) -> [String: Any] {
        var d: [String: Any] = ["pid": Int(app.processIdentifier), "name": app.localizedName ?? "",
                                "active": app.isActive, "hidden": app.isHidden, "regular": app.activationPolicy == .regular]
        if let id = app.bundleIdentifier { d["id"] = id }
        if let p = app.bundleURL?.path { d["path"] = p }
        if let launched = app.launchDate { d["_started"] = launched.timeIntervalSince1970 }
        return d
    }

    static func appURL(_ target: String) -> URL? {
        let t = (target as NSString).expandingTildeInPath
        if t.hasPrefix("/") { return URL(fileURLWithPath: t) }
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: target) { return u }
        for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                    NSHomeDirectory() + "/Applications", "/System/Library/CoreServices"] {
            let p = "\(dir)/\(target).app"
            if FileManager.default.fileExists(atPath: p) { return URL(fileURLWithPath: p) }
        }
        return nil
    }

    static func running(_ a: [String: Any]) -> NSRunningApplication? {
        let id = a.str("id")
        let path = ((a["bundle_path"] as? String ?? a.str("path")) as NSString).expandingTildeInPath
        let expectedURL = path.isEmpty ? nil : URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let started = (a["_started"] as? NSNumber)?.doubleValue
        func matches(_ app: NSRunningApplication) -> Bool {
            !app.isTerminated
                && (id.isEmpty || app.bundleIdentifier == id)
                && (expectedURL == nil || app.bundleURL?.resolvingSymlinksInPath() == expectedURL)
                && (started == nil || abs((app.launchDate?.timeIntervalSince1970 ?? 0) - started!) < 0.001)
        }
        if let number = a["pid"] as? NSNumber {
            guard let pid = pid_t(exactly: number.int64Value), pid > 0,
                  let app = NSRunningApplication(processIdentifier: pid), matches(app) else { return nil }
            return app
        }
        guard !id.isEmpty || expectedURL != nil else { return nil }
        return NSWorkspace.shared.runningApplications.first(where: matches)
    }

    private static func installApps() {
        on("app.running") { _ in
            NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(describe)
        }
        on("app.running.one") { a in running(a).map { Int($0.processIdentifier) } }
        on("app.front") { _ in NSWorkspace.shared.frontmostApplication.map(describe) }
        on("app.path") { a in NSWorkspace.shared.urlForApplication(withBundleIdentifier: a.str("id"))?.path }
        on("app.open") { a in
            let target = a.str("target")
            let files = (a["files"] as? [String] ?? []).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            guard let url = appURL(target) else {
                reply(a, ["error": "No app named \(target)"])
                return nil
            }
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = !a.bool("hide")
            cfg.createsNewApplicationInstance = a.bool("new")
            if let args = a["args"] as? [String] { cfg.arguments = args }
            let done: (NSRunningApplication?, Error?) -> Void = { app, err in
                DispatchQueue.main.async { reply(a, app.map(describe) ?? ["error": err?.localizedDescription ?? "Could not open"]) }
            }
            if files.isEmpty {
                NSWorkspace.shared.openApplication(at: url, configuration: cfg, completionHandler: done)
            } else {
                NSWorkspace.shared.open(files, withApplicationAt: url, configuration: cfg, completionHandler: done)
            }
            return nil
        }
        on("app.quit") { a in
            guard let app = running(a) else { return false }
            return a.bool("arg") ? app.forceTerminate() : app.terminate()
        }
        on("app.hide") { a in running(a)?.hide() ?? false }
        on("app.show") { a in running(a)?.unhide() ?? false }
        on("app.focus") { a in running(a)?.activate(from: NSRunningApplication.current, options: [.activateAllWindows]) ?? false }
        on("app.menu") { a in
            guard let pid = running(a)?.processIdentifier else { reply(a, []); return [] }
            let sync = a["_reply"] == nil
            var now: [[String: Any]]?, later = false
            MenuCache.get(pid) { items in
                if !sync { reply(a, items) } else if later { Launcher.shared.scheduleRefresh(view: false) } else { now = items }
            }
            later = true
            return sync ? now ?? [] : nil
        }
        on("app.click") { a in
            let pid = running(a)?.processIdentifier, path = a["path"] as? [String]
            return off(a) { pid.flatMap { pid in path.map { AX.press(pid: pid, path: $0) } } ?? false }
        }
        on("open") { a in
            let target = (a.str("target") as NSString).expandingTildeInPath
            let url: URL
            if target.hasPrefix("/") {
                url = URL(fileURLWithPath: target)
            } else if let u = URL(string: target), u.scheme != nil {
                url = u
            } else if let app = appURL(target) {
                url = app
            } else {
                return false
            }
            if a.bool("reveal") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
                return true
            }
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = !a.bool("background")
            if let with = a["with"] as? String, !with.isEmpty, let app = appURL(with) {
                NSWorkspace.shared.open([url], withApplicationAt: app, configuration: cfg)
            } else {
                NSWorkspace.shared.open(url, configuration: cfg)
            }
            return true
        }
        on("selection") { a in
            let front = NSWorkspace.shared.frontmostApplication
            if front?.bundleIdentifier == "com.apple.finder" {
                let script = "tell application \"Finder\" to set s to selection as alias list\nset out to \"\"\nrepeat with f in s\nset out to out & POSIX path of f & linefeed\nend repeat\nreturn out"
                let lane = OSA.lane(script)
                lane.q.async {
                    let out = (try? OSA.run(script, js: false, args: [], lane: lane)) ?? ""
                    let files = out.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
                    DispatchQueue.main.async { reply(a, files.isEmpty ? nil : ["files": files]) }
                }
                return nil
            }
            AX.q.async {
                let text = AX.selectedText()
                DispatchQueue.main.async { reply(a, text.map { ["text": $0] }) }
            }
            return nil
        }
    }

    // MARK: windows

    private static func installWindows() {
        on("win.list") { a in off(a) {
            AX.windows(pid: (a["pid"] as? NSNumber).map { pid_t($0.intValue) }, layout: a.bool("layout"))
        } }
        on("win.front") { a in off(a) { AX.frontWindow() } }
        on("win.focus") { a in off(a) { AX.focus(a) } }
        on("win.close") { a in off(a) { AX.withWindow(a) { w, _ in
            guard let b = AX.element(AX.attr(w, kAXCloseButtonAttribute)) else { return false }
            return AXUIElementPerformAction(b, kAXPressAction as CFString) == .success
        } } }
        on("win.minimize") { a in off(a) { AX.withWindow(a) { w, _ in
            AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, (a.bool("on", true) ? kCFBooleanTrue : kCFBooleanFalse)) == .success
        } } }
        on("win.fullscreen") { a in off(a) { AX.withWindow(a) { w, _ in
            AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, (a.bool("on", true) ? kCFBooleanTrue : kCFBooleanFalse)) == .success
        } } }
        on("win.move") { a in
            let screens = AX.screens()
            let animate = a["_reply"] != nil && a.bool("animate") && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            return off(a) { AX.withWindow(a) { w, _ in AX.move(w, a, screens, animate: animate) } }
        }
        on("screen.list") { _ in
            let main = NSScreen.screens.first?.frame.height ?? 0
            return NSScreen.screens.map { s -> [String: Any] in
                func flip(_ r: NSRect) -> [String: Any] { ["x": r.minX, "y": main - r.maxY, "w": r.width, "h": r.height] }
                var info: [String: Any] = ["name": s.localizedName, "frame": flip(s.frame), "visible": flip(s.visibleFrame),
                                           "scale": s.backingScaleFactor]
                if let number = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                    let display = number.uint32Value
                    info["builtin"] = CGDisplayIsBuiltin(display) != 0
                    if let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() {
                        info["id"] = CFUUIDCreateString(nil, uuid) as String
                    }
                }
                return info
            }
        }
    }

    // MARK: input

    static func post(_ code: Int, _ flags: CGEventFlags) {
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(code), keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
    }

    static func flags(_ mods: [String]) -> CGEventFlags {
        var f: CGEventFlags = []
        for m in mods {
            switch m {
            case "cmd": f.insert(.maskCommand)
            case "alt": f.insert(.maskAlternate)
            case "ctrl": f.insert(.maskControl)
            case "shift": f.insert(.maskShift)
            default: break
            }
        }
        return f
    }

    static func tap(_ chord: String) -> Bool {
        let (mods, key) = Keys.split(chord)
        guard let code = Keys.code(key) else { return false }
        post(code, flags(mods))
        return true
    }

    private static func installInput() {
        ClipboardExpiry.install()
        on("key.bind") { a in Hotkeys.bind(a.str("id"), a.str("chord")) }
        on("key.unbind") { a in Hotkeys.unbind(a.str("id")); return nil }
        on("key.tap") { a in tap(a.str("chord")) }
        on("key.type") { a in
            let text = Array(a.str("text").utf16)
            let src = CGEventSource(stateID: .combinedSessionState)
            for chunk in stride(from: 0, to: text.count, by: 20) {
                let part = Array(text[chunk..<min(chunk + 20, text.count)])
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
                    e?.keyboardSetUnicodeString(stringLength: part.count, unicodeString: part)
                    e?.post(tap: .cghidEventTap)
                }
            }
            return true
        }
        on("key.mods") { _ in
            let m = NSEvent.modifierFlags
            return ["cmd": m.contains(.command), "alt": m.contains(.option), "ctrl": m.contains(.control), "shift": m.contains(.shift), "fn": m.contains(.function)]
        }
        on("mouse.pos") { _ in
            let p = CGEvent(source: nil)?.location ?? .zero
            return ["x": p.x, "y": p.y]
        }
        on("mouse.move") { a in
            CGWarpMouseCursorPosition(CGPoint(x: a.num("x"), y: a.num("y")))
            return true
        }
        on("mouse.click") { a in
            let p = a["x"] == nil ? (CGEvent(source: nil)?.location ?? .zero) : CGPoint(x: a.num("x"), y: a.num("y"))
            let right = a.int("button", 1) == 2
            for n in 1...max(1, a.int("clicks", 1)) {
                for down in [true, false] {
                    let type: CGEventType = right ? (down ? .rightMouseDown : .rightMouseUp) : (down ? .leftMouseDown : .leftMouseUp)
                    let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: right ? .right : .left)
                    e?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                    e?.post(tap: .cghidEventTap)
                }
            }
            return true
        }
        on("mouse.scroll") { a in
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(max(-1e4, min(1e4, a.num("dy")))), wheel2: Int32(max(-1e4, min(1e4, a.num("dx")))), wheel3: 0)?
                .post(tap: .cghidEventTap)
            return true
        }
        on("clip.get") { a in
            let pb = NSPasteboard.general
            switch a.str("kind") {
            case "files":
                return (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.map(\.path)
            case "url": return pb.string(forType: .URL) ?? pb.string(forType: .string).flatMap { URL(string: $0)?.scheme != nil ? $0 : nil }
            case "html": return pb.string(forType: .html)
            case "image":
                guard let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return nil }
                let path = NSTemporaryDirectory() + "zwei-clip-\(pb.changeCount).png"
                return (try? png.write(to: URL(fileURLWithPath: path), options: .atomic)).map { path }
            default: return pb.string(forType: .string)
            }
        }
        on("clip.set") { a in setClip(a) }
        on("clip.types") { _ in NSPasteboard.general.types?.map(\.rawValue) ?? [] }
        on("clip.count") { _ in NSPasteboard.general.changeCount }
        on("clip.paste") { a in
            if a["text"] != nil || a["files"] != nil || a["image"] != nil {
                guard setClip(a) else { return false }
            }
            let change = NSPasteboard.general.changeCount
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                guard NSPasteboard.general.changeCount == change else { return }
                post(Keys.code("v") ?? 9, .maskCommand)
            }
            return true
        }
        on("notify") { a in
            Notifier.post(id: a.str("id"), title: a.str("title"), subtitle: a.str("subtitle"), body: a.str("body"), sound: a.str("sound"),
                          actions: a["actions"] as? [String] ?? [])
            return a.str("id")
        }
        on("notify.clear") { a in
            guard let c = Notifier.center else { return nil }
            if let id = a["id"] as? String { c.removeDeliveredNotifications(withIdentifiers: [id]) } else { c.removeAllDeliveredNotifications() }
            return nil
        }
    }

    static func setClip(_ a: [String: Any]) -> Bool {
        func item(_ value: String, _ type: NSPasteboard.PasteboardType) -> NSPasteboardItem {
            let item = NSPasteboardItem()
            item.setString(value, forType: type)
            return item
        }
        let items: [NSPasteboardItem]
        if let files = a["files"] as? [String] {
            guard !files.isEmpty else { return false }
            items = files.map { item(url($0).absoluteString, .fileURL) }
        } else if let path = a["image"] as? String {
            guard let data = NSImage(contentsOf: url(path))?.tiffRepresentation else { return false }
            let image = NSPasteboardItem()
            guard image.setData(data, forType: .tiff) else { return false }
            items = [image]
        } else {
            items = [item(a.str("text"), .string)]
        }
        let concealed = a.bool("concealed")
        let seconds = a.num("clear")
        let onQuit = concealed && (a["clear"] == nil || seconds != 0)
        let token = ClipboardExpiry.tag(items[0], seconds: seconds, onQuit: onQuit)
        for item in items {
            if a.bool("transient") { item.setString("", forType: .init("org.nspasteboard.TransientType")) }
            if concealed { item.setString("", forType: .init("org.nspasteboard.ConcealedType")) }
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        let ok = pb.writeObjects(items)
        Observers.lastChange = pb.changeCount
        ClipboardExpiry.track(pb.changeCount, token: ok ? token : nil, seconds: seconds, onQuit: onQuit)
        return ok
    }

    // MARK: system

    private static func installSystem() {
        on("os.version") { _ in
            let v = ProcessInfo.processInfo.operatingSystemVersion
            return "\(v.majorVersion).\(v.minorVersion)"
        }
        on("perm") { a in
            switch a.str("name").split(separator: ":").first.map(String.init) ?? "" {
            case "accessibility": return AXIsProcessTrusted() ? "granted" : "denied"
            case "screen": return CGPreflightScreenCaptureAccess() ? "granted" : "denied"
            case "notifications": return Notifier.authorized ? "granted" : "unknown"
            case "disk":
                return FileManager.default.isReadableFile(atPath: NSHomeDirectory() + "/Library/Safari/Bookmarks.plist") ? "granted" : "denied"
            case let n: return libPerm(n)
            }
        }
        on("perm.ask") { a in
            let name = a.str("name")
            if name == "accessibility" {
                AppPermissions.requestAccessibility()
                return nil
            } else if name == "screen" {
                if CGPreflightScreenCaptureAccess() { return nil }
                AppPermissions.requestScreenRecording()
                return nil
            } else if name == "notifications" {
                Notifier.request()
            } else if libAsk(name) {
                return nil
            }
            if let pane = a["pane"] as? String { AppPermissions.openPrivacyPane(pane) }
            return nil
        }
        on("sys.thermal") { _ in
            switch ProcessInfo.processInfo.thermalState {
            case .fair: return "fair"
            case .serious: return "serious"
            case .critical: return "critical"
            default: return "nominal"
            }
        }
        on("sys.lock") { _ in
            if let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
               let sym = dlsym(h, "SACLockScreenImmediate") {
                typealias Lock = @convention(c) () -> Int32
                _ = unsafeBitCast(sym, to: Lock.self)()
                return true
            }
            return false
        }
        on("sound.play") { a in
            let name = a.str("name")
            let s = Sounds.cached(name)
            s?.stop()
            s?.volume = Float(a.num("volume", 1))
            return s?.play() ?? false
        }
        on("media.key") { a in
            let keys: [String: Int32] = ["toggle": 16, "play": 16, "pause": 16, "next": 17, "prev": 18, "brightup": 2, "brightdown": 3]
            guard let k = keys[a.str("key")] else { return false }
            for down in [true, false] {
                let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
                let data1 = Int((k << 16) | ((down ? 0xa : 0xb) << 8))
                NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                   context: nil, subtype: 8, data1: data1, data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
            }
            return true
        }
        on("audio.devices") { a in AudioDevices.list(output: a.str("kind") != "input") }
        on("audio.device") { a in
            if let id = a["id"] as? NSNumber { return AudioDevices.setDefault(AudioDeviceID(id.uint32Value), output: a.str("kind") != "input") }
            return AudioDevices.list(output: a.str("kind") != "input").first { $0.bool("current") }
        }
    }

    // MARK: files

    private static func installFiles() {
        on("fs.trash") { a in
            do {
                try FileManager.default.trashItem(at: url(a.str("path")), resultingItemURL: nil)
                return true
            } catch {
                Log.warn("fs.trash: \(error.localizedDescription)")
                return false
            }
        }
        on("fs.kind") { a in UTType(filenameExtension: (a.str("path") as NSString).pathExtension)?.identifier ?? "public.data" }
        on("fs.watch") { a in Watchers.add(a) }
        on("fs.unwatch") { a in Watchers.remove(a.int("id")); return nil }
    }
}

private enum ClipboardExpiry {
    private static let type = NSPasteboard.PasteboardType("local.zwei.clip-expiry")
    private static var timer: Timer?
    private static var owner: (change: Int, token: String, onQuit: Bool)?
    private static var termination: NSObjectProtocol?

    static func install() {
        guard termination == nil else { return }
        termination = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { _ in
            if owner?.onQuit == true { expire() }
        }
    }

    static func tag(_ item: NSPasteboardItem, seconds: Double, onQuit: Bool) -> String? {
        guard isTimed(seconds) || onQuit else { return nil }
        let token = UUID().uuidString
        return item.setString(token, forType: type) ? token : nil
    }

    static func track(_ change: Int, token: String?, seconds: Double, onQuit: Bool) {
        timer?.invalidate()
        timer = nil
        owner = token.map { (change, $0, onQuit) }
        guard token != nil, isTimed(seconds) else { return }
        let t = Timer(timeInterval: seconds, repeats: false) { _ in expire() }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }

    private static func isTimed(_ seconds: Double) -> Bool { seconds.isFinite && seconds > 0 }

    private static func expire() {
        let pb = NSPasteboard.general
        if let owner, owner.change == pb.changeCount, pb.pasteboardItems?.first?.string(forType: type) == owner.token,
           owner.change == pb.changeCount {
            pb.clearContents()
            Observers.lastChange = pb.changeCount
        }
        timer?.invalidate()
        timer = nil
        owner = nil
    }
}

enum AX {
    static let q = DispatchQueue(label: "zwei.ax", qos: .userInitiated)
    typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    static let getWindow: GetWindow? = {
        guard let h = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let s = dlsym(h, "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(s, to: GetWindow.self)
    }()

    static func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    static func id(_ w: AXUIElement) -> CGWindowID? {
        var wid: CGWindowID = 0
        return getWindow?(w, &wid) == .success ? wid : nil
    }

    static func frame(_ w: AXUIElement) -> CGRect? {
        guard let p = value(attr(w, kAXPositionAttribute)), let s = value(attr(w, kAXSizeAttribute)) else { return nil }
        var pos = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p, .cgPoint, &pos)
        AXValueGetValue(s, .cgSize, &size)
        return CGRect(origin: pos, size: size)
    }

    static func app(_ pid: pid_t, timeout: Float = 0.3) -> AXUIElement {
        let e = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(e, timeout)
        return e
    }

    /// An attribute value that is an element, without a forced cast.
    static func element(_ v: AnyObject?) -> AXUIElement? {
        guard let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func value(_ v: AnyObject?) -> AXValue? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        return (v as! AXValue)
    }

    /// An app's windows, each bounded by the app's timeout so a hung app can't stall the caller.
    static func windows(of pid: pid_t, timeout: Float = 0.3) -> [AXUIElement] {
        let ws = (attr(app(pid, timeout: timeout), kAXWindowsAttribute) as? [AXUIElement]) ?? []
        ws.forEach { AXUIElementSetMessagingTimeout($0, timeout) }
        return ws
    }

    static func describe(_ w: AXUIElement, _ app: NSRunningApplication) -> [String: Any] {
        var d = Host.describe(app)
        d["app"] = app.localizedName ?? ""
        d["app_id"] = d.removeValue(forKey: "id")
        d["title"] = attr(w, kAXTitleAttribute) as? String ?? ""
        d["minimized"] = attr(w, kAXMinimizedAttribute) as? Bool ?? false
        if let id = id(w), id != kCGNullWindowID { d["id"] = Int(id) }
        if let f = frame(w) { d["frame"] = ["x": f.minX, "y": f.minY, "w": f.width, "h": f.height] }
        return d
    }

    /// Windows as the switcher finds them, front to back, so the launcher and switcher list the same ones.
    static func windows(pid: pid_t?, layout: Bool = false) -> [[String: Any]] {
        let me = getpid()
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != me && (pid == nil || $0.processIdentifier == pid)
        }
        let byPid = Dictionary(apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { a, _ in a })
        var rank: [CGWindowID: Int] = [:]
        for (i, w) in Switcher.zorder().enumerated() where rank[w.1] == nil { rank[w.1] = i }
        let wins = Switcher.windows(Array(byPid.keys)).sorted {
            (rank[$0.wid] ?? .max, $0.pid, $0.wid) < (rank[$1.wid] ?? .max, $1.pid, $1.wid)
        }
        return wins.compactMap { w in
            guard let app = byPid[w.pid] else { return nil }
            var d = Host.describe(app)
            d["app"] = app.localizedName ?? ""
            d["app_id"] = d.removeValue(forKey: "id")
            d["title"] = w.title
            d["minimized"] = w.minimized
            d["onscreen"] = w.onScreen
            if layout, w.onScreen, let element = w.ax {
                d["fullscreen"] = attr(element, "AXFullScreen") as? Bool
            }
            d["id"] = Int(w.wid)
            d["frame"] = ["x": w.frame.minX, "y": w.frame.minY, "w": w.frame.width, "h": w.frame.height]
            return d
        }
    }

    static func frontWindow() -> [String: Any]? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let w = element(attr(self.app(app.processIdentifier), kAXFocusedWindowAttribute)) else { return nil }
        AXUIElementSetMessagingTimeout(w, 0.3)
        return describe(w, app)
    }

    private static func target(_ a: [String: Any]) -> (NSRunningApplication, CGWindowID)? {
        guard let pid = a["pid"] as? NSNumber, let id = a["id"] as? NSNumber,
              let wid = CGWindowID(exactly: id.int64Value), wid != kCGNullWindowID,
              let running = Host.running(["pid": pid, "id": a.str("app_id"),
                                          "path": a.str("path"), "_started": a["_started"] ?? NSNull()]) else { return nil }
        return (running, wid)
    }

    static func withWindow(_ a: [String: Any], _ body: (AXUIElement, pid_t) -> Bool) -> Bool {
        guard let (app, wid) = target(a) else { return false }
        let pid = app.processIdentifier
        guard let w = windows(of: pid).first(where: { id($0) == wid }), !app.isTerminated else { return false }
        return body(w, pid)
    }

    static func raise(_ window: AXUIElement, in app: AXUIElement) -> Bool {
        _ = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        guard AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success else { return false }
        return AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue) == .success
    }

    static func focus(_ a: [String: Any]) -> Bool {
        guard let (running, wid) = target(a) else { return false }
        let pid = running.processIdentifier
        let window = windows(of: pid).first { id($0) == wid }
        if let window {
            guard !running.isTerminated else { return false }
            if attr(window, kAXMinimizedAttribute) as? Bool == true,
               AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) != .success {
                return false
            }
            if running.isHidden { _ = running.unhide() }
            if raise(window, in: app(pid)) { return true }
        }
        let info = CGWindowListCopyWindowInfo([.optionIncludingWindow, .excludeDesktopElements], wid) as? [[String: Any]]
        guard !running.isTerminated, info?.contains(where: {
            ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == wid
                && ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid
                && ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
        }) == true else { return false }
        if running.isHidden { _ = running.unhide() }
        return SLS.front(pid, wid, all: false)
    }

    private static func set(_ w: AXUIElement, _ r: CGRect, from previous: CGRect) -> Bool {
        var pos = r.origin, size = r.size
        let resizing = size != previous.size, moving = pos != previous.origin
        let s = resizing ? AXValueCreate(.cgSize, &size) : nil
        let p = moving ? AXValueCreate(.cgPoint, &pos) : nil
        if let s, moving { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, s) }
        let moved = p.map { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, $0) == .success } ?? !moving
        let resized = s.map { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, $0) == .success } ?? !resizing
        return moved && resized
    }

    /// Visible screen frames in top-left coordinates; read on the main thread.
    static func screens() -> [CGRect] {
        let main = NSScreen.screens.first?.frame.height ?? 0
        return NSScreen.screens.map { s in
            let v = s.visibleFrame
            return CGRect(x: v.minX, y: main - v.maxY, width: v.width, height: v.height)
        }
    }

    static func move(_ w: AXUIElement, _ a: [String: Any], _ screens: [CGRect], animate: Bool) -> Bool {
        guard let cur = frame(w), !screens.isEmpty else { return false }
        let center = CGPoint(x: cur.midX, y: cur.midY)
        let here = screens.firstIndex { $0.contains(center) } ?? 0
        let gap = CGFloat(a.num("gap", 0))
        let preset = a.str("preset")
        let target: CGRect
        switch preset {
        case "next", "prev":
            let idx = (here + (preset == "next" ? 1 : screens.count - 1)) % screens.count
            let from = screens[here], to = screens[idx]
            let size = CGSize(width: min(cur.width, to.width), height: min(cur.height, to.height))
            let x = to.minX + (cur.minX - from.minX) / from.width * to.width
            let y = to.minY + (cur.minY - from.minY) / from.height * to.height
            target = CGRect(x: max(to.minX, min(x, to.maxX - size.width)), y: max(to.minY, min(y, to.maxY - size.height)),
                            width: size.width, height: size.height)
        case "center":
            let v = screens[here]
            target = CGRect(x: v.midX - cur.width / 2, y: v.midY - cur.height / 2, width: cur.width, height: cur.height)
        default:
            guard let f = a["frame"] as? [NSNumber], f.count == 4 else { return false }
            let n = f.map { CGFloat($0.doubleValue) }
            guard n.allSatisfy(\.isFinite), n[2] > 0, n[3] > 0, gap.isFinite else { return false }
            let v = screens[here]
            let r = a.bool("unit")
                ? CGRect(x: v.minX + v.width * n[0], y: v.minY + v.height * n[1], width: v.width * n[2], height: v.height * n[3]).insetBy(dx: gap / 2, dy: gap / 2)
                : CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
            guard !r.isNull, !r.isInfinite, r.width > 0, r.height > 0 else { return false }
            target = r
        }
        guard animate, target != cur, preset != "next", preset != "prev" else { return set(w, target, from: cur) }
        var previous = cur
        let start = CACurrentMediaTime()
        for step in 1...5 {
            let wait = start + Double(step - 1) * 0.025 - CACurrentMediaTime()
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            let t = CGFloat(step) / 6
            let progress = 1 - (1 - t) * (1 - t)
            func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * progress).rounded() }
            let next = CGRect(x: mix(cur.minX, target.minX), y: mix(cur.minY, target.minY),
                              width: mix(cur.width, target.width), height: mix(cur.height, target.height))
            guard set(w, next, from: previous) else { return set(w, target, from: cur) }
            previous = next
        }
        return set(w, target, from: previous)
    }

    static func selectedText() -> String? {
        let sys = AXUIElementCreateSystemWide()
        guard let focused = element(attr(sys, kAXFocusedUIElementAttribute)) else { return nil }
        let s = attr(focused, kAXSelectedTextAttribute) as? String
        return (s?.isEmpty ?? true) ? nil : s
    }

    static func menuItems(pid: pid_t) -> [[String: Any]] {
        guard let bar = element(attr(app(pid), kAXMenuBarAttribute)) else { return [] }
        var out: [[String: Any]] = []
        func walk(_ e: AXUIElement, _ path: [String], _ depth: Int) {
            guard depth < 5, out.count < 1500 else { return }
            for child in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                let title = attr(child, kAXTitleAttribute) as? String ?? ""
                let role = attr(child, kAXRoleAttribute) as? String ?? ""
                if role == kAXMenuRole as String {
                    walk(child, path, depth + 1)
                    continue
                }
                guard !title.isEmpty else { continue }
                let p = path + [title]
                let kids = (attr(child, kAXChildrenAttribute) as? [AXUIElement]) ?? []
                if kids.isEmpty {
                    var item: [String: Any] = ["title": title, "path": p, "enabled": attr(child, kAXEnabledAttribute) as? Bool ?? true]
                    if let ch = attr(child, kAXMenuItemCmdCharAttribute) as? String, !ch.isEmpty {
                        let mods = attr(child, kAXMenuItemCmdModifiersAttribute) as? Int ?? 0
                        var chord = ""
                        if mods & 4 != 0 { chord += "ctrl+" }
                        if mods & 2 != 0 { chord += "alt+" }
                        if mods & 1 != 0 { chord += "shift+" }
                        if mods & 8 == 0 { chord += "cmd+" }
                        item["key"] = chord + ch.lowercased()
                    }
                    out.append(item)
                } else {
                    walk(child, p, depth + 1)
                }
            }
        }
        let tops = (attr(bar, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        for top in tops.dropFirst() {
            walk(top, [attr(top, kAXTitleAttribute) as? String ?? ""], 0)
        }
        return out
    }

    static func press(pid: pid_t, path: [String]) -> Bool {
        guard var cur = element(attr(app(pid), kAXMenuBarAttribute)) else { return false }
        for name in path {
            var found: AXUIElement?
            var queue = (attr(cur, kAXChildrenAttribute) as? [AXUIElement]) ?? []
            while !queue.isEmpty, found == nil {
                let e = queue.removeFirst()
                if (attr(e, kAXTitleAttribute) as? String) == name { found = e; break }
                if (attr(e, kAXRoleAttribute) as? String) == kAXMenuRole as String {
                    queue.append(contentsOf: (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [])
                }
            }
            guard let f = found else { return false }
            cur = f
        }
        return AXUIElementPerformAction(cur, kAXPressAction as CFString) == .success
    }
}

/// Menu bar items per app, walked off the main thread and reused until the app changes focus or 10 s pass. Main thread only.
enum MenuCache {
    typealias Done = ([[String: Any]]) -> Void
    private static let queue = DispatchQueue(label: "zwei.menus", qos: .userInitiated)
    private static var entries: [pid_t: (at: Date, items: [[String: Any]])] = [:]
    private static var waiters: [pid_t: [Done]] = [:]
    private static var observers: [NSObjectProtocol] = []

    /// Calls `done` at once with cached (or stale while refreshing) items, else once the walk ends.
    static func get(_ pid: pid_t, _ done: @escaping Done) {
        if observers.isEmpty {
            let nc = NSWorkspace.shared.notificationCenter
            for n in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
                observers.append(nc.addObserver(forName: n, object: nil, queue: .main) { note in
                    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                    entries[app.processIdentifier] = nil
                    if n == NSWorkspace.didActivateApplicationNotification, app.processIdentifier != getpid() { start(app.processIdentifier) }
                })
            }
        }
        guard let e = entries[pid] else { return start(pid, done) }
        if Date().timeIntervalSince(e.at) >= 10 { start(pid) }
        done(e.items)
    }

    private static func start(_ pid: pid_t, _ done: Done? = nil) {
        let busy = waiters[pid] != nil
        waiters[pid, default: []] += done.map { [$0] } ?? []
        guard !busy else { return }
        queue.async {
            let items = AX.menuItems(pid: pid)
            DispatchQueue.main.async {
                entries[pid] = (Date(), items)
                waiters.removeValue(forKey: pid)?.forEach { $0(items) }
            }
        }
    }
}

enum Notifier {
    nonisolated(unsafe) static var authorized = false
    private static let delegate = NotificationDelegate()

    /// Routes clicks on notifications from earlier runs and reads the current permission, at launch.
    static func start() {
        guard let c = center else { return }
        c.delegate = delegate
        c.getNotificationSettings { s in
            let ok = [.authorized, .provisional].contains(s.authorizationStatus)
            DispatchQueue.main.async { authorized = ok }
        }
    }

    /// The notification center; nil in an unbundled dev run, where asking for it throws.
    static var center: UNUserNotificationCenter? { Bundle.main.bundleIdentifier == nil ? nil : .current() }

    static func request() {
        guard let c = center else { return }
        c.delegate = delegate
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in authorized = ok }
    }

    private static var registered: Set<String> = []

    /// Adds a category, keeping every other one registered.
    static func register(_ cat: UNNotificationCategory) {
        guard let c = center, registered.insert(cat.identifier).inserted else { return }
        c.getNotificationCategories { have in
            c.setNotificationCategories(have.filter { $0.identifier != cat.identifier }.union([cat]))
        }
    }

    static func post(id: String, title: String, subtitle: String, body: String, sound: String, actions: [String] = []) {
        guard center != nil else {
            Toast.show([title, body].filter { !$0.isEmpty }.joined(separator: " · "), icon: "symbol:bell", kind: "", secs: 3)
            return
        }
        if !authorized { request() }
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = subtitle
        content.body = body
        if !sound.isEmpty { content.sound = .default }
        if !actions.isEmpty {
            let cat = "zwei.actions." + actions.joined(separator: "\u{1f}")
            register(UNNotificationCategory(identifier: cat, actions: actions.map { UNNotificationAction(identifier: $0, title: $0) },
                                            intentIdentifiers: []))
            content.categoryIdentifier = cat
        }
        center?.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}

final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.identifier
        let action = [UNNotificationDefaultActionIdentifier, UNNotificationDismissActionIdentifier].contains(response.actionIdentifier)
            ? "" : response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText ?? ""
        DispatchQueue.main.async { Core.call("notify.click", ["id": id, "action": action, "text": text]) }
        completionHandler()
    }
}

enum AudioDevices {
    private static func prop<T: BitwiseCopyable>(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ value: inout T) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr
    }

    static func list(output: Bool) -> [[String: Any]] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
        var current: AudioDeviceID = 0
        _ = prop(AudioObjectID(kAudioObjectSystemObject), output ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice,
                 kAudioObjectPropertyScopeGlobal, &current)
        return ids.compactMap { id in
            var saddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                   mScope: output ? kAudioDevicePropertyScopeOutput : kAudioDevicePropertyScopeInput,
                                                   mElement: kAudioObjectPropertyElementMain)
            var ssize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &saddr, 0, nil, &ssize) == noErr, ssize > 0 else { return nil }
            var name: Unmanaged<CFString>?
            guard prop(id, kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, &name), let n = name?.takeRetainedValue() else { return nil }
            return ["id": Int(id), "name": n as String, "current": id == current]
        }
    }

    static func setDefault(_ id: AudioDeviceID, output: Bool) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: output ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var dev = id
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &dev) == noErr
    }
}

enum Watchers {
    private static var streams: [Int: (FSEventStreamRef, Unmanaged<Watch>)] = [:]
    private static var next = 1
    private static let queue = DispatchQueue(label: "zwei.fsevents", qos: .utility)

    /// Filters a stream's events off the main thread, so only paths the caller wants cross into the engine.
    final class Watch {
        let id: Int
        let root: String
        let recursive: Bool
        let names: Bool
        let files: Bool
        let hidden: Bool
        let skipNames: Set<String>
        let skipPaths: [String]
        static let noise = [".git", "node_modules", "target", ".build", "DerivedData", "Caches", ".Trash"]

        init(_ id: Int, _ a: [String: Any]) {
            self.id = id
            // realpath, not resolvingSymlinksInPath: FSEvents reports /private/tmp, which the latter strips to /tmp.
            let raw = (a.str("path") as NSString).expandingTildeInPath
            root = realpath(raw, nil).map { p in defer { free(p) }; return String(cString: p) } ?? raw
            recursive = a.bool("recursive")
            names = a.bool("names")
            files = names || a.bool("files", true)
            hidden = a.bool("hidden", true)
            var skip = a["skip"] as? [String] ?? []
            if recursive {
                skip += Self.noise
                let lib = NSHomeDirectory() + "/Library"
                if root != lib, !root.hasPrefix(lib + "/") { skip.append(lib) }
            }
            skipNames = Set(skip.filter { !$0.hasPrefix("/") && !$0.hasPrefix("~") })
            skipPaths = skip.filter { $0.hasPrefix("/") || $0.hasPrefix("~") }.map { ($0 as NSString).expandingTildeInPath.trimmingCharacters(in: ["/"]) }.map { "/" + $0 }
        }

        func allows(_ p: String, _ flags: FSEventStreamEventFlags) -> Bool {
            if names, flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
                | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagMustScanSubDirs) == 0 { return false }
            if !recursive, p != root, (p as NSString).deletingLastPathComponent != root { return false }
            if skipPaths.contains(where: { p == $0 || p.hasPrefix($0 + "/") }) { return false }
            guard !skipNames.isEmpty || !hidden else { return true }
            let rel = p.hasPrefix(root) ? p.dropFirst(root.count) : Substring(p)
            return !rel.split(separator: "/").contains { (!hidden && $0.hasPrefix(".")) || skipNames.contains(String($0)) }
        }
    }

    static func add(_ a: [String: Any]) -> Int {
        let id = next
        next += 1
        let w = Unmanaged.passRetained(Watch(id, a))
        var ctx = FSEventStreamContext(version: 0, info: w.toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let w = Unmanaged<Watch>.fromOpaque(info).takeUnretainedValue()
            let raw = UnsafeBufferPointer(start: paths.assumingMemoryBound(to: UnsafePointer<CChar>.self), count: count)
            var seen = Set<String>()
            var list: [String] = []
            for i in 0..<count {
                var p = String(cString: raw[i])
                if p.count > 1, p.hasSuffix("/") { p.removeLast() }
                if w.allows(p, flags[i]), seen.insert(p).inserted { list.append(p) }
            }
            guard !list.isEmpty else { return }
            let id = w.id
            DispatchQueue.main.async {
                if Watchers.streams[id] != nil { Host.emit("fs.change", ["id": id, "paths": list]) }
            }
        }
        let watch = w.takeUnretainedValue()
        let latency: CFTimeInterval = watch.recursive ? 1 : 0.5
        let flags = (watch.files ? kFSEventStreamCreateFlagFileEvents : 0) | (watch.recursive ? 0 : kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, cb, &ctx, [watch.root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
                                          FSEventStreamCreateFlags(flags)) else {
            w.release()
            return 0
        }
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else {
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            queue.async { w.release() }
            return 0
        }
        streams[id] = (s, w)
        return id
    }

    static func reset() { Array(streams.keys).forEach(remove) }

    static func remove(_ id: Int) {
        guard let (s, w) = streams.removeValue(forKey: id) else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        queue.async { w.release() }
    }
}

enum SecretPrompt {
    private static var alerts: [Int: NSAlert] = [:]
    static var active: Bool { !alerts.isEmpty }

    static func show(_ args: [String: Any]) {
        guard let id = args["_reply"] as? NSNumber else { return }
        let alert = NSAlert()
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = args.str("placeholder")
        field.stringValue = args.str("default")
        alert.messageText = args.str("title")
        alert.accessoryView = field
        alert.addButton(withTitle: args.str("ok").ifEmpty("Confirm"))
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = field
        alerts[id.intValue] = alert
        DispatchQueue.main.async {
            let finish: (NSApplication.ModalResponse) -> Void = { response in
                let current = alerts.removeValue(forKey: id.intValue)
                let value = current === alert && response == .alertFirstButtonReturn ? field.stringValue : nil
                field.stringValue = ""
                Observers.lastChange = NSPasteboard.general.changeCount
                Host.reply(["_reply": id], value)
            }
            guard alerts[id.intValue] === alert, Launcher.shared.visible else { finish(.cancel); return }
            alert.beginSheetModal(for: Launcher.shared.panel, completionHandler: finish)
        }
    }

    static func cancel(_ id: Int) {
        guard let alert = alerts.removeValue(forKey: id) else { return }
        (alert.accessoryView as? NSSecureTextField)?.stringValue = ""
        Observers.lastChange = NSPasteboard.general.changeCount
        alert.window.sheetParent?.endSheet(alert.window, returnCode: .cancel)
    }

    static func dismiss() {
        for alert in alerts.values {
            alert.window.sheetParent?.endSheet(alert.window, returnCode: .cancel)
        }
    }

    static func reset() {
        for id in Array(alerts.keys) { cancel(id) }
    }
}

enum Observers {
    nonisolated(unsafe) static var lastChange = NSPasteboard.general.changeCount
    private static var started: Set<String> = []
    private static var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private static var clipTimer: Timer?

    static func reset() {
        started = []
        tokens.forEach { $0.0.removeObserver($0.1) }
        tokens = []
        clipTimer?.invalidate()
        clipTimer = nil
    }

    static func start(_ name: String) {
        guard !started.contains(name) else { return }
        started.insert(name)
        let ws = NSWorkspace.shared.notificationCenter
        let dist = DistributedNotificationCenter.default()
        func app(_ n: Notification) -> [String: Any]? {
            (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication).map(Host.describe)
        }
        func observe(_ c: NotificationCenter, _ n: Notification.Name, _ data: @escaping (Notification) -> Any?) {
            tokens.append((c, c.addObserver(forName: n, object: nil, queue: .main) { note in Host.emit(name, data(note)) }))
        }
        switch name {
        case "app.launch": observe(ws, NSWorkspace.didLaunchApplicationNotification, app)
        case "app.quit": observe(ws, NSWorkspace.didTerminateApplicationNotification, app)
        case "app.focus": observe(ws, NSWorkspace.didActivateApplicationNotification, app)
        case "sys.wake": observe(ws, NSWorkspace.didWakeNotification) { _ in nil }
        case "sys.sleep": observe(ws, NSWorkspace.willSleepNotification) { _ in nil }
        case "sys.lock": observe(dist, .init("com.apple.screenIsLocked")) { _ in nil }
        case "sys.unlock": observe(dist, .init("com.apple.screenIsUnlocked")) { _ in nil }
        case "sys.dark": observe(dist, .init("AppleInterfaceThemeChangedNotification")) { _ in
            UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        }
        case "screen.change": observe(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification) { _ in nil }
        case "space.change": observe(ws, NSWorkspace.activeSpaceDidChangeNotification) { _ in nil }
        case "clip.change":
            lastChange = NSPasteboard.general.changeCount
            clipTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in
                let pb = NSPasteboard.general
                let change = pb.changeCount
                guard change != lastChange else { return }
                lastChange = change
                guard !SecretPrompt.active else { return }
                let options = Core.dict("config.get", ["prefix": "clipboard."])
                let workspace = NSWorkspace.shared
                let front = workspace.frontmostApplication
                guard let payload = clipboardPayload(pb, change: change, options: options,
                    front: (front?.localizedName ?? "", front?.bundleIdentifier ?? ""), sourceName: { id in
                        if id.caseInsensitiveCompare(front?.bundleIdentifier ?? "") == .orderedSame {
                            return front?.localizedName
                        }
                        if let name = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.localizedName {
                            return name
                        }
                        guard let url = workspace.urlForApplication(withBundleIdentifier: id) else { return nil }
                        let bundle = Bundle(url: url)
                        return (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                            ?? url.deletingPathExtension().lastPathComponent
                    }) else { return }
                Host.emit("clip.change", payload)
            }
        default: Sensors.start(name)
        }
    }

    static func clipboardPayload(_ pb: NSPasteboard, change: Int, options: [String: Any],
                                 front: (name: String, id: String), sourceName: (String) -> String?) -> [String: Any]? {
        guard let ignored = options["clipboard.ignore_apps"] as? [String],
              let maxLength = options["clipboard.max_length"] as? Int else { return nil }
        let types = Set(pb.types ?? [])
        let concealed = types.contains(.init("org.nspasteboard.ConcealedType"))
        guard !types.contains(.init("org.nspasteboard.TransientType")),
              !concealed || options["clipboard.concealed"] as? Bool == true else { return nil }
        let allowsFiles = options["clipboard.files"] as? Bool == true
        let hasFiles = types.contains(.fileURL) || types.contains(.init("NSFilenamesPboardType"))
        guard allowsFiles || !hasFiles, pb.changeCount == change else { return nil }

        let blocked = Set(ignored.filter { !$0.isEmpty }.map { $0.lowercased() })
        let source = NSPasteboard.PasteboardType("org.nspasteboard.source")
        let hint = types.contains(source) ? pb.string(forType: source) : nil
        var app = front
        if let hint, !hint.isEmpty {
            guard !blocked.contains(hint.lowercased()) else { return nil }
            app = (sourceName(hint) ?? hint, hint)
        }
        guard !blocked.contains(app.name.lowercased()), !blocked.contains(app.id.lowercased()),
              pb.changeCount == change else { return nil }

        var payload: [String: Any] = ["kind": "text", "app": app.name, "app_id": app.id]
        if concealed { payload["concealed"] = true }
        var urls: [URL] = []
        if hasFiles || types.contains(.URL) {
            urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        }
        if urls.isEmpty, types.contains(.URL), pb.changeCount == change {
            urls = (pb.pasteboardItems ?? []).compactMap { item in
                guard let value = item.string(forType: .URL), let url = URL(string: value), url.isFileURL else { return nil }
                return url
            }
        }
        let text: String
        if let first = urls.first {
            guard allowsFiles else { return nil }
            let paths = urls.map(\.path)
            payload["kind"] = "file"
            payload["file"] = first.path
            payload["files"] = paths
            text = paths.joined(separator: "\n")
        } else {
            guard types.contains(.string), pb.changeCount == change,
                  let value = pb.string(forType: .string) else { return nil }
            text = value
        }
        guard !text.isEmpty, text.utf8.count <= maxLength, pb.changeCount == change else { return nil }
        payload["text"] = text
        return payload
    }
}

enum Redraw {
    private static var menus: Set<String> = []
    private static var stage = false
    private static var tree = false
    private static var queued = false

    static func request(menu: String?, tree t: Bool) {
        if let menu { menus.insert(menu) } else { stage = true }
        if t { tree = true }
        guard !queued else { return }
        queued = true
        DispatchQueue.main.async {
            queued = false
            let (m, s, t) = (menus, stage, tree)
            menus = []
            stage = false
            tree = false
            m.forEach { MenuBar.shared.redraw($0) }
            if s {
                if t { Launcher.shared.stage.render() }
                Launcher.shared.stage.repaint()
                MenuBar.shared.repaint(tree: t)
            }
        }
    }
}
