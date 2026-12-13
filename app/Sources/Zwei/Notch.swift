import AppKit

/// Read from the screen itself, so every model, scaling and external display gets its own numbers.
struct TopEdge {
    let frame: NSRect
    /// The menu bar strip: the safe-area inset under a notch, the reserved strip otherwise.
    let bar: CGFloat
    /// The camera housing in screen coordinates, nil on screens without one.
    let notch: NSRect?
    let scale: CGFloat

    /// Above the menu bar, status items and menu bar managers' bars and tints (Ice, Bartender sit at status levels),
    /// below pop-up menus so the launcher's own menus still open over it.
    static let level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)

    /// Menu bar managers that open their own bar when the pointer rests in the menu bar, and the setting to change.
    static let managers: [(id: String, note: String)] = [
        ("com.jordanbaird.Ice", "Ice is running: if its bar opens under Zwei, turn off Show on Hover in Ice Settings ▸ General."),
        ("com.surteesstudios.Bartender", "Bartender is running: if its items open under Zwei, turn off showing them on hover in Bartender's settings."),
    ]

    /// Says once per manager what to expect with a top-edge layout.
    static func noteManagers() {
        let d = UserDefaults.standard
        for m in managers where !d.bool(forKey: "notch.noted." + m.id)
            && !NSRunningApplication.runningApplications(withBundleIdentifier: m.id).isEmpty {
            d.set(true, forKey: "notch.noted." + m.id)
            Toast.show(m.note, kind: "warn", secs: 6)
            return
        }
    }

    init(_ s: NSScreen) {
        frame = s.frame
        scale = max(1, s.backingScaleFactor)
        let px = { [scale] (v: CGFloat) in (v * scale).rounded(.up) / scale }
        let reserved = frame.maxY - s.visibleFrame.maxY
        let inset = s.safeAreaInsets.top
        // The menu bar can be a point taller than the housing: the strip covers both, so no sliver shows.
        let system = max(NSStatusBar.system.thickness, NSApp.mainMenu?.menuBarHeight ?? 0)
        if inset > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            let x0 = px(frame.minX + l.width), x1 = frame.maxX - px(r.width)
            notch = x1 > x0 ? NSRect(x: x0, y: frame.maxY - px(inset), width: x1 - x0, height: px(inset)) : nil
            bar = px(max(inset, reserved, l.height, r.height))
        } else {
            notch = nil
            // An auto-hidden menu bar reserves nothing; it is as tall as the system bar when it shows.
            bar = px(reserved > 0 ? reserved : system)
        }
    }

    func px(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
    var mid: CGFloat { notch?.midX ?? frame.midX }
    /// The concave flare where a shape meets the top edge.
    var shoulder: CGFloat { px(bar / 5) }
    /// Corner of the housing, from its height: macOS doesn't report it.
    var housing: CGFloat { px((notch?.height ?? bar) * 0.3) }
    /// Where a shape grows from and retracts into: the notch down to the menu bar line, or a stand-in at the top centre.
    var seed: NSRect {
        let w = notch?.width ?? px(bar * 5)
        return NSRect(x: notch?.minX ?? px(frame.midX - w / 2), y: frame.maxY - bar, width: w, height: bar)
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

    /// The island: a column the notch's width fills the housing down to the menu bar line `band`; the body
    /// hangs from that line, its fillets tangent to the column's sides and shoulders `s` flaring into the line.
    /// Without a column (no notch) the body hangs from the line alone.
    static func island(_ size: CGSize, column x0: CGFloat, _ c: CGFloat, band: CGFloat, fillet f: CGFloat, shoulder s: CGFloat,
                       radius r: CGFloat) -> CGPath {
        let w = size.width, h = size.height, yb = h - band
        let c = min(c, w)
        guard yb > 0, w > c + 1 else {
            return c > 0 ? path(CGSize(width: w, height: h), shoulder: 0, radius: r) : CGMutablePath()
        }
        let x0 = max(0, min(x0, w - c)), x1 = x0 + c
        let s = max(0, min(s, w / 4, yb / 2))
        let r = max(0, min(r, (w - 2 * s) / 2, yb - s))
        let f = c > 0 ? max(0, min(f, x0 - s, w - s - x1, yb - s)) : 0
        let p = CGMutablePath()
        func corner(_ a: CGPoint, _ b: CGPoint, _ k: CGFloat) {
            if k > 0 { p.addArc(tangent1End: a, tangent2End: b, radius: k) } else { p.addLine(to: a) }
        }
        if c > 0 {
            p.move(to: CGPoint(x: x0, y: h))
            p.addLine(to: CGPoint(x: x1, y: h))
            corner(CGPoint(x: x1, y: yb), CGPoint(x: w, y: yb), f)
        } else {
            p.move(to: CGPoint(x: w / 2, y: yb))
        }
        p.addLine(to: CGPoint(x: w, y: yb))
        corner(CGPoint(x: w - s, y: yb), CGPoint(x: w - s, y: 0), s)
        corner(CGPoint(x: w - s, y: 0), CGPoint(x: s, y: 0), r)
        corner(CGPoint(x: s, y: 0), CGPoint(x: s, y: yb), r)
        corner(CGPoint(x: s, y: yb), CGPoint(x: 0, y: yb), s)
        if c > 0 {
            corner(CGPoint(x: x0, y: yb), CGPoint(x: x0, y: h), f)
        }
        p.closeSubpath()
        return p
    }
}

extension Theme {
    static let topModes: Set = ["menubar", "island", "wings"]
    /// "menubar", "island" or "wings" when the launcher lives at the top edge, else "".
    var topMode: String { Self.topModes.contains(layout) ? layout : "" }

    /// The launcher in a notch layout: true black, so it joins the housing without a seam. The theme keeps its
    /// type, accent and selection; colours that wouldn't read on black fall back to the system's.
    var joinedNotch: Theme {
        func reads(_ c: NSColor, _ k: CGFloat) -> Bool { Self.contrast(c, .black) >= k }
        var t = self
        t.material = "solid"
        t.scheme = "dark"
        t.background = .black
        t.opacity = 1
        t.tint = nil
        t.shadow = false
        if !reads(text, 4.5) { t.text = .labelColor; t.faint = .tertiaryLabelColor }
        if !reads(dim, 3) { t.dim = Self.dimDefault }
        if !reads(line, 1.4) { t.line = Self.hairline; t.hair = t.line }
        if let c = custom, !reads(c, 3) { t.custom = nil; t.accent = .controlAccentColor }
        if let c = selectionColor, !reads(c, 1.6) { t.selectionColor = nil }
        t.onAccent = selectionText ?? t.accentInk
        return t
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
