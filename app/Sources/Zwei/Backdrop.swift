import AppKit

final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    /// Glass draws its active look, as in the key launcher, even when shown without taking focus (⌘Tab, toasts).
    @objc func _hasActiveAppearance() -> Bool { true }

    /// A borderless overlay drawn with the theme's surface, as the launcher is: toasts, Large Type, progress.
    static func overlay(level: NSWindow.Level, radius: CGFloat) -> HUDPanel {
        let p = HUDPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = level
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let b = Backdrop(frame: .zero, stabilizesGlass: true)
        b.radiusCap = radius
        p.contentView = b
        p.restyle()
        return p
    }

    var surface: Backdrop? { contentView as? Backdrop }

    /// Follow the current theme: surface, corner and shadow.
    func restyle() {
        let t = Theme.current
        surface?.apply(t)
        if hasShadow != t.shadow { hasShadow = t.shadow }
        invalidateShadow()
    }

    /// Replace what the surface shows.
    func show(_ view: NSView) {
        guard let surface else { return }
        surface.content.subviews.forEach { $0.removeFromSuperview() }
        view.frame = surface.bounds
        view.autoresizingMask = [.width, .height]
        surface.content.addSubview(view)
    }
}

final class Backdrop: NSView {
    let content = NSView()
    var onDrop: ((NSDraggingInfo) -> Bool)?
    private let stabilizesGlass: Bool

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { onDrop == nil ? [] : .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { onDrop?(sender) ?? false }
    private var surface: NSView?
    private var material = ""
    private var requestedRadius: CGFloat = 0

    override convenience init(frame: NSRect) {
        self.init(frame: frame, stabilizesGlass: false)
    }

    init(frame: NSRect, stabilizesGlass: Bool, within: Bool = false, theme: Theme = .current) {
        self.stabilizesGlass = stabilizesGlass
        self.within = within
        super.init(frame: frame)
        wantsLayer = true
        content.autoresizingMask = [.width, .height]
        apply(theme)
    }

    /// The colour laid over the material; resolve inside the surface's appearance.
    static func overlay(_ t: Theme) -> NSColor? {
        let bg = t.background ?? .windowBackgroundColor
        var overlay = t.material == "solid" || t.opacity <= 0 ? nil : bg.withAlphaComponent(bg.alphaComponent * t.opacity)
        if t.material == "blur", let tint = t.tint {
            overlay = overlay.map { $0.blended(withFraction: tint.alphaComponent, of: tint.withAlphaComponent(1)) ?? tint } ?? tint
        }
        return overlay
    }

    /// The appearance content takes so it keeps its contrast over a see-through surface.
    static func ink(_ t: Theme, in appearance: NSAppearance) -> NSAppearance? {
        guard t.material != "solid" else { return nil }
        var ink: NSAppearance?
        appearance.performAsCurrentDrawingAppearance { ink = overlay(t).flatMap(Theme.glassContentAppearance(over:)) }
        return ink
    }

    required init?(coder: NSCoder) { fatalError() }

    func corner(_ r: CGFloat) {
        requestedRadius = min(r, radiusCap)
        applyCorner()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyCorner()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyCorner()
    }

    override func layout() {
        super.layout()
        applyCorner()
    }

    /// Liquid Glass tints by size: short views come out denser and greyer. The glass keeps at least this
    /// height, reaching above the clipped bounds, so a one-line surface tints as a full one does.
    var glassFloor: CGFloat = 80 { didSet { if glassFloor != oldValue { applyCorner() } } }

    private func applyCorner() {
        if let g = surface as? NSGlassEffectView {
            let f = NSRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height, glassFloor))
            if g.frame != f { g.frame = f }
        }
        let r = shape == nil ? Theme.clampedRadius(requestedRadius, for: bounds.size) : 0
        let glass = surface as? NSGlassEffectView
        let surfaceRadius = glass?.cornerRadius ?? surface?.layer?.cornerRadius
        let changesLayer = layer.map { $0.cornerRadius != r } ?? false
        let changesSurface = surfaceRadius.map { $0 != r } ?? false
        guard changesLayer || changesSurface else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if changesLayer { layer?.cornerRadius = r }
        if changesSurface {
            if let glass { glass.cornerRadius = r }
            else { surface?.layer?.cornerRadius = r }
        }
    }

    func apply(_ t: Theme) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        theme = t
        appearance = t.appearance
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.clear.cgColor
        if material != t.material || surface == nil {
            material = t.material
            let editor = window?.firstResponder as? NSTextView
            let field = editor?.delegate as? NSView
            let range = editor?.selectedRange()
            content.removeFromSuperview()
            surface?.removeFromSuperview()
            let s = make(t)
            s.frame = bounds
            s.autoresizingMask = s is NSGlassEffectView ? [] : [.width, .height]
            addSubview(s)
            surface = s
            if let field, field.window != nil, window?.makeFirstResponder(field) == true, let range {
                (window?.firstResponder as? NSTextView)?.setSelectedRange(range)
            }
        }
        content.wantsLayer = true
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let bg = t.background ?? .windowBackgroundColor
            let overlay = Self.overlay(t)
            content.layer?.backgroundColor = overlay?.cgColor
            if stabilizesGlass {
                let ink = material == "solid" ? nil : overlay.flatMap(Theme.glassContentAppearance(over:))
                if content.appearance != ink { content.appearance = ink }
            }
            if let g = surface as? NSGlassEffectView {
                g.tintColor = t.tint
            } else if let v = surface as? NSVisualEffectView {
                v.material = effectiveAppearance.isDark ? .hudWindow : .popover
            } else if let s = surface {
                s.layer?.cornerCurve = .continuous
                s.layer?.masksToBounds = true
                if material == "solid" {
                    s.layer?.backgroundColor = bg.cgColor
                    // The window shadow already draws an edge; a border on top of it doubles it.
                    s.layer?.borderColor = t.line.cgColor
                    s.layer?.borderWidth = t.shadow || shape != nil ? 0 : 1 / (window?.backingScaleFactor ?? 2)
                }
            }
        }
        corner(min(t.radius, radiusCap))
    }

    private(set) var shape: CGPath?
    private var edge: CAShapeLayer?

    /// Clip to `path` in place of rounded corners. A hairline traces it only below the top `band`,
    /// where the shape leaves the menu bar, so it reads on LCDs and stays seamless against the notch.
    func outline(_ path: CGPath?, band: CGFloat = 0) {
        guard let layer else { return }
        let had = shape != nil
        shape = path
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let path else {
            layer.mask = nil
            edge?.removeFromSuperlayer()
            edge = nil
            if had, let theme { apply(theme) }
            return
        }
        let scale = window?.backingScaleFactor ?? 2
        let mask = layer.mask as? CAShapeLayer ?? CAShapeLayer()
        mask.frame = bounds
        mask.contentsScale = scale
        mask.path = path
        layer.mask = mask
        let e = edge ?? CAShapeLayer()
        if edge == nil {
            e.fillColor = nil
            e.zPosition = 1
            e.mask = CALayer()
            e.mask?.backgroundColor = NSColor.black.cgColor
            layer.addSublayer(e)
            edge = e
        }
        e.frame = bounds
        e.contentsScale = scale
        e.path = path
        e.lineWidth = 2 / scale
        effectiveAppearance.performAsCurrentDrawingAppearance { e.strokeColor = Theme.hairline.cgColor }
        e.mask?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - band - 1 / scale))
        if !had, let theme { apply(theme) }
    }

    /// The largest corner radius this surface takes from the theme.
    var radiusCap: CGFloat = .infinity

    private func make(_ t: Theme) -> NSView {
        content.frame = bounds
        switch t.material {
        case "blur":
            let v = NSVisualEffectView()
            v.blendingMode = within ? .withinWindow : .behindWindow
            v.state = .active
            v.wantsLayer = true
            v.addSubview(content)
            return v
        case "solid":
            let v = NSView()
            v.wantsLayer = true
            v.addSubview(content)
            return v
        default:
            let g: NSGlassEffectView = stabilizesGlass ? NSGlassEffectView() : HoverGlass()
            g.style = t.material == "clear" ? .clear : .regular
            g.contentView = content
            return g
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard !applying, let t = theme, material == "solid" || material == "blur" || t.opacity > 0 else { return }
        applying = true
        apply(t)
        applying = false
    }

    private var theme: Theme?
    private var applying = false
    /// Blur what is inside the window rather than behind it, for previews.
    var within = false { didSet { material = "" } }
}
