//! Shared metrics and drawing for Zwei-drawn surfaces: spacing, radii, type, pixel snapping, rows, headers, chips.
import AppKit

enum UI {
    /// 4-point grid.
    enum Space {
        static let xxs: CGFloat = 2, xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 24
    }

    enum Radius {
        static let chip: CGFloat = 5, control: CGFloat = 8, tile: CGFloat = 10, card: CGFloat = 12, block: CGFloat = 14, hud: CGFloat = 23
    }

    /// Type ramp in points; draw through `Theme.font` so the theme's face and mono apply.
    enum Size {
        static let caption: CGFloat = 11, footnote: CGFloat = 12, body: CGFloat = 13, callout: CGFloat = 14, title: CGFloat = 17
    }

    /// The backing scale a view draws at; the deepest attached screen before it has a window.
    static func scale(_ v: NSView?) -> CGFloat {
        v?.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    static func snap(_ x: CGFloat, _ scale: CGFloat) -> CGFloat { (x * scale).rounded() / scale }

    /// Monospaced digits in any face, for counters and line numbers.
    static func digits(_ f: NSFont) -> NSFont {
        let d = f.fontDescriptor.addingAttributes([.featureSettings: [[
            NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
            NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
        ]]])
        return NSFont(descriptor: d, size: f.pointSize) ?? f
    }

    /// A plugin view's named text style, shared by drawing and `text.measure` so layouts match what's drawn.
    static func textStyle(_ style: String, size: CGFloat = 0, weight: String = "", design: String = "",
                          theme t: Theme = .current) -> (font: NSFont, color: NSColor) {
        let weights: [String: NSFont.Weight] = ["light": .light, "medium": .medium, "semibold": .semibold, "bold": .bold, "heavy": .heavy]
        let w = weights[weight] ?? .regular
        func mono(_ s: CGFloat, _ w: NSFont.Weight) -> NSFont { t.mono ? t.font(s, w) : .monospacedSystemFont(ofSize: s, weight: w) }
        var f: NSFont, c = t.text
        switch style {
        case "title": f = t.font(20, .semibold)
        case "headline": f = t.font(Size.callout, .semibold)
        case "caption": f = t.font(Size.caption); c = t.dim
        case "label": f = t.font(Size.caption, .semibold); c = t.dim
        case "mono": f = mono(Size.footnote, .regular)
        case "digits": f = digits(t.font(Size.body))
        default: f = t.font(Size.body)
        }
        if size > 0 || !weight.isEmpty {
            let s = size > 0 ? size : f.pointSize
            f = style == "mono" ? mono(s, w) : style == "digits" ? digits(t.font(s, w)) : t.font(s, w)
        }
        if design == "mono" { f = mono(f.pointSize, w) }
        if design == "rounded", let d = f.fontDescriptor.withDesign(.rounded) { f = NSFont(descriptor: d, size: f.pointSize) ?? f }
        return (f, c)
    }

    /// Snaps the edges, so neither side blurs.
    static func snap(_ r: NSRect, _ scale: CGFloat) -> NSRect {
        let x = snap(r.minX, scale), y = snap(r.minY, scale)
        return NSRect(x: x, y: y, width: snap(r.maxX, scale) - x, height: snap(r.maxY, scale) - y)
    }

    /// Height of one line of `font`.
    static func lineHeight(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender + font.leading) }

