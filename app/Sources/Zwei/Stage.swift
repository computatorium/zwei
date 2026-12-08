import AppKit

protocol Node: NSView {
    var kind: String { get }
    func apply(_ n: [String: Any], _ stage: StageView)
}

final class NodeBox {
    var id = 0
    var width: NSLayoutConstraint?
    var height: NSLayoutConstraint?
    var declaredWidth: NSLayoutConstraint?
    var declaredHeight: NSLayoutConstraint?
    var hasMenu = false
}

private var boxKey = 0

extension NSView {
    var box: NodeBox {
        if let b = objc_getAssociatedObject(self, &boxKey) as? NodeBox { return b }
        let b = NodeBox()
        objc_setAssociatedObject(self, &boxKey, b, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return b
    }

    func pin(_ attr: NSLayoutConstraint.Attribute, _ value: CGFloat?, _ slot: ReferenceWritableKeyPath<NodeBox, NSLayoutConstraint?>) {
        if let value {
            if let c = box[keyPath: slot] {
                c.constant = value
            } else {
                let c = NSLayoutConstraint(item: self, attribute: attr, relatedBy: .equal, toItem: nil,
                                           attribute: .notAnAttribute, multiplier: 1, constant: value)
                c.priority = .init(slot == \.declaredWidth || slot == \.declaredHeight ? 999 : 997)
                c.isActive = true
                box[keyPath: slot] = c
            }
        } else if let c = box[keyPath: slot] {
            c.isActive = false
            box[keyPath: slot] = nil
        }
    }
}

final class StageView: NSView {
    private(set) var app = 0
    private(set) var wantsEscape = false
    private var root: NSView?
    private var size = NSSize(width: 480, height: 320)
    weak var focusCanvas: CanvasView?
    private weak var primaryButton: ButtonNode?
    var onClose: (() -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func show(view: [String: Any]) {
        let id = view.dict("data").int("app")
        guard id != 0 else { return clear() }
        if id != app {
            clear()
            app = id
        }
        render()
    }

    func show(app id: Int) {
        if id != app { clear() }
        app = id
        render()
    }

    func clear() {
        root?.removeFromSuperview()
        root = nil
        app = 0
        focusCanvas = nil
        primaryButton = nil
    }

    func preferredSize(view: [String: Any]) -> NSSize {
        if app == 0 { show(view: view) }
        return size
    }

    func redraw() {
        render()
        repaint()
    }

    func repaint() {
        func walk(_ v: NSView) {
            if let c = v as? CanvasView { c.needsDisplay = true }
            v.subviews.forEach(walk)
        }
        walk(self)
    }

    func render() {
        guard app != 0 else { return }
        let r = Core.dict("ui.render", ["app": app])
        guard let tree = r["tree"] as? [String: Any] else { return }
        wantsEscape = r.bool("escape")
        primaryButton = nil
        let v = build(tree, reuse: root)
        if v !== root {
            root?.removeFromSuperview()
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: leadingAnchor), v.trailingAnchor.constraint(equalTo: trailingAnchor),
                v.topAnchor.constraint(equalTo: topAnchor), v.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            root = v
        }
        let w = r.num("w"), h = r.num("h")
        if w > 0, h <= 0, frame.width != CGFloat(w) {
            setFrameSize(NSSize(width: CGFloat(w), height: frame.height))
            layoutSubtreeIfNeeded()
        }
        let fit = h <= 0 || w <= 0 ? v.fittingSize : .zero
        let width = w > 0 ? CGFloat(w) : max(fit.width, 320)
        let height = h > 0 ? CGFloat(h) : (v as? ScrollNode)?.contentHeight(width: width) ?? fit.height
        size = NSSize(width: width, height: height)
        if focusCanvas == nil, let c = firstCanvas(v) {
            focusCanvas = c
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window?.firstResponder === self || self.window?.firstResponder === self.window
                else { return }
                self.window?.makeFirstResponder(c)
            }
        }
    }

    private func firstCanvas(_ v: NSView) -> CanvasView? {
        if let c = v as? CanvasNode, c.keyboard { return c.canvas }
        for s in v.subviews { if let c = firstCanvas(s) { return c } }
        return nil
    }

    func emit(_ node: Int, _ type: String, _ args: [String: Any] = [:]) {
        var a = args
        a["app"] = app
        a["node"] = node
        a["type"] = type
        let r = Core.dict("ui.event", a)
        if r.bool("close") {
            onClose?()
        } else if r["render"] as? Bool != false {
            render()
            if window === Launcher.shared.panel, Launcher.shared.visible { Launcher.shared.layout(animated: true) }
        }
    }

