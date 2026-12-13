import AppKit
import AVFoundation
import CoreImage
import ImageIO
import PDFKit
import Quartz
import UniformTypeIdentifiers
import Vision

enum Archive {
    static let suffixes = [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst", ".tar.lz", ".tar.lzma", ".tar.Z", ".tgz", ".tbz2", ".tbz", ".txz", ".tzst",
                           ".zip", ".tar", ".gz", ".bz2", ".xz", ".zst", ".7z", ".rar", ".cpio", ".xar", ".jar", ".cab", ".iso"]

    static func stem(_ name: String) -> String {
        let lower = name.lowercased()
        for s in suffixes where lower.hasSuffix(s) && lower.count > s.count { return String(name.dropLast(s.count)) }
        return (name as NSString).deletingPathExtension
    }
}

final class ProgressHUD {
    static var shown: [String: ProgressHUD] = [:]
    let id: String
    private let panel: HUDPanel
    private let label = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private let cancel: NSButton
    private var started = Date()

    init(id: String) {
        self.id = id
        panel = .overlay(level: .statusBar, radius: UI.Radius.hud - 3)
        cancel = UI.iconButton("xmark.circle.fill", "Cancel", size: 17, target: nil, action: nil)
        let t = Theme.current
        label.font = t.font(UI.Size.body, .semibold)
        label.textColor = t.text
        label.lineBreakMode = .byTruncatingMiddle
        detail.font = UI.digits(t.font(UI.Size.caption))
        detail.textColor = t.dim
        detail.lineBreakMode = .byTruncatingMiddle
        bar.style = .bar
        bar.controlSize = .small
        bar.minValue = 0
        bar.maxValue = 1
        cancel.contentTintColor = t.dim
        cancel.target = self
        cancel.action = #selector(stop)
        let w: CGFloat = 360, h: CGFloat = 76, inset = UI.Space.l, text = w - inset * 2 - 24 - UI.Space.m
        let box = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        for v in [label, detail, bar, cancel] as [NSView] { box.addSubview(v) }
        label.frame = NSRect(x: inset, y: 46, width: text, height: 18)
        bar.frame = NSRect(x: inset, y: 30, width: text, height: 12)
        detail.frame = NSRect(x: inset, y: 12, width: text, height: 16)
        cancel.frame = NSRect(x: w - inset - 24, y: 24, width: 24, height: 24)
        let area = Theme.mouseScreen?.visibleFrame ?? .zero
        let offset = CGFloat(ProgressHUD.shown.count) * (h + UI.Space.s)
        panel.setFrame(NSRect(x: area.maxX - w - inset, y: area.maxY - h - inset - offset, width: w, height: h).integral, display: false)
        panel.show(box)
        panel.ignoresMouseEvents = false
    }

    @objc private func stop() {
        Host.emit("progress.cancel", ["id": id])
        detail.stringValue = "Cancelling…"
        cancel.isEnabled = false
    }

    func update(_ a: [String: Any]) {
        if !a.str("text").isEmpty { label.stringValue = a.str("text") }
        let v = a.num("value", -1)
        bar.isIndeterminate = v < 0
        if v < 0 { bar.startAnimation(nil) } else { bar.stopAnimation(nil); bar.doubleValue = v }
        let el = Int(Date().timeIntervalSince(started))
        var d = a.str("detail")
        if v > 0.02 && v < 1 && el > 2 {
            let left = Int(Double(el) / v * (1 - v))
            d += (d.isEmpty ? "" : " · ") + (left >= 60 ? "about \(left / 60) min left" : "\(max(1, left)) s left")
        }
        detail.stringValue = d
        cancel.isHidden = a["cancel"] as? Bool == false
        if !panel.isVisible {
            started = Date()
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
        }
    }

    func close() {
        let p = panel
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; p.animator().alphaValue = 0 }, completionHandler: { p.orderOut(nil) })
        ProgressHUD.shown[id] = nil
    }
}

extension Host {
    private static var exports: [String: Task<Void, Never>] = [:]

    static func work(_ a: [String: Any], _ body: @escaping () throws -> Any?) {
        DispatchQueue.global(qos: .userInitiated).async {
            let out: Any?
            do { out = try body() } catch { out = ["error": error.localizedDescription] }
            DispatchQueue.main.async { reply(a, out) }
        }
    }

