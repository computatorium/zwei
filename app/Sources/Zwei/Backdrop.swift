import AppKit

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

    init(frame: NSRect, stabilizesGlass: Bool) {
        self.stabilizesGlass = stabilizesGlass
        super.init(frame: frame)
        wantsLayer = true
        content.autoresizingMask = [.width, .height]
        apply(Theme.current)
    }

    required init?(coder: NSCoder) { fatalError() }

    func corner(_ r: CGFloat) {
        requestedRadius = r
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

    private func applyCorner() {
        let r = Theme.clampedRadius(requestedRadius, for: bounds.size)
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
            s.autoresizingMask = [.width, .height]
            addSubview(s)
            surface = s
            if let field, field.window != nil, window?.makeFirstResponder(field) == true, let range {
                (window?.firstResponder as? NSTextView)?.setSelectedRange(range)
            }
        }
        content.wantsLayer = true
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let bg = t.background ?? .windowBackgroundColor
            let overlay = material == "solid" || t.opacity <= 0 ? nil : bg.withAlphaComponent(bg.alphaComponent * t.opacity)
            content.layer?.backgroundColor = overlay?.cgColor
            if stabilizesGlass {
                let ink = surface is NSGlassEffectView ? overlay.flatMap(Theme.glassContentAppearance(over:)) : nil
                if content.appearance != ink { content.appearance = ink }
            }
            if let g = surface as? NSGlassEffectView {
                g.tintColor = t.tint
            } else if let s = surface {
                s.layer?.cornerCurve = .continuous
                s.layer?.masksToBounds = true
                if material == "solid" {
                    s.layer?.backgroundColor = bg.cgColor
                    s.layer?.borderColor = t.line.cgColor
                    s.layer?.borderWidth = 1
                }
            }
        }
        corner(t.radius)
    }

    private func make(_ t: Theme) -> NSView {
        content.frame = bounds
        switch t.material {
        case "blur":
            let v = NSVisualEffectView()
            v.material = .hudWindow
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
        guard !applying, let t = theme, material == "solid" || t.opacity > 0 else { return }
        applying = true
        apply(t)
        applying = false
    }

    private var theme: Theme?
    private var applying = false
    /// Blur what is inside the window rather than behind it, for previews.
    var within = false { didSet { material = "" } }
}