    func key(_ chord: String, _ e: NSEvent) -> Bool {
        if let r = window?.firstResponder as? NSView {
            if let choice = r as? SegmentedNode, choice.move(chord) { return true }
            if r is NSTextView || r is NSTextField { return false }
            if let c = r as? NSControl, c.isDescendant(of: self) { return false }
        }
        let canvas = (window?.firstResponder as? CanvasView) ?? focusCanvas
        let node = (canvas?.superview as? CanvasNode)?.box.id ?? 0
        let reply = Core.dict("ui.event", ["app": app, "node": node, "type": "keypressed", "key": chord,
                                         "text": e.characters ?? "", "repeat": e.isARepeat])
        if reply.bool("handled") {
            if reply.bool("render") { render() }
            canvas?.needsDisplay = true
            return true
        }
        if chord == "enter", let button = primaryButton, button.isEnabled, !button.isHiddenOrHasHiddenAncestor {
            button.performClick(nil)
            return true
        }
        if chord == "cmd+k", let canvas, let host = canvas.superview as? CanvasNode, host.box.hasMenu {
            let id = host.box.id
            let items = Core.dict("ui.event", ["app": app, "node": id, "type": "menu"]).list("menu")
            guard !items.isEmpty else { return false }
            Menus.popUp(items, in: canvas, at: NSPoint(x: canvas.bounds.midX, y: 12)) { [weak self] path in
                self?.emit(id, "menupick", ["path": path])
            }
            return true
        }
        return false
    }

    // MARK: tree

    private func make(_ kind: String, _ n: [String: Any]) -> NSView & Node {
        switch kind {
        case "vstack", "hstack": return StackNode(kind)
        case "wrap": return WrapNode()
        case "text": return TextNode()
        case "icon": return IconNode()
        case "button": return ButtonNode()
        case "toggle": return ToggleNode()
        case "slider": return SliderNode()
        case "segmented": return SegmentedNode()
        case "picker": return PickerNode()
        case "field": return FieldNode()
        case "editor": return EditorNode()
        case "progress": return ProgressNode()
        case "divider": return DividerNode()
        case "spacer": return SpacerNode()
        case "card": return CardNode()
        case "scroll": return ScrollNode()
        case "canvas": return CanvasNode(target: "node:\(app):\(n.int("id"))")
        case "key": return KeyNode()
        case "color": return ColorNode()
        case "stepper": return StepperNode(duration: false)
        case "duration": return StepperNode(duration: true)
        default: return SpacerNode()
        }
    }

    func build(_ n: [String: Any], reuse: NSView?) -> NSView {
        let kind = n.str("t")
        let view: NSView & Node
        if let r = reuse as? (NSView & Node), r.kind == kind { view = r } else { view = make(kind, n) }
        view.box.id = n.int("id")
        view.apply(n, self)
        if let button = view as? ButtonNode, n.str("style") == "primary", primaryButton == nil { primaryButton = button }
        if let c = view as? Container {
            let old = c.children
            let kids = n.list("c")
            let new = kids.enumerated().map { build($1, reuse: $0 < old.count ? old[$0] : nil) }
            if new.count != old.count || zip(new, old).contains(where: { $0 !== $1 }) { c.children = new }
        }
        (view as? FillColumn)?.fitColumns()
        view.pin(.width, (n["w"] as? NSNumber).map { CGFloat(min(max($0.doubleValue, 0), 4000)) }, \.declaredWidth)
        view.pin(.height, (n["h"] as? NSNumber).map { CGFloat(min(max($0.doubleValue, 0), 4000)) }, \.declaredHeight)
        view.isHidden = n.bool("hidden")
        view.toolTip = n.str("tip").isEmpty ? nil : n.str("tip")
        view.alphaValue = CGFloat(n.num("opacity", 1))
        let grow = n.bool("grow")
        for o in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            view.setContentHuggingPriority(grow ? .init(1) : .init(n.str("t") == "spacer" ? 1 : 750), for: o)
        }
        view.box.hasMenu = n.bool("menu")
        return view
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        var v = window?.contentView?.hitTest(event.locationInWindow)
        while let cur = v, cur !== self {
            if cur.box.hasMenu {
                let id = cur.box.id
                let items = Core.dict("ui.event", ["app": app, "node": id, "type": "menu"]).list("menu")
                return Menus.build(items) { [weak self] path in self?.emit(id, "menupick", ["path": path]) }
            }
            v = cur.superview
        }
        return nil
    }
}

protocol Container: AnyObject {
    var children: [NSView] { get set }
}

func insets(_ v: Any?) -> NSEdgeInsets {
    if let n = v as? NSNumber {
        let p = CGFloat(n.doubleValue)
        return NSEdgeInsets(top: p, left: p, bottom: p, right: p)
    }
    if let a = v as? [NSNumber] {
        let f = a.map { CGFloat($0.doubleValue) }
        if f.count == 2 { return NSEdgeInsets(top: f[0], left: f[1], bottom: f[0], right: f[1]) }
        if f.count == 4 { return NSEdgeInsets(top: f[0], left: f[1], bottom: f[2], right: f[3]) }
    }
    return NSEdgeInsets()
}