    static func url(_ p: String) -> URL { URL(fileURLWithPath: (p as NSString).expandingTildeInPath) }

    static func free(_ path: String) -> String {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return path }
        let dir = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension, stem = (name as NSString).deletingPathExtension
        for n in 2..<10_000 {
            let p = dir + "/" + stem + " \(n)" + (ext.isEmpty ? "" : "." + ext)
            if !fm.fileExists(atPath: p) { return p }
        }
        return path
    }

    static func installFileOps() {
        on("ui.progress") { a in
            let id = a.str("id")
            if a.bool("done") {
                ProgressHUD.shown[id]?.close()
                return nil
            }
            let h = ProgressHUD.shown[id] ?? ProgressHUD(id: id)
            ProgressHUD.shown[id] = h
            h.update(a)
            return nil
        }
        on("files.apps") { a in
            let u = url(a.str("path"))
            let def = NSWorkspace.shared.urlForApplication(toOpen: u)
            var seen = Set<String>()
            var out: [[String: Any]] = []
            for app in ([def].compactMap { $0 } + NSWorkspace.shared.urlsForApplications(toOpen: u)) where seen.insert(app.path).inserted {
                let name = Switcher.appName(app.path)
                out.append(["name": name, "path": app.path, "default": app == def])
            }
            let head = out.prefix(1)
            return Array(head) + out.dropFirst().sorted { $0.str("name").localizedStandardCompare($1.str("name")) == .orderedAscending }
        }
        on("files.share") { a in
            let items = (a["paths"] as? [String] ?? []).map { url($0) as NSURL }
            DispatchQueue.main.async {
                let picker = NSSharingServicePicker(items: items)
                let l = Launcher.shared
                if l.visible, let v = l.panel.contentView {
                    picker.show(relativeTo: NSRect(x: v.bounds.midX - 1, y: v.bounds.midY, width: 2, height: 2), of: v, preferredEdge: .minY)
                } else {
                    let w = NSPanel(contentRect: NSRect(origin: NSEvent.mouseLocation, size: NSSize(width: 2, height: 2)), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                    w.backgroundColor = .clear
                    w.level = .popUpMenu
                    w.orderFrontRegardless()
                    NSApp.activate()
                    picker.show(relativeTo: w.contentView!.bounds, of: w.contentView!, preferredEdge: .minY)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { w.orderOut(nil) }
                }
            }
            return true
        }
        on("files.finder") { a in
            let paths = a["paths"] as? [String] ?? []
            let list = paths.map { "POSIX file \"\($0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\"" }.joined(separator: ", ")
            let verb = a.str("verb")
            guard verb == "info" || verb == "delete" else { return ["error": "Unknown Finder verb: \(verb)"] }
            let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
            if AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, a.bool("ask")) != noErr { return ["error": "denied"] }
            let script = verb == "info" ? "tell application \"Finder\"\nactivate\nrepeat with f in {\(list)}\nopen information window of (f as alias)\nend repeat\nend tell"
                : "tell application \"Finder\" to delete {\(list)}"
            let lane = OSA.lane(script)
            guard verb == "info" else {
                // Lua waits for the result; Finder gets 15 s before the launcher stops waiting.
                var failure: String? = "Finder didn’t answer in time"
                let done = DispatchSemaphore(value: 0)
                lane.q.async {
                    do { _ = try OSA.run(script, js: false, args: [], lane: lane); failure = nil } catch { failure = error.localizedDescription }
                    done.signal()
                }
                guard done.wait(timeout: .now() + 15) == .success else { return ["error": "Finder didn’t answer in time"] }
                return failure.map { ["error": $0] } ?? true
            }
            lane.q.async {
                do { _ = try OSA.run(script, js: false, args: [], lane: lane) } catch {
                    let e = error.localizedDescription
                    DispatchQueue.main.async { Toast.show(e, kind: "error") }
                }
            }
            return true
        }
        on("files.trash") { a in
            var out: [[String: String]] = []
            for p in a["paths"] as? [String] ?? [] {
                var res: NSURL?
                do {
                    try FileManager.default.trashItem(at: url(p), resultingItemURL: &res)
                    out.append(["from": p, "to": res?.path ?? ""])
                } catch {
                    return ["error": error.localizedDescription, "moved": out]
                }
            }
            return ["moved": out]
        }
        on("files.choose") { a in
            DispatchQueue.main.async {
                let p = NSOpenPanel()
                p.canChooseDirectories = a.bool("dir", true)
                p.canChooseFiles = !a.bool("dir", true)
                p.canCreateDirectories = true
                p.allowsMultipleSelection = a.bool("multi")
                p.prompt = a.str("prompt").ifEmpty("Choose")
                p.message = a.str("message")
                if !a.str("start").isEmpty { p.directoryURL = url(a.str("start")) }
                p.begin { r in
                    Windows.dismiss(p)
                    reply(a, r != .OK ? nil : a.bool("multi") ? p.urls.map(\.path) as Any : p.url?.path as Any)
                }
                Windows.present(p)
            }
            return nil
        }
        on("files.image") { a in
            work(a) {
                let src = url(a.str("path"))
                guard let s = CGImageSourceCreateWithURL(src as CFURL, nil) else { throw Fail("Can't read this image") }
                let fmt = a.str("format").ifEmpty(src.pathExtension.lowercased())
                let type: UTType = ["jpg": .jpeg, "jpeg": .jpeg, "png": .png, "heic": .heic, "tiff": .tiff, "tif": .tiff, "gif": .gif, "bmp": .bmp][fmt] ?? .png
                let ext = type == .jpeg ? "jpg" : type.preferredFilenameExtension ?? fmt
                let maxPx = a.int("max", 0)
                var img: CGImage?
                if maxPx > 0 {
                    img = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                     kCGImageSourceThumbnailMaxPixelSize: maxPx] as CFDictionary)
                } else {
                    img = CGImageSourceCreateImageAtIndex(s, 0, nil)
                }
                guard let img else { throw Fail("Can't decode this image") }
                let base = src.deletingPathExtension().path + (maxPx > 0 ? " \(maxPx)px" : "")
                let out = free(a.str("out").ifEmpty(base + "." + ext))
                guard let d = CGImageDestinationCreateWithURL(url(out) as CFURL, type.identifier as CFString, 1, nil) else { throw Fail("Can't write \(ext.uppercased())") }
                var props = (CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any]) ?? [:]
                props[kCGImageDestinationLossyCompressionQuality] = a.num("quality", 0.85)
                if maxPx > 0 { props[kCGImagePropertyOrientation] = 1 }
                CGImageDestinationAddImage(d, img, props as CFDictionary)
                guard CGImageDestinationFinalize(d) else { throw Fail("Couldn't save the image") }
                return ["path": out]
            }
            return nil
        }
        on("files.copyimage") { a in
            guard let img = NSImage(contentsOf: url(a.str("path"))) else { return false }
            let pb = NSPasteboard.general
            pb.clearContents()
            return pb.writeObjects([img])
        }
        on("files.wallpaper") { a in
            let u = url(a.str("path"))
            for s in NSScreen.screens { try? NSWorkspace.shared.setDesktopImageURL(u, for: s, options: [:]) }
            return true
        }
        on("files.cutout") { a in
            work(a) {
                let src = url(a.str("path"))
                let handler = VNImageRequestHandler(url: src)
                let req = VNGenerateForegroundInstanceMaskRequest()
                try handler.perform([req])
                guard let r = req.results?.first else { throw Fail("No subject found") }
                let buf = try r.generateMaskedImage(ofInstances: r.allInstances, from: handler, croppedToInstancesExtent: a.bool("crop"))
                let ci = CIImage(cvPixelBuffer: buf)
                let out = free(src.deletingPathExtension().path + " cutout.png")
                try CIContext().writePNGRepresentation(of: ci, to: url(out), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
                return ["path": out]
            }
            return nil
        }
        on("files.pdf") { a in
            work(a) {
                let paths = a["paths"] as? [String] ?? []
                guard let first = paths.first else { throw Fail("No PDF") }
                switch a.str("op") {
                case "combine":
                    let out = PDFDocument()
                    for p in paths {
                        if let d = PDFDocument(url: url(p)) {
                            for i in 0..<d.pageCount { if let pg = d.page(at: i) { out.insert(pg, at: out.pageCount) } }
                        } else if let img = NSImage(contentsOf: url(p)), let pg = PDFPage(image: img) {
                            out.insert(pg, at: out.pageCount)
                        } else { throw Fail("Can't read \((p as NSString).lastPathComponent)") }
                    }
                    let dest = free(a.str("out").ifEmpty(url(first).deletingLastPathComponent().appendingPathComponent("Combined.pdf").path))
                    guard out.write(to: url(dest)) else { throw Fail("Couldn't save the PDF") }
                    return ["path": dest, "pages": out.pageCount]
                case "extract":
                    guard let d = PDFDocument(url: url(first)) else { throw Fail("Can't read this PDF") }
                    var pages: [Int] = []
                    for part in a.str("pages").split(separator: ",") {
                        let r = part.split(separator: "-").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                        if r.count == 2 {
                            let lo = max(1, min(r[0], r[1])), hi = min(d.pageCount, max(r[0], r[1]))
                            if lo <= hi { pages += Array(lo...hi) }
                        } else if let n = r.first { pages.append(n) }
                    }
                    pages = pages.filter { $0 >= 1 && $0 <= d.pageCount }
                    guard !pages.isEmpty else { throw Fail("No pages in 1–\(d.pageCount)") }
                    let out = PDFDocument()
                    for p in pages { if let pg = d.page(at: p - 1)?.copy() as? PDFPage { out.insert(pg, at: out.pageCount) } }
                    let dest = free(url(first).deletingPathExtension().path + " (pages \(pages.map(String.init).joined(separator: ","))).pdf")
                    guard out.write(to: url(dest)) else { throw Fail("Couldn't save the PDF") }
                    return ["path": dest, "pages": out.pageCount]
                case "compress":
                    guard let d = PDFDocument(url: url(first)) else { throw Fail("Can't read this PDF") }
                    let dest = free(url(first).deletingPathExtension().path + " compressed.pdf")
                    guard let filter = QuartzFilter(url: URL(fileURLWithPath: "/System/Library/Filters/Reduce File Size.qfilter")) else {
                        throw Fail("macOS's Reduce File Size filter is missing")
                    }
                    guard d.write(to: url(dest), withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter]) else { throw Fail("Couldn't save the PDF") }
                    let before = (try? FileManager.default.attributesOfItem(atPath: url(first).path)[.size] as? Int) ?? 0
                    let after = (try? FileManager.default.attributesOfItem(atPath: dest)[.size] as? Int) ?? 0
                    if after >= before { try? FileManager.default.removeItem(atPath: dest); throw Fail("This PDF is already compact") }
                    return ["path": dest, "before": before, "after": after]
                default: throw Fail("Unknown PDF operation")
                }
            }
            return nil
        }
        on("files.export") { a in
            let src = url(a.str("path"))
            let id = a.str("id")
            let asset = AVURLAsset(url: src)
            let preset = a.str("preset").ifEmpty(AVAssetExportPresetHEVCHighestQuality)
            guard let s = AVAssetExportSession(asset: asset, presetName: preset) else {
                reply(a, ["error": "This file can't be exported with that preset"])
                return nil
            }
            let type: AVFileType = a.str("type") == "m4a" ? .m4a : a.str("type") == "mp4" ? .mp4 : .mov
            guard s.supportedFileTypes.contains(type) else {
                reply(a, ["error": "This preset can't write \(a.str("type").ifEmpty("mov").uppercased())"])
                return nil
            }
            let out = free(a.str("out").ifEmpty(src.deletingPathExtension().path + " converted." + (a.str("type").ifEmpty("mov"))))
            exports[id] = Task { @MainActor in
                let progress = Task { @MainActor in
                    for await state in s.states(updateInterval: 0.3) {
                        if case .exporting(let p) = state { Host.emit("files.export", ["id": id, "value": p.fractionCompleted]) }
                    }
                }
                defer { progress.cancel(); exports[id] = nil }
                do {
                    try await s.export(to: url(out), as: type)
                    reply(a, ["path": out])
                } catch {
                    let cancelled = Task.isCancelled || error is CancellationError
                    if cancelled { try? FileManager.default.removeItem(atPath: out) }
                    reply(a, ["error": cancelled ? "Cancelled" : error.localizedDescription])
                }
            }
            return nil
        }
        on("files.export.cancel") { a in
            exports[a.str("id")]?.cancel()
            return nil
        }
    }
}
