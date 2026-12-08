import AppKit
import ImageIO
import PDFKit
import QuickLookThumbnailing
import ScreenCaptureKit
import UniformTypeIdentifiers
import Vision

/// Images (ImageIO), OCR (Vision), thumbnails (QuickLook), PDFs (PDFKit) and screen capture (ScreenCaptureKit).
enum Media {
    static func source(_ p: String) throws -> CGImageSource {
        guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { throw Fail("can't read an image at \(p)") }
        return s
    }

    static func load(_ p: String, max: Int = 0) throws -> CGImage {
        let s = try source(p)
        var o: [CFString: Any] = [kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceCreateThumbnailFromImageAlways: true]
        if max > 0 { o[kCGImageSourceThumbnailMaxPixelSize] = max }
        else if let props = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] {
            o[kCGImageSourceThumbnailMaxPixelSize] = Swift.max(props[kCGImagePropertyPixelWidth] as? Int ?? 0, props[kCGImagePropertyPixelHeight] as? Int ?? 0)
        }
        guard let img = CGImageSourceCreateThumbnailAtIndex(s, 0, o as CFDictionary) else { throw Fail("can't decode \(p)") }
        return img
    }

    static func type(_ out: String, _ fmt: String) -> UTType {
        let ext = fmt.isEmpty ? (out as NSString).pathExtension.lowercased() : fmt.lowercased()
        return UTType(filenameExtension: ext == "jpg" ? "jpeg" : ext) ?? .png
    }

    static func save(_ img: CGImage, _ out: String, fmt: String = "", quality: Double = 0.9) throws -> String {
        let t = type(out, fmt)
        try? FileManager.default.createDirectory(atPath: (out as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, t.identifier as CFString, 1, nil) else {
            throw Fail("can't write \(t.preferredFilenameExtension ?? "that format") to \(out)")
        }
        CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(d) else { throw Fail("can't write \(out)") }
        return out
    }

    static func draw(_ w: Int, _ h: Int, _ body: (CGContext) -> Void) throws -> CGImage {
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Fail("image too large") }
        c.interpolationQuality = .high
        body(c)
        guard let img = c.makeImage() else { throw Fail("can't render") }
        return img
    }

    static func tmp(_ ext: String) -> String {
        NSTemporaryDirectory() + "zwei-\(UUID().uuidString.prefix(8)).\(ext)"
    }

    /// Crop (top-left origin), rotate by quarter turns, then scale to `w`×`h`, `max` or `scale`.
    static func render(_ a: [String: Any]) throws -> Any? {
        let p = a.path("path")
        let crop = a.dict("crop"), rot = ((a.int("rotate") % 360) + 360) % 360
        let w = a.int("w"), h = a.int("h"), mx = a.int("max")
        let fast = crop.isEmpty && rot == 0 && w == 0 && h == 0 && mx > 0
        var img = try load(p, max: fast ? mx : 0)
        if !crop.isEmpty {
            let r = CGRect(x: crop.num("x"), y: crop.num("y"), width: crop.num("w", Double(img.width)), height: crop.num("h", Double(img.height)))
            guard let c = img.cropping(to: r.integral) else { throw Fail("crop is outside the image") }
            img = c
        }
        if rot != 0 {
            let swap = rot == 90 || rot == 270
            let (iw, ih) = (img.width, img.height)
            let src = img
            img = try draw(swap ? ih : iw, swap ? iw : ih) { c in
                c.translateBy(x: CGFloat(swap ? ih : iw) / 2, y: CGFloat(swap ? iw : ih) / 2)
                c.rotate(by: -CGFloat(rot) * .pi / 180)
                c.draw(src, in: CGRect(x: -iw / 2, y: -ih / 2, width: iw, height: ih))
            }
        }
        var tw = Double(img.width), th = Double(img.height)
        let s = a.num("scale", 0)
        if s > 0 { tw *= s; th *= s }
        if w > 0 && h > 0 { tw = Double(w); th = Double(h) }
        else if w > 0 { th = th * Double(w) / tw; tw = Double(w) }
        else if h > 0 { tw = tw * Double(h) / th; th = Double(h) }
        if mx > 0, !fast, Swift.max(tw, th) > Double(mx) { let f = Double(mx) / Swift.max(tw, th); tw *= f; th *= f }
        guard tw.isFinite, th.isFinite, tw >= 1, th >= 1, tw <= 32_768, th <= 32_768 else { throw Fail("size out of range: use 1 to 32768 pixels") }
        let (fw, fh) = (Int(tw.rounded()), Int(th.rounded()))
        if fw != img.width || fh != img.height {
            let src = img
            img = try draw(Swift.max(1, fw), Swift.max(1, fh)) { $0.draw(src, in: CGRect(x: 0, y: 0, width: fw, height: fh)) }
        }
        let fmt = a.str("format")
        let out = a["out"] as? String ?? tmp(fmt.isEmpty ? "png" : fmt)
        return ["path": try save(img, (out as NSString).expandingTildeInPath, fmt: fmt, quality: a.num("quality", 0.9)), "w": img.width, "h": img.height]
    }

    static func info(_ p: String) throws -> Any? {
        let s = try source(p)
        let props = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] ?? [:]
        var w = props[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let o = props[kCGImagePropertyOrientation] as? Int ?? 1
        if o >= 5 { swap(&w, &h) }
        var d: [String: Any] = ["w": w, "h": h, "frames": CGImageSourceGetCount(s), "alpha": props[kCGImagePropertyHasAlpha] as? Bool ?? false]
        if let t = CGImageSourceGetType(s) as String?, let u = UTType(t) { d["type"] = u.preferredFilenameExtension ?? t }
        if let dpi = props[kCGImagePropertyDPIWidth] as? Double { d["dpi"] = dpi }
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any], let t = exif[kCGImagePropertyExifDateTimeOriginal] as? String { d["taken"] = t }
        if let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any], let lat = gps[kCGImagePropertyGPSLatitude] as? Double,
           let lon = gps[kCGImagePropertyGPSLongitude] as? Double {
            d["lat"] = (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S" ? -lat : lat
            d["lon"] = (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W" ? -lon : lon
        }
        return d
    }

    static func ocr(_ img: CGImage, _ a: [String: Any]) throws -> Any? {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = a.bool("fast") ? .fast : .accurate
        req.usesLanguageCorrection = !a.bool("fast")
        if let l = a["langs"] as? [String], !l.isEmpty { req.recognitionLanguages = l } else { req.automaticallyDetectsLanguage = true }
        try VNImageRequestHandler(cgImage: img).perform([req])
        let obs = req.results ?? []
        if a.bool("boxes") {
            let (w, h) = (Double(img.width), Double(img.height))
            return obs.compactMap { o -> [String: Any]? in
                guard let c = o.topCandidates(1).first else { return nil }
                let b = o.boundingBox
                return ["text": c.string, "conf": c.confidence,
                        "x": b.minX * w, "y": (1 - b.maxY) * h, "w": b.width * w, "h": b.height * h]
            }
        }
        return ["text": obs.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")]
    }

    /// Dominant colours: a 5-bit-per-channel histogram of a 64-pixel thumbnail.
    static func colors(_ p: String, _ n: Int) throws -> Any? {
        let img = try load(p, max: 64)
        let (w, h) = (img.width, img.height)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Fail("can't read pixels") }
        c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        var bins: [Int: (Int, Int, Int, Int)] = [:]
        for i in stride(from: 0, to: px.count, by: 4) where px[i + 3] > 128 {
            let (r, g, b) = (Int(px[i]), Int(px[i + 1]), Int(px[i + 2]))
            let k = (r >> 3) << 10 | (g >> 3) << 5 | (b >> 3)
            let e = bins[k] ?? (0, 0, 0, 0)
            bins[k] = (e.0 + r, e.1 + g, e.2 + b, e.3 + 1)
        }
        let total = Double(bins.values.reduce(0) { $0 + $1.3 })
        var out: [[String: Any]] = []
        var picked: [(Int, Int, Int)] = []
        for (_, v) in bins.sorted(by: { $0.value.3 > $1.value.3 }) {
            let rgb = (v.0 / v.3, v.1 / v.3, v.2 / v.3)
            if picked.contains(where: { abs($0.0 - rgb.0) + abs($0.1 - rgb.1) + abs($0.2 - rgb.2) < 60 }) { continue }
            picked.append(rgb)
            out.append(["hex": String(format: "#%02X%02X%02X", rgb.0, rgb.1, rgb.2), "share": Double(v.3) / Swift.max(1, total)])
            if out.count >= n { break }
        }
        return out
    }

    static func thumb(_ a: [String: Any], _ done: @escaping (Any?) -> Void) {
        let size = a.num("size", 256)
        let out = (a["out"] as? String).map { ($0 as NSString).expandingTildeInPath } ?? tmp("png")
        let req = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: a.path("path")), size: CGSize(width: size, height: size),
                                               scale: a.num("scale", 2), representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { r, err in
            guard let img = r?.cgImage else { return done(["_err": err?.localizedDescription ?? "no thumbnail"]) }
            done((try? save(img, out)).map { ["path": $0, "w": img.width, "h": img.height] } ?? ["_err": "can't write \(out)"])
        }
    }

    static func pdf(_ p: String) throws -> PDFDocument {
        guard let d = PDFDocument(url: URL(fileURLWithPath: p)) else { throw Fail("can't open a PDF at \(p)") }
        if d.isLocked { throw Fail("\(p) is locked with a password") }
        return d
    }

    static func range(_ a: [String: Any], _ n: Int) -> ClosedRange<Int> {
        let from = Swift.max(1, a.int("from", 1)), to = Swift.min(n, a.int("to", n))
        return from...Swift.max(from, to)
    }

    static func capture(_ a: [String: Any], _ done: @escaping (Any?) -> Void) {
        guard CGPreflightScreenCaptureAccess() else { return done(["_err": "Needs Screen Recording access"]) }
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                let cfg = SCStreamConfiguration()
                let filter: SCContentFilter
                var rect = CGRect.null
                if let wid = a["window"] as? NSNumber {
                    guard let w = content.windows.first(where: { $0.windowID == wid.uint32Value }) else { throw Fail("no window \(wid)") }
                    filter = SCContentFilter(desktopIndependentWindow: w)
                    rect = CGRect(origin: .zero, size: w.frame.size)
                } else {
                    let idx = Swift.max(0, a.int("display", 1) - 1)
                    guard idx < content.displays.count else { throw Fail("no display \(idx + 1)") }
                    let d = content.displays[idx]
                    let me = content.applications.filter { $0.processID == getpid() }
                    filter = SCContentFilter(display: d, excludingApplications: me, exceptingWindows: [])
                    rect = CGRect(x: 0, y: 0, width: d.width, height: d.height)
                    let r = a.dict("rect")
                    if !r.isEmpty {
                        rect = CGRect(x: r.num("x"), y: r.num("y"), width: r.num("w"), height: r.num("h"))
                        cfg.sourceRect = rect
                    }
                }
                let scale = CGFloat(filter.pointPixelScale)
                guard rect.width.isFinite, rect.height.isFinite, rect.width >= 1, rect.height >= 1,
                      rect.width * scale <= 32_768, rect.height * scale <= 32_768 else { throw Fail("rect out of range") }
                cfg.width = Int(rect.width * scale)
                cfg.height = Int(rect.height * scale)
                cfg.showsCursor = a.bool("cursor")
                cfg.captureResolution = .best
                let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
                if a.bool("clip") {
                    await MainActor.run {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.writeObjects([NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))])
                    }
                    return done(true)
                }
                let out = (a["out"] as? String).map { ($0 as NSString).expandingTildeInPath } ?? tmp("png")
                done(["path": try save(img, out), "w": img.width, "h": img.height])
            } catch {
                done(["_err": (error as? Fail)?.msg ?? error.localizedDescription])
            }
        }
    }

    static func install() {
        Host.async("img.info") { a in try info(a.path("path")) }
        Host.async("img.render") { a in try render(a) }
        Host.async("img.colors") { a in try colors(a.path("path"), a.int("n", 5)) }
        Host.async("img.ocr") { a in try ocr(try load(a.path("path"), max: a.int("max", 0)), a) }
        Host.on("img.thumb") { a in
            thumb(a) { v in DispatchQueue.main.async { Host.reply(a, v) } }
            return nil
        }
        Host.on("screen.capture") { a in
            capture(a) { v in DispatchQueue.main.async { Host.reply(a, v) } }
            return nil
        }
        Host.async("pdf.info") { a in
            let d = try pdf(a.path("path"))
            let at = d.documentAttributes ?? [:]
            var o: [String: Any] = ["pages": d.pageCount, "encrypted": d.isEncrypted]
            for (k, n) in [(PDFDocumentAttribute.titleAttribute, "title"), (.authorAttribute, "author"), (.subjectAttribute, "subject"),
                           (.creatorAttribute, "creator")] {
                if let v = at[k] as? String, !v.isEmpty { o[n] = v }
            }
            if let p = d.page(at: 0) { let b = p.bounds(for: .mediaBox); o["w"] = b.width; o["h"] = b.height }
            return o
        }
        Host.async("pdf.text") { a in
            let d = try pdf(a.path("path"))
            guard d.pageCount > 0 else { return "" }
            if a.bool("pages") { return range(a, d.pageCount).map { d.page(at: $0 - 1)?.string ?? "" } }
            return range(a, d.pageCount).compactMap { d.page(at: $0 - 1)?.string }.joined(separator: "\n\n")
        }
        Host.async("pdf.merge") { a in
            let out = PDFDocument()
            for p in a["paths"] as? [String] ?? [] {
                let d = try pdf((p as NSString).expandingTildeInPath)
                for i in 0..<d.pageCount { if let pg = d.page(at: i) { out.insert(pg, at: out.pageCount) } }
            }
            let dst = a.path("out")
            guard out.write(to: URL(fileURLWithPath: dst)) else { throw Fail("can't write \(dst)") }
            return dst
        }
        Host.async("pdf.split") { a in
            let d = try pdf(a.path("path"))
            let dir = a.path("dir"), stem = ((a.path("path") as NSString).lastPathComponent as NSString).deletingPathExtension
            let every = Swift.max(1, a.int("every", 1))
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            var outs: [String] = []
            for start in stride(from: 0, to: d.pageCount, by: every) {
                let part = PDFDocument()
                for i in start..<Swift.min(d.pageCount, start + every) { if let pg = d.page(at: i) { part.insert(pg, at: part.pageCount) } }
                let p = "\(dir)/\(stem)-\(start + 1).pdf"
                guard part.write(to: URL(fileURLWithPath: p)) else { throw Fail("can't write \(p)") }
                outs.append(p)
            }
            return outs
        }
        Host.async("pdf.thumb") { a in
            let d = try pdf(a.path("path"))
            guard let pg = d.page(at: Swift.max(0, a.int("page", 1) - 1)) else { throw Fail("no such page") }
            let size = a.num("size", 512)
            let ns = pg.thumbnail(of: NSSize(width: size, height: size), for: .mediaBox)
            guard let img = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw Fail("can't render page") }
            let out = (a["out"] as? String).map { ($0 as NSString).expandingTildeInPath } ?? tmp("png")
            return ["path": try save(img, out), "w": img.width, "h": img.height]
        }
    }
}