private protocol FillColumn: AnyObject {
    var columnStack: NSStackView { get }
    var fillsColumnWidth: Bool { get }
    var columnEdges: [NSLayoutConstraint] { get set }
}

private extension FillColumn {
    func fitColumns() {
        let stack = columnStack
        let children = stack.arrangedSubviews
        guard fillsColumnWidth else {
            if !columnEdges.isEmpty { NSLayoutConstraint.deactivate(columnEdges); columnEdges.removeAll() }
            return
        }
        let insets = stack.edgeInsets
        if columnEdges.count == children.count * 2 && children.indices.allSatisfy({ columnEdges[$0 * 2].firstItem === children[$0] }) {
            for i in children.indices {
                let left = columnEdges[i * 2], right = columnEdges[i * 2 + 1]
                let priority: NSLayoutConstraint.Priority = children[i].box.width == nil && children[i].box.declaredWidth == nil ? .init(998) : .defaultLow
                if left.constant != insets.left { left.constant = insets.left }
                if right.constant != -insets.right { right.constant = -insets.right }
                if right.priority != priority { right.priority = priority }
            }
            return
        }
        NSLayoutConstraint.deactivate(columnEdges)
        columnEdges = children.flatMap { child in
            let leading = child.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: insets.left)
            let trailing = child.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -insets.right)
            leading.priority = .init(999)
            trailing.priority = child.box.width == nil && child.box.declaredWidth == nil ? .init(998) : .defaultLow
            return [leading, trailing]
        }
        NSLayoutConstraint.activate(columnEdges)
    }
}

final class StackNode: NSStackView, Node, Container, FillColumn {
    fileprivate var columnStack: NSStackView { self }
    fileprivate var columnEdges: [NSLayoutConstraint] = []
    fileprivate var fillsColumnWidth = false
    let kind: String

    init(_ kind: String) {
        self.kind = kind
        super.init(frame: .zero)
        orientation = kind == "vstack" ? .vertical : .horizontal
        distribution = .fill
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    var children: [NSView] {
        get { arrangedSubviews }
        set {
            arrangedSubviews.forEach { removeArrangedSubview($0); $0.removeFromSuperview() }
            newValue.forEach { addArrangedSubview($0) }
        }
    }

    func apply(_ n: [String: Any], _ stage: StageView) {
        spacing = CGFloat(n.num("gap", 8))
        edgeInsets = insets(n["pad"])
        let vertical = orientation == .vertical
        fillsColumnWidth = vertical && n.str("align") == "fill"
        switch n.str("align") {
        case "center": alignment = vertical ? .centerX : .centerY
        case "end": alignment = vertical ? .trailing : .bottom
        case "fill": alignment = vertical ? .leading : .centerY
        case "baseline": alignment = .firstBaseline
        default: alignment = vertical ? .leading : .centerY
        }
        distribution = n.bool("equal") ? .fillEqually : .fill
    }
}

func wrappedFrames(_ sizes: [CGSize], width: CGFloat, gap: CGFloat, equal: Bool, sameHeight: Bool) -> [CGRect] {
    let widest = sizes.map(\.width).max() ?? 0
    let tallest = sizes.map(\.height).max() ?? 0
    var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
    return sizes.map { size in
        let w = min(equal ? widest : size.width, width), h = sameHeight ? tallest : size.height
        if x > 0, x + gap + w > width {
            y += line + gap
            x = 0
            line = 0
        }
        if x > 0 { x += gap }
        let rect = CGRect(x: x, y: y, width: w, height: h)
        x += w
        line = max(line, h)
        return rect
    }
}

/// A horizontal row whose children keep their fitting widths and continue on another line.
final class WrapNode: NSView, Node, Container {
    let kind = "wrap"
    private var gap: CGFloat = 8
    private var pad = NSEdgeInsets()
    private var equal = false
    override var isFlipped: Bool { true }

    var children: [NSView] {
        get { subviews }
        set {
            subviews.forEach { $0.removeFromSuperview() }
            newValue.forEach { addSubview($0) }
            invalidateIntrinsicContentSize()
        }
    }

    func apply(_ n: [String: Any], _ stage: StageView) {
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.init(998), for: .vertical)
        gap = CGFloat(n.num("gap", 8))
        pad = insets(n["pad"])
        equal = n.bool("equal")
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override func setFrameSize(_ size: NSSize) {
        let changed = size.width != bounds.width
        super.setFrameSize(size)
        if changed { invalidateIntrinsicContentSize(); needsLayout = true }
    }

