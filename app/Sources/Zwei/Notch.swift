import AppKit

/// Read from the screen itself, so every model, scaling and external display gets its own numbers.
struct TopEdge {
    let frame: NSRect
    /// The menu bar strip: the safe-area inset under a notch, the reserved strip otherwise.
    let bar: CGFloat
    /// The camera housing in screen coordinates, nil on screens without one.
    let notch: NSRect?
    let scale: CGFloat

    static let level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)

    init(_ s: NSScreen) {
        frame = s.frame
        scale = max(1, s.backingScaleFactor)
        let px = { [scale] (v: CGFloat) in (v * scale).rounded() / scale }
        let reserved = frame.maxY - s.visibleFrame.maxY
        let inset = s.safeAreaInsets.top
        if inset > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            let x0 = px(frame.minX + l.width), x1 = px(frame.maxX - r.width)
            notch = x1 > x0 ? NSRect(x: x0, y: frame.maxY - px(inset), width: x1 - x0, height: px(inset)) : nil
            bar = px(inset)
        } else {
            notch = nil
            // An auto-hidden menu bar reserves nothing; it is as tall as the system bar when it shows.
            bar = px(reserved > 0 ? reserved : max(NSStatusBar.system.thickness, NSApp.mainMenu?.menuBarHeight ?? 0))
        }
    }

    func px(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
    var mid: CGFloat { notch?.midX ?? frame.midX }
    /// The concave flare where a shape meets the top edge.
    var shoulder: CGFloat { px(bar / 5) }
    /// Corner of the housing, from its height: macOS doesn't report it.
    var housing: CGFloat { px(bar * 0.3) }
    /// Where a shape grows from and retracts into: the notch, or a short stand-in at the top centre.
    var seed: NSRect {
        notch ?? NSRect(x: px(frame.midX - bar * 2.5), y: frame.maxY - bar, width: px(bar * 5), height: bar)
    }
}

enum TopShape {
    /// Hangs from the top edge: concave shoulders `s` flare into it, the lower corners round by `r`.
    static func path(_ size: CGSize, shoulder s: CGFloat, radius r: CGFloat) -> CGPath {
        let w = size.width, h = size.height
        let s = max(0, min(s, w / 4, h / 2))
        let r = max(0, min(r, (w - 2 * s) / 2, h - s))
        let p = CGMutablePath()
        func corner(_ a: CGPoint, _ b: CGPoint, _ k: CGFloat) {
            if k > 0 { p.addArc(tangent1End: a, tangent2End: b, radius: k) } else { p.addLine(to: a) }
        }
        p.move(to: CGPoint(x: 0, y: h))
        p.addLine(to: CGPoint(x: w, y: h))
        corner(CGPoint(x: w - s, y: h), CGPoint(x: w - s, y: 0), s)
        corner(CGPoint(x: w - s, y: 0), CGPoint(x: s, y: 0), r)
        corner(CGPoint(x: s, y: 0), CGPoint(x: s, y: h), r)
        corner(CGPoint(x: s, y: h), CGPoint(x: 0, y: h), s)
        p.closeSubpath()
        return p
    }
}

extension Theme {
    static let topModes: Set = ["menubar", "island", "wings"]
    /// "menubar", "island" or "wings" when the launcher lives at the top edge, else "".
    var topMode: String { Self.topModes.contains(layout) ? layout : "" }

    /// Notch layouts are true black so they join the housing without a seam; the theme keeps its type,
    /// accent and selection, and colours that wouldn't read on black fall back to the system's.
    mutating func joinNotch() {
        func reads(_ c: NSColor, _ k: CGFloat) -> Bool { (Self.lum(c) + 0.05) / 0.05 >= k }
        material = "solid"
        scheme = "dark"
        background = .black
        opacity = 1
        tint = nil
        shadow = false
        if !reads(text, 4.5) { text = .labelColor; faint = .tertiaryLabelColor }
        if !reads(dim, 3) { dim = Self.dimDefault }
        if !reads(line, 1.4) { line = Self.hairline; hair = line }
        if let c = custom, !reads(c, 3) { custom = nil; accent = .controlAccentColor }
        if let c = selectionColor, !reads(c, 1.6) { selectionColor = nil }
    }

    /// Type and icons sized for a strip `band` points tall, as the menu bar sizes its own.
    func fitted(to band: CGFloat) -> Theme {
        var t = self
        t.querySize = min(querySize, max(13, (band * 0.45).rounded()))
        t.fontSize = min(fontSize, max(13, (band * 0.4).rounded()))
        t.subtitleSize = min(subtitleSize, max(11, t.fontSize - 2))
        t.iconSize = min(iconSize, max(14, (band * 0.55).rounded()))
        t.padding = min(padding, 12)
        t.rowHeight = band
        return t
    }
}
