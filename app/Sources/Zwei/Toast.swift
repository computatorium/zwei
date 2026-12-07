import AppKit

final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

enum Toast {
    private static var panel: HUDPanel?
    private static var hideWork: DispatchWorkItem?
    private static var seq = 0

    static func show(_ text: String, icon: String = "", kind: String = "", secs: Double = 0) {
        let t = Theme.current
        if Launcher.shared.visible && t.footer {
            Launcher.shared.footer.flash(text)
            return
        }
        let p = panel ?? make()
        panel = p
        let glass = p.contentView as! NSGlassEffectView
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 18, bottom: 0, right: 20)
        let symbol = icon.isEmpty ? (kind == "error" ? "symbol:exclamationmark.circle.fill" : kind == "warn" ? "symbol:exclamationmark.triangle.fill" : "symbol:checkmark.circle.fill") : icon
        if let img = Icons.image(symbol, size: 20) {
            let v = NSImageView(image: img)
            v.contentTintColor = kind == "error" ? .systemRed : kind == "warn" ? .systemOrange : .secondaryLabelColor
            stack.addArrangedSubview(v)
        }
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: t.toastSize, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        stack.addArrangedSubview(label)
        glass.contentView = stack
        let w = min(560, stack.fittingSize.width + 4)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? .zero
        let y = t.toastPosition == "top" ? area.maxY - area.height * 0.12 - 46 : t.toastPosition == "center" ? area.midY - 23 : area.minY + area.height * 0.12
        p.setFrame(NSRect(x: area.midX - w / 2, y: y, width: w, height: 46), display: true)
        seq += 1
        let n = seq
        let fresh = !p.isVisible || p.alphaValue < 1
        if fresh { p.alphaValue = 0 }
        p.orderFrontRegardless()
        let mid = CGPoint(x: w / 2, y: 23)
        if fresh { Motion.present(p, glass.layer, anchor: mid) } else { Motion.fade(glass.layer) }
        hideWork?.cancel()
        let work = DispatchWorkItem {
            Motion.dismiss(p, glass.layer, anchor: mid) { if seq == n { p.orderOut(nil) } }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (secs > 0 ? secs : t.toastSecs), execute: work)
    }

    private static func make() -> HUDPanel {
        let p = HUDPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let glass = HoverGlass()
        glass.cornerRadius = 23
        p.contentView = glass
        return p
    }
}

enum LargeType {
    private static var panel: HUDPanel?
    private static var monitor: Any?
    private static var shown = 0

    static func show(_ text: String) {
        Launcher.shared.hide()
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? .zero
        let maxW = area.width * 0.86
        let t = Theme.current
        var size: CGFloat = t.largeSize
        var attr: NSAttributedString
        repeat {
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            attr = NSAttributedString(string: text, attributes: [.font: NSFont(name: t.largeFont, size: size) ?? NSFont.systemFont(ofSize: size, weight: .medium), .paragraphStyle: para,
                                                                 .foregroundColor: NSColor.labelColor])
            size -= 8
        } while size > 24 && attr.boundingRect(with: CGSize(width: maxW, height: 10_000), options: [.usesLineFragmentOrigin]).height > area.height * 0.7
        let bounds = attr.boundingRect(with: CGSize(width: maxW, height: 10_000), options: [.usesLineFragmentOrigin])
        let w = min(maxW, ceil(bounds.width)) + 80, h = ceil(bounds.height) + 64
        let p = panel ?? HUDPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel = p
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .screenSaver
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let glass = HoverGlass()
        glass.cornerRadius = 36
        let label = NSTextField(wrappingLabelWithString: "")
        label.attributedStringValue = attr
        label.isSelectable = true
        let holder = NSView()
        label.frame = NSRect(x: 40, y: 32, width: w - 80, height: h - 64)
        holder.addSubview(label)
        glass.contentView = holder
        p.contentView = glass
        p.setFrame(NSRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h), display: true)
        let fresh = !p.isVisible
        if fresh { p.alphaValue = Motion.on ? 0 : 1 }
        p.makeKeyAndOrderFront(nil)
        if fresh { Motion.present(p, glass.layer, anchor: CGPoint(x: w / 2, y: h / 2)) } else { Fader.cancel(p); p.alphaValue = 1; p.ignoresMouseEvents = false }
        NSApp.activate()
        shown += 1
        if t.largeSecs > 0 {
            let n = shown
            DispatchQueue.main.asyncAfter(deadline: .now() + t.largeSecs) { if n == shown { hide() } }
        }
        monitor.map(NSEvent.removeMonitor)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { e in
            if e.type == .keyDown && e.modifierFlags.contains(.command) && Keys.chord(e) == "cmd+c" { return e }
            hide()
            return nil
        }
    }

    static func hide() {
        if let p = panel, p.isVisible {
            p.ignoresMouseEvents = true
            let v = p.contentView
            Motion.dismiss(p, v?.layer, anchor: CGPoint(x: (v?.bounds.midX ?? 0), y: (v?.bounds.midY ?? 0))) {
                if p.alphaValue == 0 || !Motion.on { p.orderOut(nil) }
                p.ignoresMouseEvents = false
            }
        }
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
    }
}