    private func measure(place: Bool) -> NSSize {
        let views = subviews.filter { !$0.isHidden }
        let sizes = views.map { $0.fittingSize }
        let available = bounds.width > 0 ? max(1, bounds.width - pad.left - pad.right) : CGFloat.greatestFiniteMagnitude
        let frames = wrappedFrames(sizes, width: available, gap: gap, equal: equal,
                                   sameHeight: views.allSatisfy { $0 is ButtonNode })
        if place {
            for (view, frame) in zip(views, frames) { view.frame = frame.offsetBy(dx: pad.left, dy: pad.top) }
        }
        return NSSize(width: (frames.map(\.maxX).max() ?? 0) + pad.left + pad.right,
                      height: (frames.map(\.maxY).max() ?? 0) + pad.top + pad.bottom)
    }

    override var intrinsicContentSize: NSSize { measure(place: false) }

    override func layout() {
        super.layout()
        _ = measure(place: true)
    }
}

final class TextNode: NSTextField, Node {
    let kind = "text"

    init() {
        super.init(frame: .zero)
        isEditable = false
        isBordered = false
        drawsBackground = false
        lineBreakMode = .byTruncatingTail
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.init(400), for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ n: [String: Any], _ stage: StageView) {
        let t = Theme.current
        let size = n.num("size")
        let weights: [String: NSFont.Weight] = ["light": .light, "medium": .medium, "semibold": .semibold, "bold": .bold]
        var f: NSFont
        var c = t.text
        switch n.str("style") {
        case "title": f = t.font(20, .semibold)
        case "headline": f = t.font(14, .semibold)
        case "caption": f = t.font(11); c = t.dim
        case "label": f = t.font(11, .semibold); c = t.dim
        case "mono": f = .monospacedSystemFont(ofSize: 12, weight: .regular)
        case "digits": f = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        default: f = t.font(13)
        }
        if size > 0 || !n.str("weight").isEmpty {
            let s = size > 0 ? CGFloat(size) : f.pointSize
            let w = weights[n.str("weight")] ?? .regular
            f = n.str("style") == "mono" || n.str("style") == "digits"
                ? .monospacedDigitSystemFont(ofSize: s, weight: w) : t.font(s, w)
        }
        font = f
        if !n.str("color").isEmpty { c = t.color(n.str("color")) }
        textColor = c
        stringValue = n.str("text")
        isSelectable = n.bool("selectable")
        let lines = n.int("lines", 1)
        maximumNumberOfLines = lines
        lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        cell?.wraps = lines != 1
        cell?.isScrollable = lines == 1
        preferredMaxLayoutWidth = lines == 1 ? 0 : CGFloat(n.num("w", 680))
        if lines != 1 { setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        switch n.str("align") {
        case "center": alignment = .center
        case "right": alignment = .right
        default: alignment = .left
        }
    }
}

final class IconNode: NSImageView, Node {
    let kind = "icon"

    func apply(_ n: [String: Any], _ stage: StageView) {
        let size = CGFloat(n.num("size", 18))
        image = Icons.image(n.str("icon"), size: size)
        imageScaling = .scaleProportionallyUpOrDown
        contentTintColor = n.str("color").isEmpty ? Theme.current.dim : Theme.current.color(n.str("color"))
        pin(.width, size, \.width)
        pin(.height, size, \.height)
    }
}

final class ButtonNode: NSButton, Node {
    let kind = "button"
    weak var stage: StageView?

    func apply(_ n: [String: Any], _ stage: StageView) {
        self.stage = stage
        title = n.str("title")
        cell?.wraps = false
        cell?.usesSingleLineMode = true
        cell?.lineBreakMode = .byTruncatingTail
        let style = n.str("style")
        keyEquivalent = style == "primary" ? "\r" : ""
        bezelColor = style == "primary" ? Theme.current.accent : nil
        contentTintColor = nil
        controlSize = n.str("size") == "small" ? .small : n.str("size") == "large" ? .large : .regular
        if style == "plain" || style == "icon" {
            isBordered = false
            contentTintColor = n.str("color").isEmpty ? Theme.current.dim : Theme.current.color(n.str("color"))
        } else {
            isBordered = true
            bezelStyle = style == "push" || Theme.current.material == "solid" ? .push : .glass
        }
        image = Icons.image(n.str("icon"), size: CGFloat(n.num("icon_size", 16)))
        if title.isEmpty, isBordered { contentTintColor = Theme.current.text }
        imagePosition = title.isEmpty ? .imageOnly : (image == nil ? .noImage : .imageLeading)
        setAccessibilityLabel(title.isEmpty ? n.str("tip").nilIfEmpty : nil)
        isEnabled = n.str("disabled").isEmpty && n["enabled"] as? Bool != false
        toolTip = n.str("disabled").isEmpty ? nil : n.str("disabled")
        target = self
        action = #selector(clicked)
    }

    @objc private func clicked() { stage?.emit(box.id, "click") }
}

final class ToggleNode: NSSwitch, Node {
    let kind = "toggle"
    weak var stage: StageView?

