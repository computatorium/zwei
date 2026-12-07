import AppKit
import AudioToolbox
import CoreAudio
import CoreWLAN
import IOBluetooth
import IOKit
import IOKit.usb
import Network
import UniformTypeIdentifiers

/// Native replacements for the system calls Lua used to shell out for.
enum Native {
    static func outputDevice() -> AudioObjectID {
        var id = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    static func audio<T: BitwiseCopyable>(_ sel: AudioObjectPropertySelector, _ set: T?, _ zero: T) -> T? {
        let dev = outputDevice()
        var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(dev, &addr) else { return nil }
        var size = UInt32(MemoryLayout<T>.size)
        if var v = set { AudioObjectSetPropertyData(dev, &addr, 0, nil, size, &v) }
        var out = zero
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &out) == noErr ? out : nil
    }

    static func wifi(_ on: Bool?) -> [String: Any]? {
        guard let i = CWWiFiClient.shared().interface() else { return nil }
        if let on { try? i.setPower(on) }
        var d: [String: Any] = ["on": i.powerOn(), "device": i.interfaceName ?? ""]
        if let s = i.ssid() { d["ssid"] = s }
        if i.powerOn() { d["rssi"] = i.rssiValue() }
        return d
    }

    typealias SetBT = @convention(c) (Int32) -> Void
    static let setBT: SetBT? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOBluetoothPreferenceSetControllerPowerState").map { unsafeBitCast($0, to: SetBT.self) }
    typealias SetDark = @convention(c) (Bool) -> Void
    static let setDark: SetDark? = {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let s = dlsym(h, "SLSSetAppearanceThemeLegacy") else { return nil }
        return unsafeBitCast(s, to: SetDark.self)
    }()

    static func ioreg(_ cls: String, _ key: String) -> Any? {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(cls))
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }
        return IORegistryEntryCreateCFProperty(svc, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    static func install() {
        Host.on("sys.volume") { a in
            let set = (a["v"] as? NSNumber).map { Float32(max(0, min(1, $0.doubleValue))) }
            if set != nil, (audio(kAudioDevicePropertyMute, nil, UInt32(0)) ?? 0) == 1 { _ = audio(kAudioDevicePropertyMute, UInt32(0), UInt32(0)) }
            return audio(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, set, Float32(0)).map { Double($0) }
        }
        Host.on("sys.mute") { a in
            let set = (a["on"] as? NSNumber).map { UInt32($0.boolValue ? 1 : 0) }
            return audio(kAudioDevicePropertyMute, set, UInt32(0)).map { $0 == 1 }
        }
        Host.async("sys.wifi") { a in wifi((a["on"] as? NSNumber)?.boolValue) }
        Host.on("sys.bt") { a in
            if let on = a["on"] as? NSNumber {
                guard let f = setBT else { return nil }
                f(on.boolValue ? 1 : 0)
                return on.boolValue
            }
            return IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateON
        }
        Host.on("sys.dark") { a in
            if let on = a["on"] as? NSNumber {
                if let f = setDark { f(on.boolValue) } else { return nil }
                return on.boolValue
            }
            return UserDefaults(suiteName: UserDefaults.globalDomain)?.string(forKey: "AppleInterfaceStyle") == "Dark"
        }
        Host.on("sys.idle") { _ in CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) }
        Host.on("sys.lid") { _ in (ioreg("IOPMrootDomain", "AppleClamshellState") as? Bool).map { $0 ? "closed" : "open" } }
        Host.on("sys.battery") { _ in Sensors.battery() }
        Host.on("sys.displaysleep") { _ in
            let r = IORegistryEntryFromPath(kIOMainPortDefault, "IOService:/IOResources/IODisplayWrangler")
            guard r != 0 else { return false }
            defer { IOObjectRelease(r) }
            return IORegistryEntrySetCFProperty(r, "IORequestIdle" as CFString, kCFBooleanTrue) == KERN_SUCCESS
        }
        Host.on("color.pick") { a in
            NSColorSampler().show { c in
                let hex = c?.usingColorSpace(.sRGB).map { String(format: "#%02X%02X%02X", Int(($0.redComponent * 255).rounded()),
                                                                  Int(($0.greenComponent * 255).rounded()), Int(($0.blueComponent * 255).rounded())) }
                Host.reply(a, hex)
            }
            return nil
        }
        Host.on("fs.panel") { a in
            let p = NSOpenPanel()
            p.canChooseDirectories = a.bool("folder")
            p.canChooseFiles = !a.bool("folder")
            p.allowsMultipleSelection = a.bool("multiple")
            p.canCreateDirectories = true
            if let m = a["prompt"] as? String { p.message = m }
            if let at = a["at"] as? String { p.directoryURL = URL(fileURLWithPath: (at as NSString).expandingTildeInPath) }
            if let t = a["types"] as? [String], !t.isEmpty {
                p.allowedContentTypes = t.compactMap { UTType(filenameExtension: $0) ?? UTType($0) }
            }
            p.begin { r in
                Windows.dismiss(p)
                Host.reply(a, r == .OK ? p.urls.map(\.path) : nil)
            }
            Windows.present(p)
            return nil
        }
        Events.installOps()
    }
}

