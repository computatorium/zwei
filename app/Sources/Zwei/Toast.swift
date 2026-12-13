import AppKit

enum Toast {
    private static var panel: HUDPanel?
    private static var hideWork: DispatchWorkItem?
    private static var seq = 0

    static func show(_ text: String, icon: String = "", kind: String = "", secs: Double = 0) {
        let t = Theme.current
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        if Launcher.shared.showsFooter {
            hideWork?.cancel()
            if let panel, panel.isVisible {
                Fader.cancel(panel)
                panel.orderOut(nil)
            }
            Launcher.shared.footer.flash(text, kind: kind)
            return
        }
        let font = t.font(t.toastSize, .medium)
        let h = max(44, (UI.lineHeight(font) + UI.Space.l * 1.5).rounded())
        let p = panel ?? .overlay(level: .statusBar, radius: UI.Radius.hud)
        panel = p
        p.ignoresMouseEvents = true
        p.restyle()
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = UI.Space.s + 2
        stack.edgeInsets = NSEdgeInsets(top: 0, left: (h * 0.4).rounded(), bottom: 0, right: (h * 0.45).rounded())
        let symbol = icon.isEmpty ? (kind == "error" ? "symbol:exclamationmark.circle.fill" : kind == "warn" ? "symbol:exclamationmark.triangle.fill" : "symbol:checkmark.circle.fill") : icon
        if let img = Icons.image(symbol, size: (t.toastSize * 1.43).rounded()) {
            let v = NSImageView(image: img)
            v.contentTintColor = kind == "error" || kind == "warn" ? t.color(kind) : t.dim
            v.setAccessibilityElement(false)
            stack.addArrangedSubview(v)
        }
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = t.text
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        stack.addArrangedSubview(label)
        let area = Theme.mouseScreen?.visibleFrame ?? .zero
        let w = ceil(min(min(560, area.width - UI.Space.xl * 2), stack.fittingSize.width + 4))
        let y = t.toastPosition == "top" ? area.maxY - area.height * 0.12 - h : t.toastPosition == "center" ? area.midY - h / 2 : area.minY + area.height * 0.12
        p.setFrame(NSRect(x: area.midX - w / 2, y: y, width: w, height: h).integral, display: false)
        p.show(stack)
        seq += 1
        let n = seq
        let fresh = !p.isVisible || p.alphaValue < 1 || p.surface?.layer?.animation(forKey: "dismiss") != nil
        if fresh { p.alphaValue = 0 }
        p.orderFrontRegardless()
        let mid = CGPoint(x: (w / 2).rounded(), y: (h / 2).rounded())
        let layer = p.surface?.layer
        if fresh { Motion.present(p, layer, anchor: mid) } else { Motion.fade(layer) }
        hideWork?.cancel()
        let work = DispatchWorkItem {
            guard seq == n else { return }
            hideWork = nil
            Motion.dismiss(p, layer, anchor: mid) { if seq == n { p.orderOut(nil) } }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (secs > 0 ? secs : t.toastSecs), execute: work)
    }
}

enum LargeType {
    private static var panel: HUDPanel?
    private static var monitor: Any?
    private static var shown = 0

    static func show(_ text: String) {
        Launcher.shared.hide()
        let area = Theme.mouseScreen?.visibleFrame ?? .zero
        let maxW = area.width * 0.86
        let t = Theme.current
        var size: CGFloat = t.largeSize
        var attr: NSAttributedString
        repeat {
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            attr = NSAttributedString(string: text, attributes: [.font: NSFont(name: t.largeFont, size: size) ?? t.font(size, .medium), .paragraphStyle: para,
                                                                 .foregroundColor: t.text])
            size -= 8
        } while size > 24 && attr.boundingRect(with: CGSize(width: maxW, height: 10_000), options: [.usesLineFragmentOrigin]).height > area.height * 0.7
        let bounds = attr.boundingRect(with: CGSize(width: maxW, height: 10_000), options: [.usesLineFragmentOrigin])
        let w = min(maxW, ceil(bounds.width)) + UI.Space.xl * 2 + UI.Space.l * 2, h = ceil(bounds.height) + UI.Space.xl * 2 + UI.Space.l
        let p = panel ?? .overlay(level: .screenSaver, radius: UI.Radius.hud + UI.Space.m)
        panel = p
        p.restyle()
        let label = NSTextField(wrappingLabelWithString: "")
        label.attributedStringValue = attr
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        label.frame = NSRect(x: 38, y: 32, width: w - 76, height: h - 64)
        holder.addSubview(label)
        p.setFrame(NSRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h).integral, display: false)
        p.show(holder)
        let fresh = !p.isVisible
        if fresh { p.alphaValue = Motion.on ? 0 : 1 }
        p.makeKeyAndOrderFront(nil)
        if fresh {
            Motion.present(p, p.surface?.layer, anchor: CGPoint(x: w / 2, y: h / 2))
        } else {
            Fader.cancel(p)
            p.surface?.layer?.removeAnimation(forKey: "dismiss")
            p.alphaValue = 1
            p.ignoresMouseEvents = false
        }
        NSApp.activate()
        shown += 1
        if t.largeSecs > 0 {
            let n = shown
            DispatchQueue.main.asyncAfter(deadline: .now() + t.largeSecs) { if n == shown { hide() } }
        }
        monitor.map(NSEvent.removeMonitor)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { e in
            if e.type == .keyDown && Keys.chord(e) == "cmd+c" { NSPasteboard.copy(attr.string) }
            hide()
            return nil
        }
    }

    static func hide() {
        shown += 1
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