    func apply(_ n: [String: Any], _ stage: StageView) {
        self.stage = stage
        controlSize = n.str("size") == "regular" ? .regular : .small
        state = n.bool("value") ? .on : .off
        isEnabled = n["enabled"] as? Bool != false
        target = self
        action = #selector(changed)
    }

    @objc private func changed() { stage?.emit(box.id, "change", ["value": state == .on]) }
}

final class SliderNode: NSSlider, Node {
    let kind = "slider"
    weak var stage: StageView?

    func apply(_ n: [String: Any], _ stage: StageView) {
        self.stage = stage
        minValue = n.num("min", 0)
        maxValue = n.num("max", 1)
        if window?.firstResponder !== self || NSEvent.pressedMouseButtons == 0 { doubleValue = n.num("value") }
        isContinuous = true
        controlSize = .small
        isEnabled = n["enabled"] as? Bool != false
        target = self
        action = #selector(changed)
    }

    @objc private func changed() { stage?.emit(box.id, "change", ["value": doubleValue]) }
}

final class SegmentedNode: NSSegmentedControl, Node {
    let kind = "segmented"
    weak var stage: StageView?
    private var options: [String] = []
    private var labels: [String] = []

    func apply(_ n: [String: Any], _ stage: StageView) {
        self.stage = stage
        let opts = n["options"] as? [String] ?? []
        let titles = n["choice_titles"] as? [String: String] ?? [:]
        let shown = opts.map { titles[$0] ?? $0 }
        if opts != options || shown != labels {
            options = opts
            labels = shown
            segmentCount = opts.count
            for (i, o) in shown.enumerated() { setLabel(o, forSegment: i) }
        }
        trackingMode = .selectOne
        segmentStyle = .automatic
        controlSize = n.str("size") == "regular" ? .regular : .small
        selectedSegment = opts.firstIndex(of: n.str("value")) ?? -1
        isEnabled = n["enabled"] as? Bool != false
        target = self
        action = #selector(changed)
    }

    override var acceptsFirstResponder: Bool { isEnabled }

    func move(_ chord: String) -> Bool {
        guard isEnabled, !options.isEmpty, chord == "left" || chord == "right" else { return false }
        let next = min(max(selectedSegment + (chord == "right" ? 1 : -1), 0), options.count - 1)
        if selectedSegment != next {
            selectedSegment = next
            changed()
        }
        return true
    }

    @objc private func changed() {
        guard selectedSegment >= 0, selectedSegment < options.count else { return }
        stage?.emit(box.id, "change", ["value": options[selectedSegment]])
    }
}

final class PickerNode: NSPopUpButton, Node {
    let kind = "picker"
    weak var stage: StageView?
    private var options: [String] = []
    private var labels: [String] = []

    func apply(_ n: [String: Any], _ stage: StageView) {
        self.stage = stage
        let opts = n["options"] as? [String] ?? []
        let titles = n["choice_titles"] as? [String: String] ?? [:]
        let shown = opts.map { titles[$0] ?? $0 }
        if opts != options || shown != labels {
            options = opts
            labels = shown
            removeAllItems()
            addItems(withTitles: opts)
            for (index, title) in shown.enumerated() { item(at: index)?.title = title }
        }
        controlSize = .small
        selectItem(at: opts.firstIndex(of: n.str("value")) ?? -1)
        isEnabled = n["enabled"] as? Bool != false
        target = self
        action = #selector(changed)
    }

    @objc private func changed() {
        guard options.indices.contains(indexOfSelectedItem) else { return }
        stage?.emit(box.id, "change", ["value": options[indexOfSelectedItem]])
    }
}

final class FieldNode: NSTextField, Node, NSTextFieldDelegate {
    let kind = "field"
    weak var stage: StageView?
    private var submitOnReturn = false

    func apply(_ n: [String: Any], _ stage: StageView) {
        self.stage = stage
        delegate = self
        submitOnReturn = n.bool("submit_on_return")
        if currentEditor() == nil { stringValue = n.str("value") }
        placeholderString = n.str("placeholder")
        controlSize = n.str("size") == "regular" ? .regular : .small
        font = n.bool("mono") ? .monospacedSystemFont(ofSize: 12, weight: .regular) : Theme.current.font(NSFont.smallSystemFontSize + 1)
        bezelStyle = .roundedBezel
        isEnabled = n["enabled"] as? Bool != false
        setContentHuggingPriority(.init(200), for: .horizontal)
    }

    func controlTextDidChange(_ obj: Notification) { stage?.emit(box.id, "change", ["value": stringValue]) }
    func controlTextDidEndEditing(_ obj: Notification) {
        if submitOnReturn, (obj.userInfo?["NSTextMovement"] as? NSNumber)?.intValue != NSTextMovement.return.rawValue { return }
        stage?.emit(box.id, "submit", ["value": stringValue])
    }
}

final class EditorNode: NSScrollView, Node, NSTextViewDelegate {
    let kind = "editor"
    weak var stage: StageView?
    private let text = NSTextView()