/// Event sources beyond the workspace notifications in `Observers`.
enum Events {
    private static var started: Set<String> = []
    private static var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private static var path: NWPathMonitor?
    private static var audioBlock: AudioObjectPropertyListenerBlock?
    private static var usbPort: IONotificationPortRef?
    private static var usbIters: [io_iterator_t] = []
    private static var bt: [IOBluetoothUserNotification] = []
    private static var wifi: WiFi?

    final class WiFi: NSObject, CWEventDelegate {
        func ssidDidChangeForWiFiInterface(withName name: String) {
            let d = Native.wifi(nil)
            DispatchQueue.main.async { Host.emit("wifi.change", d) }
        }
        func powerStateDidChangeForWiFiInterface(withName name: String) { ssidDidChangeForWiFiInterface(withName: name) }
    }

    final class BT: NSObject {
        @objc func connected(_ n: IOBluetoothUserNotification, device: IOBluetoothDevice) {
            Host.emit("bt.change", describe(device, true))
            Events.bt.append(device.register(forDisconnectNotification: self, selector: #selector(disconnected(_:device:))))
        }
        @objc func disconnected(_ n: IOBluetoothUserNotification, device: IOBluetoothDevice) {
            n.unregister()
            Host.emit("bt.change", describe(device, false))
        }
        func describe(_ d: IOBluetoothDevice, _ on: Bool) -> [String: Any] {
            ["connected": on, "name": d.name ?? "", "address": d.addressString ?? ""]
        }
    }
    private static let btTarget = BT()

    static func reset() {
        tokens.forEach { $0.0.removeObserver($0.1) }
        tokens = []
        path?.cancel()
        path = nil
        if let b = audioBlock {
            for sel in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDevices] {
                var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main, b)
            }
        }
        audioBlock = nil
        usbIters.forEach { IOObjectRelease($0) }
        usbIters = []
        if let p = usbPort { IONotificationPortDestroy(p) }
        usbPort = nil
        bt.forEach { $0.unregister() }
        bt = []
        if wifi != nil { try? CWWiFiClient.shared().stopMonitoringAllEvents() }
        wifi = nil
        started = []
    }