    /// One line of text, truncated to `r`.
    static func text(_ s: String, in r: NSRect, font: NSFont, color: NSColor, align: NSTextAlignment = .left,
                     truncate: NSLineBreakMode = .byTruncatingTail) {
        let p = NSMutableParagraphStyle()
        p.alignment = align
        p.lineBreakMode = truncate
        NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
            .draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// One line of text vertically centred in `r`, on whole points.
    static func text(_ s: String, centeredIn r: NSRect, font: NSFont, color: NSColor, align: NSTextAlignment = .left,
                     truncate: NSLineBreakMode = .byTruncatingTail) {
        let h = lineHeight(font)
        text(s, in: NSRect(x: r.minX, y: (r.midY - h / 2).rounded(), width: r.width, height: h),
             font: font, color: color, align: align, truncate: truncate)
    }

    /// A separator one device pixel thick, starting at `r`'s origin along its long side, in the theme's hairline colour.
    static func hairline(_ r: NSRect, in v: NSView, theme t: Theme = .current) {
        let s = scale(v)
        let rule = r.width >= r.height
            ? NSRect(x: snap(r.minX, s), y: snap(r.minY, s), width: snap(r.width, s), height: 1 / s)
            : NSRect(x: snap(r.minX, s), y: snap(r.minY, s), width: 1 / s, height: snap(r.height, s))
        t.hair.setFill()
        rule.fill(using: .sourceOver)
    }

    /// Ink for a row's title and secondary text, honouring accent selection and disabled items.
    static func ink(_ t: Theme, selected: Bool, disabled: Bool = false) -> (primary: NSColor, secondary: NSColor) {
        if selected && t.selection == "accent" { return (t.onAccent, t.onAccent.withAlphaComponent(0.78)) }
        return (disabled ? t.faint : t.text, t.dim)
    }

    /// A capsule with centred text: counts, crumbs, alias and status chips.
    @discardableResult
    static func chip(_ s: String, at p: NSPoint, height h: CGFloat, font: NSFont, fill: NSColor, ink: NSColor,
                     stroke: NSColor? = nil, anchor: NSTextAlignment = .left, minWidth: CGFloat = 0) -> NSRect {
        let w = max(minWidth, h, ceil((s as NSString).size(withAttributes: [.font: font]).width) + h * 0.6)
        let x = anchor == .right ? p.x - w : anchor == .center ? p.x - w / 2 : p.x
        let r = NSRect(x: x.rounded(), y: p.y.rounded(), width: w.rounded(), height: h)
        fill.setFill()
        let path = NSBezierPath(roundedRect: r, xRadius: h / 2, yRadius: h / 2)
        path.fill()
        if let stroke {
            stroke.setStroke()
            path.lineWidth = 1
            NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: h / 2 - 0.5, yRadius: h / 2 - 0.5).stroke()
        }
        text(s, centeredIn: r, font: font, color: ink, align: .center)
        return r
    }

    /// An SF Symbol with its accessibility description, at a size and weight from the ramp.
    static func symbol(_ name: String, _ label: String?, size: CGFloat = Size.body, weight: NSFont.Weight = .regular,
                       scale: NSImage.SymbolScale = .medium) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight, scale: scale))
    }

    /// A borderless symbol button with tooltip and accessibility label: toolbars, HUDs, overlays.
    static func iconButton(_ name: String, _ label: String, size: CGFloat = Size.callout, target: AnyObject?, action: Selector?) -> NSButton {
        let b = NSButton(image: symbol(name, label, size: size) ?? NSImage(), target: target, action: action)
        b.isBordered = false
        b.imagePosition = .imageOnly
        b.toolTip = label
        b.setAccessibilityLabel(label)
        return b
    }
}

/// Row anatomy shared by the launcher list and the switcher list.
struct RowMetrics {
    let height: CGFloat, icon: CGFloat, pad: CGFloat, gap: CGFloat
    let title: NSFont, subtitle: NSFont, hint: NSFont

    init(_ t: Theme) {
        height = t.rowHeight
        icon = t.icons ? t.iconSize : 0
        pad = t.padding
        gap = UI.Space.m
        title = t.font()
        subtitle = t.font(t.subtitleSize)
        hint = t.font(UI.Size.footnote, .medium)
    }
}

/// Search header anatomy shared by the launcher and the switcher.
struct HeaderMetrics {
    let height: CGFloat, icon: CGFloat, pad: CGFloat, gap: CGFloat, query: NSFont

    init(_ t: Theme) {
        height = t.headerHeight
        icon = t.iconSize
        pad = t.padding
        gap = UI.Space.m
        query = t.font(t.querySize)
    }
}

/// A custom-drawn view that repaints whole when its size changes, so a growing panel never shows a stale strip.
class DrawnView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ s: NSSize) {
        let changed = s != frame.size
        super.setFrameSize(s)
        if changed { needsDisplay = true }
    }
}

extension NSPasteboard {
    /// Puts plain text on the general pasteboard.
    static func copy(_ s: String) {
        general.clearContents()
        general.setString(s, forType: .string)
    }
}

extension NSView {
    /// One device pixel.
    var px: CGFloat { 1 / UI.scale(self) }
    func snap(_ x: CGFloat) -> CGFloat { UI.snap(x, UI.scale(self)) }
    func snap(_ r: NSRect) -> NSRect { UI.snap(r, UI.scale(self)) }
}