    init() {
        super.init(frame: .zero)
        text.isRichText = false
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.drawsBackground = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.textContainerInset = NSSize(width: 10, height: 10)
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.allowsUndo = true
        text.delegate = self
        documentView = text
        drawsBackground = false
        hasVerticalScroller = true
        scrollerStyle = .overlay
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ n: [String: Any], _ stage: StageView) {
        self.stage = stage
        text.isEditable = n["editable"] as? Bool != false
        if window?.firstResponder !== text || !text.isEditable, text.string != n.str("value") {
            text.string = n.str("value")
        }
    }

    func textDidChange(_ notification: Notification) { stage?.emit(box.id, "change", ["value": text.string]) }
}

final class ProgressNode: NSProgressIndicator, Node {
    let kind = "progress"

    func apply(_ n: [String: Any], _ stage: StageView) {
        style = n.bool("ring") ? .spinning : .bar
        controlSize = .small
        isIndeterminate = n["value"] == nil
        minValue = 0
        maxValue = 1
        doubleValue = n.num("value")
        if isIndeterminate { startAnimation(nil) }
    }
}

final class DividerNode: NSBox, Node {
    let kind = "divider"
    func apply(_ n: [String: Any], _ stage: StageView) { boxType = .separator }
}

final class SpacerNode: NSView, Node {
    let kind = "spacer"
    func apply(_ n: [String: Any], _ stage: StageView) {}
    override var intrinsicContentSize: NSSize { NSSize(width: 0, height: 0) }
}

final class CardNode: NSView, Node, Container, FillColumn {
    fileprivate var columnStack: NSStackView { inner }
    fileprivate var columnEdges: [NSLayoutConstraint] = []
    fileprivate var fillsColumnWidth = false
    let kind = "card"
    private var surface: NSView?
    private let inner = NSStackView()
    private var style = ""
    private var tint = ""

    var children: [NSView] {
        get { inner.arrangedSubviews }
        set {
            inner.arrangedSubviews.forEach { inner.removeArrangedSubview($0); $0.removeFromSuperview() }
            newValue.forEach { inner.addArrangedSubview($0) }
        }
    }

