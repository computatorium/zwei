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
    private let cancel = NSButton()
    private var started = Date()

    init(id: String) {
        self.id = id
        panel = HUDPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let glass = HoverGlass()
        glass.cornerRadius = 20
        let box = NSView()
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.lineBreakMode = .byTruncatingMiddle
        detail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle
        bar.style = .bar
        bar.controlSize = .small
        bar.minValue = 0
        bar.maxValue = 1
        cancel.bezelStyle = .circular
        cancel.isBordered = false
        cancel.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Cancel")?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .regular).applying(.init(hierarchicalColor: .secondaryLabelColor)))
        cancel.target = self
        cancel.action = #selector(stop)
        cancel.toolTip = "Cancel"
        for v in [label, detail, bar, cancel] as [NSView] { box.addSubview(v) }
        let w: CGFloat = 360, h: CGFloat = 74
        label.frame = NSRect(x: 18, y: 44, width: w - 64, height: 18)
        bar.frame = NSRect(x: 18, y: 28, width: w - 64, height: 12)
        detail.frame = NSRect(x: 18, y: 9, width: w - 64, height: 15)
        cancel.frame = NSRect(x: w - 40, y: 24, width: 26, height: 26)
        glass.contentView = box
        panel.contentView = glass
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? .zero
        let offset = CGFloat(ProgressHUD.shown.count) * (h + 10)
        panel.setFrame(NSRect(x: area.maxX - w - 18, y: area.maxY - h - 18 - offset, width: w, height: h), display: true)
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
    private static var exports: [String: AVAssetExportSession] = [:]

    static func work(_ a: [String: Any], _ body: @escaping () throws -> Any?) {
        DispatchQueue.global(qos: .userInitiated).async {
            let out: Any?
            do { out = try body() } catch { out = ["error": error.localizedDescription] }
            DispatchQueue.main.async { reply(a, out) }
        }
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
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
                let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
                out.append(["name": name, "path": app.path, "default": app == def])
            }
            let head = out.prefix(1)
            return Array(head) + out.dropFirst().sorted { ($0["name"] as! String).localizedStandardCompare($1["name"] as! String) == .orderedAscending }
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
            let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
            if AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, a.bool("ask")) != noErr { return ["error": "denied"] }
            let script = verb == "info" ? "tell application \"Finder\"\nactivate\nrepeat with f in {\(list)}\nopen information window of (f as alias)\nend repeat\nend tell"
                : "tell application \"Finder\" to delete {\(list)}"
            var err: NSDictionary?
            NSAppleScript(source: script)?.executeAndReturnError(&err)
            if let err { return ["error": err[NSAppleScript.errorMessage] as? String ?? "Finder refused"] }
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
                guard let s = CGImageSourceCreateWithURL(src as CFURL, nil) else { throw Failure("Can't read this image") }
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
                guard let img else { throw Failure("Can't decode this image") }
                let base = src.deletingPathExtension().path + (maxPx > 0 ? " \(maxPx)px" : "")
                let out = free(a.str("out").ifEmpty(base + "." + ext))
                guard let d = CGImageDestinationCreateWithURL(url(out) as CFURL, type.identifier as CFString, 1, nil) else { throw Failure("Can't write \(ext.uppercased())") }
                var props = (CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any]) ?? [:]
                props[kCGImageDestinationLossyCompressionQuality] = a.num("quality", 0.85)
                if maxPx > 0 { props[kCGImagePropertyOrientation] = 1 }
                CGImageDestinationAddImage(d, img, props as CFDictionary)
                guard CGImageDestinationFinalize(d) else { throw Failure("Couldn't save the image") }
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
                guard let r = req.results?.first else { throw Failure("No subject found") }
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
                guard let first = paths.first else { throw Failure("No PDF") }
                switch a.str("op") {
                case "combine":
                    let out = PDFDocument()
                    for p in paths {
                        if let d = PDFDocument(url: url(p)) {
                            for i in 0..<d.pageCount { if let pg = d.page(at: i) { out.insert(pg, at: out.pageCount) } }
                        } else if let img = NSImage(contentsOf: url(p)), let pg = PDFPage(image: img) {
                            out.insert(pg, at: out.pageCount)
                        } else { throw Failure("Can't read \((p as NSString).lastPathComponent)") }
                    }
                    let dest = free(a.str("out").ifEmpty(url(first).deletingLastPathComponent().appendingPathComponent("Combined.pdf").path))
                    guard out.write(to: url(dest)) else { throw Failure("Couldn't save the PDF") }
                    return ["path": dest, "pages": out.pageCount]
                case "extract":
                    guard let d = PDFDocument(url: url(first)) else { throw Failure("Can't read this PDF") }
                    var pages: [Int] = []
                    for part in a.str("pages").split(separator: ",") {
                        let r = part.split(separator: "-").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                        if r.count == 2 { pages += Array(min(r[0], r[1])...max(r[0], r[1])) } else if let n = r.first { pages.append(n) }
                    }
                    pages = pages.filter { $0 >= 1 && $0 <= d.pageCount }
                    guard !pages.isEmpty else { throw Failure("No pages in 1–\(d.pageCount)") }
                    let out = PDFDocument()
                    for p in pages { if let pg = d.page(at: p - 1)?.copy() as? PDFPage { out.insert(pg, at: out.pageCount) } }
                    let dest = free(url(first).deletingPathExtension().path + " (pages \(a.str("pages").replacingOccurrences(of: " ", with: ""))).pdf")
                    guard out.write(to: url(dest)) else { throw Failure("Couldn't save the PDF") }
                    return ["path": dest, "pages": out.pageCount]
                case "compress":
                    guard let d = PDFDocument(url: url(first)) else { throw Failure("Can't read this PDF") }
                    let dest = free(url(first).deletingPathExtension().path + " compressed.pdf")
                    let filter = QuartzFilter(url: URL(fileURLWithPath: "/System/Library/Filters/Reduce File Size.qfilter"))
                    guard d.write(to: url(dest), withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter as Any]) else { throw Failure("Couldn't save the PDF") }
                    let before = (try? FileManager.default.attributesOfItem(atPath: url(first).path)[.size] as? Int) ?? 0
                    let after = (try? FileManager.default.attributesOfItem(atPath: dest)[.size] as? Int) ?? 0
                    if after >= before { try? FileManager.default.removeItem(atPath: dest); throw Failure("This PDF is already compact") }
                    return ["path": dest, "before": before, "after": after]
                default: throw Failure("Unknown PDF operation")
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
            let out = free(a.str("out").ifEmpty(src.deletingPathExtension().path + " converted." + (a.str("type").ifEmpty("mov"))))
            s.outputURL = url(out)
            s.outputFileType = type
            exports[id] = s
            let timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { _ in Host.emit("files.export", ["id": id, "value": Double(s.progress)]) }
            s.exportAsynchronously {
                DispatchQueue.main.async {
                    timer.invalidate()
                    exports[id] = nil
                    switch s.status {
                    case .completed: reply(a, ["path": out])
                    case .cancelled: try? FileManager.default.removeItem(atPath: out); reply(a, ["error": "Cancelled"])
                    default: reply(a, ["error": s.error?.localizedDescription ?? "Export failed"])
                    }
                }
            }
            return nil
        }
        on("files.export.cancel") { a in
            exports[a.str("id")]?.cancelExport()
            return nil
        }
    }
}