    static func start(_ name: String) -> Bool {
        guard !started.contains(name) else { return true }
        let ws = NSWorkspace.shared.notificationCenter
        func observe(_ c: NotificationCenter, _ n: Notification.Name, _ data: @escaping (Notification) -> Any?) {
            tokens.append((c, c.addObserver(forName: n, object: nil, queue: .main) { Host.emit(name, data($0)) }))
        }
        func app(_ n: Notification) -> Any? { (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication).map(Host.describe) }
        func vol(_ n: Notification) -> Any? {
            let u = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            return ["path": u?.path ?? "", "name": n.userInfo?[NSWorkspace.localizedVolumeNameUserInfoKey] as? String ?? ""]
        }
        switch name {
        case "app.hide": observe(ws, NSWorkspace.didHideApplicationNotification, app)
        case "app.show": observe(ws, NSWorkspace.didUnhideApplicationNotification, app)
        case "app.blur": observe(ws, NSWorkspace.didDeactivateApplicationNotification, app)
        case "disk.mount": observe(ws, NSWorkspace.didMountNotification, vol)
        case "disk.unmount": observe(ws, NSWorkspace.didUnmountNotification, vol)
        case "display.sleep": observe(ws, NSWorkspace.screensDidSleepNotification) { _ in nil }
        case "display.wake": observe(ws, NSWorkspace.screensDidWakeNotification) { _ in nil }
        case "sys.session": observe(ws, NSWorkspace.sessionDidBecomeActiveNotification) { _ in true }
            observe(ws, NSWorkspace.sessionDidResignActiveNotification) { _ in false }
        case "thermal.change": observe(NotificationCenter.default, ProcessInfo.thermalStateDidChangeNotification) { _ in
            ["nominal", "fair", "serious", "critical"][min(3, ProcessInfo.processInfo.thermalState.rawValue)]
        }
        case "net.change":
            let m = NWPathMonitor()
            var last = ""
            m.pathUpdateHandler = { p in
                let d: [String: Any] = ["online": p.status == .satisfied, "wifi": p.usesInterfaceType(.wifi), "wired": p.usesInterfaceType(.wiredEthernet),
                                        "expensive": p.isExpensive, "constrained": p.isConstrained,
                                        "interfaces": p.availableInterfaces.map(\.name)]
                let sig = JSON.string(d) ?? ""
                guard sig != last else { return }
                last = sig
                DispatchQueue.main.async { Host.emit("net.change", d) }
            }
            m.start(queue: DispatchQueue(label: "zwei.net", qos: .utility))
            path = m
        case "wifi.change":
            let w = WiFi()
            let c = CWWiFiClient.shared()
            c.delegate = w
            try? c.startMonitoringEvent(with: .ssidDidChange)
            try? c.startMonitoringEvent(with: .powerDidChange)
            wifi = w
        case "audio.change":
            let b: AudioObjectPropertyListenerBlock = { _, _ in
                let out = AudioDevices.list(output: true).first { $0.bool("current") }?["name"] ?? ""
                let inp = AudioDevices.list(output: false).first { $0.bool("current") }?["name"] ?? ""
                Host.emit("audio.change", ["output": out, "input": inp])
            }
            for sel in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDevices] {
                var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main, b)
            }
            audioBlock = b
        case "usb.change":
            guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return false }
            IONotificationPortSetDispatchQueue(port, .main)
            usbPort = port
            for (type, added) in [(kIOFirstMatchNotification, true), (kIOTerminatedNotification, false)] {
                var it: io_iterator_t = 0
                let cb: IOServiceMatchingCallback = { ctx, it in Events.drain(it, ctx != nil) }
                let ctx = added ? UnsafeMutableRawPointer(bitPattern: 1) : nil
                IOServiceAddMatchingNotification(port, type, IOServiceMatching("IOUSBHostDevice"), cb, ctx, &it)
                drain(it, nil)
                usbIters.append(it)
            }
        case "bt.change":
            if let n = IOBluetoothDevice.register(forConnectNotifications: btTarget, selector: #selector(BT.connected(_:device:))) { bt.append(n) }
        default: return false
        }
        started.insert(name)
        return true
    }

    /// Emits one event per USB device; `added == nil` only arms the iterator.
    static func drain(_ it: io_iterator_t, _ added: Bool?) {
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            guard let added else { continue }
            func prop(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(s, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
            var name = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(s, &name)
            Host.emit("usb.change", ["added": added, "name": prop("USB Product Name") as? String ?? String(cString: name),
                                     "vendor": prop("USB Vendor Name") as? String ?? "", "vid": prop("idVendor") as? Int ?? 0,
                                     "pid": prop("idProduct") as? Int ?? 0])
        }
    }

    static func installOps() {
        Host.on("usb.list") { _ in
            var it: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &it) == KERN_SUCCESS else { return [] }
            defer { IOObjectRelease(it) }
            var out: [[String: Any]] = []
            while case let s = IOIteratorNext(it), s != 0 {
                func prop(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(s, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
                out.append(["name": prop("USB Product Name") as? String ?? "", "vendor": prop("USB Vendor Name") as? String ?? "",
                            "vid": prop("idVendor") as? Int ?? 0, "pid": prop("idProduct") as? Int ?? 0])
                IOObjectRelease(s)
            }
            return out
        }
        Host.on("bt.devices") { _ in
            (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []).map {
                ["name": $0.name ?? "", "address": $0.addressString ?? "", "connected": $0.isConnected()] as [String: Any]
            }
        }
    }
}