    func apply(_ n: [String: Any], _ stage: StageView) {
        let t = Theme.current
        var s = n.str("style").isEmpty ? "fill" : n.str("style")
        if s == "glass" || s == "clear", t.material == "solid" { s = "fill" }
        let radius = CGFloat(n.num("radius", 12))
        if s != style || surface == nil {
            style = s
            surface?.removeFromSuperview()
            inner.removeFromSuperview()
            inner.translatesAutoresizingMaskIntoConstraints = false
            let host: NSView
            let content = NSView()
            if s == "glass" || s == "clear" {
                let glass = HoverGlass()
                glass.style = s == "clear" ? .clear : .regular
                glass.contentView = content
                host = glass
            } else {
                content.wantsLayer = true
                host = content
            }
            content.addSubview(inner)
            NSLayoutConstraint.activate([
                inner.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                inner.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                inner.topAnchor.constraint(equalTo: content.topAnchor),
                inner.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
            host.translatesAutoresizingMaskIntoConstraints = false
            addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: leadingAnchor), host.trailingAnchor.constraint(equalTo: trailingAnchor),
                host.topAnchor.constraint(equalTo: topAnchor), host.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            surface = host
        }
        if let g = surface as? NSGlassEffectView {
            g.cornerRadius = radius
        } else if let l = surface?.layer {
            l.cornerRadius = radius
            l.cornerCurve = .continuous
        }
        tint = n.str("color")
        paint()
        let axis = n.str("axis")
        inner.orientation = axis == "horizontal" || axis == "h" ? .horizontal : .vertical
        fillsColumnWidth = inner.orientation == .vertical && n.str("align") == "fill"
        if inner.orientation == .vertical {
            switch n.str("align") {
            case "center": inner.alignment = .centerX
            case "end": inner.alignment = .trailing
            case "fill": inner.alignment = .leading
            default: inner.alignment = .leading
            }
        } else { inner.alignment = .centerY }
        inner.spacing = CGFloat(n.num("gap", 8))
        inner.edgeInsets = insets(n["pad"] ?? NSNumber(value: 12))
    }

    /// Resolves the dynamic colours for this view's appearance in one place.
    private func paint() {
        guard let l = surface?.layer, !(surface is NSGlassEffectView) else { return }
        let t = Theme.current
        effectiveAppearance.performAsCurrentDrawingAppearance {
            l.backgroundColor = (tint.isEmpty ? t.color(style == "plain" ? "clear" : "surface") : t.color(tint)).cgColor
            l.borderColor = t.line.cgColor
            l.borderWidth = style != "plain" && t.material == "solid" && tint.isEmpty ? 1 : 0
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }
}

final class ScrollNode: NSScrollView, Node, Container {
    let kind = "scroll"
    private let inner = FlippedStack()
    private var fillWidths: [NSLayoutConstraint] = []

    init() {
        super.init(frame: .zero)
        inner.orientation = .vertical
        inner.alignment = .width
        inner.translatesAutoresizingMaskIntoConstraints = false
        documentView = inner
        drawsBackground = false
        hasVerticalScroller = true
        scrollerStyle = .overlay
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            inner.topAnchor.constraint(equalTo: contentView.topAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func contentHeight(width: CGFloat) -> CGFloat {
        setFrameSize(NSSize(width: width, height: max(1, frame.height)))
        layoutSubtreeIfNeeded()
        inner.layoutSubtreeIfNeeded()
        return ceil(inner.fittingSize.height)
    }

    var children: [NSView] {
        get { inner.arrangedSubviews }
        set {
            NSLayoutConstraint.deactivate(fillWidths)
            inner.arrangedSubviews.forEach { inner.removeArrangedSubview($0); $0.removeFromSuperview() }
            newValue.forEach { inner.addArrangedSubview($0) }
            let pad = inner.edgeInsets.left + inner.edgeInsets.right
            fillWidths = newValue.map { $0.widthAnchor.constraint(equalTo: inner.widthAnchor, constant: -pad) }
            NSLayoutConstraint.activate(fillWidths)
        }
    }

    func apply(_ n: [String: Any], _ stage: StageView) {
        inner.spacing = CGFloat(n.num("gap", 8))
        inner.edgeInsets = insets(n["pad"])
        let padding = inner.edgeInsets.left + inner.edgeInsets.right
        for constraint in fillWidths where constraint.constant != -padding { constraint.constant = -padding }
    }
}

final class FlippedStack: NSStackView {
    override var isFlipped: Bool { true }
}

final class CanvasNode: NSView, Node {
    let kind = "canvas"
    let canvas: CanvasView
    private(set) var keyboard = false
    let plates = GlassPlates(frame: .zero)
    weak var stage: StageView?

    init(target: String) {
        canvas = CanvasView(target: target)
        super.init(frame: .zero)
        for v in [plates, canvas] as [NSView] {
            v.frame = bounds
            v.autoresizingMask = [.width, .height]
            addSubview(v)
        }
        canvas.plates = plates
        translatesAutoresizingMaskIntoConstraints = false
        canvas.onEvent = { [weak self] args in
            guard let self, let stage = self.stage else { return }
            stage.emit(self.box.id, args.str("type"), args)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ n: [String: Any], _ stage: StageView) {
        self.stage = stage
        if n.bool("animate") { canvas.animates = true }
        canvas.needsDisplay = true
        keyboard = n.bool("keyboard") || n.bool("focus")
        if n.bool("focus") { stage.focusCanvas = canvas }
    }

    override func menu(for event: NSEvent) -> NSMenu? { stage?.menu(for: event) }
}

final class KeyNode: NSButton, Node {
    let kind = "key"
    weak var stage: StageView?
    private var recording = false
    private var monitor: Any?
    private var resign: NSObjectProtocol?
    private var chord = ""

    func apply(_ n: [String: Any], _ stage: StageView) {
        self.stage = stage
        chord = n.str("value")
        bezelStyle = Theme.current.material == "solid" ? .push : .glass
        controlSize = .small
        target = self
        action = #selector(toggle)
        refresh()
    }

    private func refresh() {
        title = recording ? "Type shortcut" : (chord.isEmpty ? "None" : Keys.display(chord))
    }

    @objc private func toggle() {
        if recording { return stop() }
        guard let window else { return }
        recording = true
        refresh()
        resign = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            self?.stop()
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, let window = self.window, e.window === window else { return e }
            let c = Keys.chord(e)
            self.stop()
            if c == "escape" { return nil }
            self.chord = c == "delete" ? "" : c
            self.refresh()
            self.stage?.emit(self.box.id, "change", ["value": self.chord])
            return nil
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if recording, newWindow !== window { stop() }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        resign.map(NotificationCenter.default.removeObserver)
        resign = nil
        refresh()
    }
}

final class ColorNode: NSColorWell, Node {
    let kind = "color"
    weak var stage: StageView?

    func apply(_ n: [String: Any], _ stage: StageView) {
        self.stage = stage
        colorWellStyle = .minimal
        if !isActive { color = NSColor(hex: n.str("value")) ?? Theme.current.accent }
        target = self
        action = #selector(changed)
        pin(.width, 38, \.width)
        pin(.height, 22, \.height)
    }

    @objc private func changed() {
        guard let c = color.usingColorSpace(.sRGB) else { return }
        let hex = String(format: "#%02x%02x%02x", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)),
                         Int(round(c.blueComponent * 255)))
        stage?.emit(box.id, "change", ["value": hex])
    }
}

final class StepperNode: NSStackView, Node, NSTextFieldDelegate {
    let kind: String
    weak var stage: StageView?
    var changed: ((Double) -> Void)?
    private let field = NSTextField()
    private let stepper = NSStepper()
    private let unit = NSTextField(labelWithString: "")
    private let isDuration: Bool
    private var value: Double = 0
    private var integer = true
    private var lo: Double = 0
    private var hi: Double = 1e9
    private var inc: Double = 1

    init(duration: Bool) {
        isDuration = duration
        kind = duration ? "duration" : "stepper"
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 6
        field.alignment = .right
        field.controlSize = .regular
        field.bezelStyle = .roundedBezel
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: duration ? 84 : 64).isActive = true
        unit.textColor = Theme.current.dim
        stepper.target = self
        stepper.action = #selector(stepped)
        stepper.valueWraps = false
        stepper.autorepeat = true
        stepper.minValue = -1
        stepper.maxValue = 1
        stepper.increment = 1
        addArrangedSubview(field)
        addArrangedSubview(unit)
        addArrangedSubview(stepper)
    }

    required init?(coder: NSCoder) { fatalError() }

    static func format(_ s: Double) -> String {
        let s = s.isFinite ? Int(min(max(s.rounded(), -1e15), 1e15)) : 0
        var out: [String] = []
        if s >= 3600 { out.append("\(s / 3600)h") }
        if s % 3600 >= 60 { out.append("\(s % 3600 / 60)m") }
        if s % 60 > 0 || out.isEmpty { out.append("\(s % 60)s") }
        return out.joined(separator: " ")
    }

    static func parse(_ text: String) -> Double? {
        let t = text.lowercased().replacingOccurrences(of: " ", with: "")
        guard !t.isEmpty else { return nil }
        if let n = Double(t), n.isFinite { return n * 60 }
        if t.contains(":") {
            let parts = t.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let minutes = Double(parts[0]), let seconds = Double(parts[1]),
                  minutes.isFinite, seconds.isFinite, minutes >= 0, (0..<60).contains(seconds) else { return nil }
            return minutes * 60 + seconds
        }
        var total = 0.0, num = ""
        for c in t {
            if c.isNumber || c == "." { num.append(c); continue }
            guard let n = Double(num) else { return nil }
            switch c {
            case "h": total += n * 3600
            case "m": total += n * 60
            case "s": total += n
            case "d": total += n * 86400
            case "w": total += n * 604800
            default: return nil
            }
            num = ""
        }
        return num.isEmpty && total.isFinite ? total : nil
    }

    private var stepSize: Double {
        guard isDuration else { return inc }
        return Self.durationStep(value)
    }

    static func durationStep(_ value: Double) -> Double {
        value >= 3600 ? 900 : value >= 60 || value == 0 ? 60 : 5
    }

    private var formatted: String {
        isDuration ? Self.format(value) : (integer && abs(value) < 1e15 ? String(Int(value.rounded())) : String(format: "%g", value))
    }

    private func show() { field.stringValue = formatted }

    func apply(_ n: [String: Any], _ stage: StageView) {
        self.stage = stage
        configure(n)
    }

    func configure(_ n: [String: Any]) {
        integer = n.bool("integer", true)
        lo = n.num("min", isDuration ? 0 : -1e9)
        hi = max(lo, n.num("max", 1e9))
        inc = max(n.num("step", 1), 0.0001)
        unit.stringValue = n.str("unit")
        unit.isHidden = unit.stringValue.isEmpty
        if let label = n["accessibilityLabel"] as? String {
            field.setAccessibilityLabel(label)
            stepper.setAccessibilityLabel(label)
        }
        let enabled = n["enabled"] as? Bool != false
        field.isEnabled = enabled
        stepper.isEnabled = enabled
        if field.currentEditor() == nil {
            value = n.num("value")
            show()
        }
    }

    private func commit(_ v: Double) {
        guard v.isFinite else { show(); return }
        value = min(max(v, lo), hi)
        if integer && !isDuration { value = value.rounded() }
        show()
        if let changed { changed(value) } else { stage?.emit(box.id, "change", ["value": value]) }
    }

    private func step(_ direction: Double) {
        let raw = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
        if let parsed = isDuration ? Self.parse(raw) : Double(raw), parsed.isFinite { value = parsed }
        commit(value + direction * stepSize)
        if let editor = field.currentEditor() as? NSTextView {
            editor.string = formatted
            editor.selectAll(nil)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if selector == #selector(NSResponder.moveUp(_:)) { step(1); return true }
        if selector == #selector(NSResponder.moveDown(_:)) { step(-1); return true }
        return false
    }

    @objc private func stepped() {
        let up = stepper.doubleValue > 0
        stepper.doubleValue = 0
        step(up ? 1 : -1)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        let parsed = isDuration ? Self.parse(field.stringValue) : Double(field.stringValue)
        if let p = parsed { commit(p) } else { show() }
    }
}
