import AppKit

final class LauncherPanel: NSPanel {
    var keyable = true
    override var canBecomeKey: Bool { keyable }
    override var canBecomeMain: Bool { false }
    /// Keeps the glass's active look while the panel fades out without key focus.
    @objc func _hasActiveAppearance() -> Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

enum Row {
    case section(String)
    case item(Int)
}

private struct ParentView {
    let text: String
    let expanded: Bool
    let id: String
    let index: Int?
    let rowOffset: CGFloat
    var caret: NSRange? = nil

    func selection(in items: [[String: Any]]) -> (index: Int?, found: Bool) {
        if !id.isEmpty, let match = items.firstIndex(where: { $0.str("id") == id }) {
            return (match, true)
        }
        guard !items.isEmpty, let index else { return (nil, id.isEmpty) }
        return (min(index, items.count - 1), id.isEmpty)
    }
}

private struct ActionPage {
    let title: String
    let items: [[String: Any]]
    let path: [Int]
    let parent: ParentView
}

private struct ActionNavigation {
    let id: Int
    let view: [String: Any]
    let generation: Int
    var pages: [ActionPage]

    func reply(text: String) -> [String: Any] {
        guard let page = pages.last else { return [:] }
        var section = ""
        let rows = page.items.enumerated().compactMap { index, descriptor -> [String: Any]? in
            let title = descriptor.str("name")
            if let header = descriptor["header"] as? String {
                section = header
                return nil
            }
            guard !title.isEmpty, text.isEmpty || title.localizedStandardContains(text) else { return nil }
            let path = page.path + [index]
            let key = descriptor.str("key")
            let children = descriptor.list("children")
            let disabled = descriptor.str("disabled")
            var row: [String: Any] = ["id": path.map(String.init).joined(separator: "."), "title": title,
                                      "icon": descriptor.str("icon").nilIfEmpty ?? (children.isEmpty ? "symbol:command" : "symbol:folder"),
                                      "section": section, "path": path]
            if !children.isEmpty {
                row["children"] = children
                row["badge"] = "›"
            }
            if !disabled.isEmpty { row["disabled"] = disabled }
            if descriptor.bool("checked"), children.isEmpty { row["badge"] = "✓" }
            if !key.isEmpty && key != "enter" && key != "right" { row["subtitle"] = Keys.display(key) }
            return row
        }
        let generation = -1 - pages.count
        let surface: [String: Any] = ["depth": view.int("depth") + pages.count, "gen": generation, "title": page.title,
                                      "placeholder": "Filter actions", "data": [
                                        "kind": "actions", "icon": "symbol:ellipsis.circle",
                                        "empty": ["title": "No Actions", "icon": "ellipsis.circle"],
                                      ]]
        return ["gen": generation, "items": rows, "view": surface]
    }
}

final class Launcher: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    static let shared = Launcher()

    let panel: LauncherPanel
    let backdrop: Backdrop
    let header = HeaderView()
    let scroll = NSScrollView()
    let table = ResultsTable()
    let footer = FooterView()
    let preview = PreviewView()
    let stage = StageView()
    let divider = Hairline()
    let strip = BarStrip()
    let answer = ItemCell()
    let seam = Hairline()

    private(set) var items: [[String: Any]] = []
    private(set) var rows: [Row] = []
    private var selectableRows: [Int] = []
    private(set) var view: [String: Any] = [:]
    private(set) var detail: [String: Any] = [:]
    private var gen = 0
    private var viewGen = -1
    private var parents: [Int: ParentView] = [:]
    private var restoringParent: ParentView?
    private var actionNavigation: ActionNavigation?
    private var monitor: Any?
    private var shownAt = Date.distantPast
    private var refreshQueued = false
    private var viewRefreshQueued = false
    private var presentation = 0
    private var previewDrag: Drag.Handle?
    private var tracedSelection = false
    var hideOnBlur = true
    let pill = SelectionPill()
    private lazy var frameTransition = FrameTransition(panel)
    private var glide = false
    private var edge: TopEdge?
    private var seeding: NSRect?
    private var headerFit = "?"

    var visible: Bool { panel.isVisible && !closing }
    var showsFooter: Bool { visible && !footer.isHidden && metrics.footer > 0 }
    var depth: Int { view.int("depth") }
    var inApp: Bool { view.dict("data").str("kind") == "app" }

    override init() {
        let theme = Theme.launcher
        let startupFrame = NSRect(x: 0, y: 0, width: theme.width, height: theme.headerHeight)
        panel = LauncherPanel(contentRect: startupFrame,
                              styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                              backing: .buffered, defer: true)
        backdrop = Backdrop(frame: startupFrame, theme: Theme.launcher)
        super.init()
        Theme.launcherWindow = panel
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .modalPanel
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.animationBehavior = .none
        panel.delegate = self
        panel.contentView = backdrop

        table.addTableColumn(NSTableColumn(identifier: .init("item")))
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.refusesFirstResponder = true
        table.setAccessibilityLabel("Search results")
        table.dataSource = self
        table.delegate = self
        table.launcher = self
        table.registerForDraggedTypes([.fileURL, .string, .URL])

        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false

        header.field.delegate = self
        header.update(view: [:])
        footer.onProblems = { Core.call("run", ["name": "zwei.problems"]) }
        header.onProblems = footer.onProblems
        header.crumb.onBack = { [weak self] in self?.pop() }
        stage.onClose = { [weak self] in self?.pop() }
        empty.isHidden = true
        empty.onAction = { Core.call("view.empty") }
        strip.isHidden = true
        strip.onPick = { [weak self] i in
            guard let self, !self.typing, self.selectableRows.indices.contains(i) else { return }
            self.select(self.selectableRows[i], scroll: false)
            self.activate()
        }
        answer.onPress = { [weak self] in
            guard let self, !self.typing, self.visible else { return false }
            self.activate()
            return true
        }
        answer.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(pickAnswer)))
        for v in [header, divider, scroll, strip, answer, seam, preview, stage, footer, empty] as [NSView] { backdrop.content.addSubview(v) }
        backdrop.registerForDraggedTypes([.fileURL, .string, .URL])
        backdrop.onDrop = { Drag.accept($0) }
        previewDrag = Drag.Handle(preview) { [weak self] point in
            self?.preview.dragSource(at: point)
        }
        Icons.onLoad = { [weak self] in
            self?.header.updateIcon()
            self?.preview.refreshIcon()
            self?.table.enumerateAvailableRowViews { row, _ in row.subviews.forEach { $0.needsDisplay = true } }
        }
        table.addSubview(pill, positioned: .below, relativeTo: nil)
        frameTransition.onStep = { [weak self] in self?.place() }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { _ in
            AppDelegate.shared?.configChanged("appearance")
        }
        NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { _ in
            AppDelegate.shared?.configChanged("appearance")
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.visible else { return }
            if let s = self.screen, !NSScreen.screens.contains(s) { self.screen = Launcher.targetScreen() }
            self.layout(animated: false)
        }
        applyTheme()
    }

    // MARK: visibility

    func toggle() { visible ? hide() : show() }

    private var screen: NSScreen?
    private var expanded = false
    private var collapsed: Bool {
        !expanded && depth == 0 && header.field.stringValue.isEmpty && !inApp && !Theme.launcher.singleLine
    }
    let empty = EmptyState()

    func show(query: String? = nil, keep: Bool = false) {
        let t0 = CACurrentMediaTime()
        Trace.key(t0)
        defer { if Trace.on { Trace.log(String(format: "show %.2f ms", (CACurrentMediaTime() - t0) * 1000)) } }
        finish()
        collect?.cancel()
        if actionNavigation != nil, query != nil || keep { _ = closeActions() }
        let fresh = !visible
        if fresh {
            presentation += 1
            refreshQueued = false
            viewRefreshQueued = false
            screen = Launcher.targetScreen()
            anchor = NSEvent.mouseLocation
            showNumberHints = false
            tracedSelection = false
            let keepFor = Theme.launcher.rememberFor
            if query == nil, keepFor > 0, Date().timeIntervalSince(hiddenAt) > keepFor { header.field.stringValue = "" }
            expanded = false
            shownAt = Date()
            if !keep, Theme.launcher.resetOnShow { resetViews() }
            viewGen = -1
        }
        if keep {
            prepareView(Core.dict("view.info"), text: query)
        } else if let query {
            header.field.stringValue = query
        }
        if fresh { panel.alphaValue = 1 }
        requery(animated: false, viewPrepared: true)
        if fresh, Trace.on { traceGeometry("before order") }
        restoreWindowLevel()
        if fresh { grow() }
        panel.makeKeyAndOrderFront(nil)
        focus(selectAll: fresh && Theme.launcher.selectOnShow)
        shownAt = Date()
        if fresh {
            if !metrics.mode.isEmpty { DispatchQueue.main.async { TopEdge.noteManagers() } }
            installMonitor()
            Core.call("event", ["name": "zwei.show"])
        }
    }

    func hide() { dismiss(animated: Motion.on) }

    private func dismiss(animated: Bool) {
        guard visible else {
            if !animated { finish() }
            return
        }
        SecretPrompt.dismiss()
        PadNode.flush(in: stage)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        Icons.cancelQueued()
        _ = closeActions()
        frameTransition.stop()
        typing = false
        restoringParent = nil
        detailWork?.cancel()
        detailWork = nil
        previewWork?.cancel()
        previewWork = nil
        preview.stop()
        hiddenAt = Date()
        closing = true
        if Theme.launcher.resetOnShow { resetViews() }
        if animated {
            panel.keyable = false
            panel.orderOut(nil)
            panel.orderFrontRegardless()
            panel.ignoresMouseEvents = true
            if !retract() { Motion.dismiss(panel, nil, anchor: .zero) { [weak self] in self?.finish() } }
        }
        finish(now: !animated)
        let gc = DispatchWorkItem { [weak self] in if self?.visible == false { Core.call("gc") } }
        collect = gc
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: gc)
        Core.call("event", ["name": "zwei.hide"])
    }

    private var collect: DispatchWorkItem?

    func hideForWindow() -> Bool {
        let usedLauncher = visible || closing
        dismiss(animated: false)
        return usedLauncher
    }

    var staysOpenForSettings: Bool { visible && !hideOnBlur }

    func yieldToSettings(_ window: NSWindow) {
        guard staysOpenForSettings, Theme.launcher.topMode.isEmpty else { return }
        if panel.level != .normal { panel.level = .normal }
        if window.isVisible { panel.order(.below, relativeTo: window.windowNumber) }
    }

    func restoreWindowLevel() {
        let level = Theme.launcher.topMode.isEmpty ? NSWindow.Level.modalPanel : TopEdge.level
        if panel.level != level { panel.level = level }
    }

    private var seed: NSRect? { metrics.mode == "island" || metrics.mode == "wings" ? edge?.seed : nil }

    private func grow() {
        guard Motion.on else { return }
        guard let seed else {
            Motion.fade(backdrop.content.layer, Motion.feel.fade, from: 0.65)
            return
        }
        guard Motion.moves else { Motion.present(panel, nil, anchor: .zero); return }
        let target = panel.frame
        let d = Motion.feel.show
        seeding = seed
        panel.setFrame(seed, display: false)
        place()
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 0
        a.duration = d
        a.timingFunction = CAMediaTimingFunction(name: .easeIn)
        backdrop.content.layer?.add(a, forKey: "grow")
        frameTransition.onDone = { [weak self] in
            self?.seeding = nil
            self?.place()
        }
        frameTransition.animate(to: target, duration: d, in: backdrop)
        if edge?.notch == nil { Motion.present(panel, nil, anchor: .zero) }
    }

    private func retract() -> Bool {
        guard let seed, Motion.moves else { return false }
        let d = Motion.feel.frame * 0.8
        seeding = seed
        NSAnimationContext.runAnimationGroup { c in
            c.duration = d * 0.5
            backdrop.content.animator().alphaValue = 0
        }
        frameTransition.onDone = { [weak self] in self?.finish() }
        frameTransition.animate(to: seed, duration: d, in: backdrop)
        if edge?.notch == nil { Fader.run(panel, to: 0, d, out: false) }
        return true
    }

    @objc private func pickAnswer() { if !typing { activate() } }

    private var closing = false

    private func finish(now: Bool = true) {
        guard closing, now else { return }
        Fader.cancel(panel)
        frameTransition.stop()
        seeding = nil
        backdrop.layer?.removeAllAnimations()
        backdrop.content.layer?.removeAnimation(forKey: "grow")
        backdrop.content.alphaValue = 1
        panel.orderOut(nil)
        closing = false
        panel.keyable = true
        panel.ignoresMouseEvents = false
        panel.alphaValue = 1
        stage.clear()
        preview.update(nil)
        strip.items = []
        answer.item = [:]
        answer.isHidden = true
        if Theme.launcher.clearOnHide { header.field.stringValue = "" }
        items = []
        rows = []
        selectableRows = []
        detail = [:]
        detailKey = ""
        footer.update(detail: [:], item: nil, view: [:])
        table.reloadData()
        pill.move(to: nil, animated: false)
    }

    private var hiddenAt = Date.distantPast
    private var anchor: NSPoint?

    static func targetScreen() -> NSScreen? {
        let all = NSScreen.screens
        switch Theme.launcher.screen {
        case "active": return NSScreen.main
        case "primary": return all.first
        case "second": return all.count > 1 ? all[1] : all.first
        case "third": return all.count > 2 ? all[2] : all.last
        default: return Theme.mouseScreen
        }
    }

    private func focus(selectAll: Bool = false) {
        panel.makeFirstResponder(inApp && !view.dict("data").bool("input") ? stage : header.field)
        defer { restoredCaret = nil }
        if let editor = header.field.currentEditor() {
            let n = header.field.stringValue.utf16.count
            if let range = restoredCaret, range.location <= n {
                editor.selectedRange = NSRange(location: range.location, length: min(range.length, n - range.location))
            } else {
                editor.selectedRange = selectAll ? NSRange(location: 0, length: n) : NSRange(location: n, length: 0)
            }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if visible { restoreWindowLevel() }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard visible, hideOnBlur, panel.attachedSheet == nil, Date().timeIntervalSince(shownAt) > 0.2, !Drag.active, NSApp.modalWindow == nil else { return }
        hide()
    }

    // MARK: data

    func prewarm() {
        Icons.warm()
        guard !panel.isVisible else { return }
        layout(animated: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    func scheduleRefresh(view changed: Bool) {
        guard visible else { return }
        viewRefreshQueued = viewRefreshQueued || changed
        guard !refreshQueued else { return }
        refreshQueued = true
        let turn = presentation
        DispatchQueue.main.async {
            guard self.presentation == turn else { return }
            self.refreshQueued = false
            let changed = self.viewRefreshQueued
            self.viewRefreshQueued = false
            guard self.visible else { return }
            if !changed, self.actionNavigation != nil { return }
            self.typing = false
            if self.header.field.stringValue.isEmpty && self.depth == 0 && !changed { self.expanded = self.expanded && !self.rows.isEmpty }
            if changed { self.syncView() } else { self.requery() }
        }
    }


    func requery(animated: Bool = true, viewPrepared: Bool = false) {
        let t0 = CACurrentMediaTime()
        defer {
            if Trace.on { Trace.log(String(format: "requery %.2f ms (%d rows) '%@'", (CACurrentMediaTime() - t0) * 1000, rows.count, header.field.stringValue)) }
        }
        let visibleRows = Theme.launcher.maxResults
        let text = header.field.stringValue
        let reply = actionNavigation?.reply(text: text)
            ?? Core.dict("query", ["text": text, "view": max(viewGen, 0), "limit": visibleRows, "collapsed": collapsed])
        if actionNavigation == nil, !viewPrepared, let incoming = reply["view"] as? [String: Any], incoming.int("depth") != depth {
            prepareView(incoming)
            requery(animated: animated, viewPrepared: true)
            return
        }
        let tq = CACurrentMediaTime()
        gen = reply.int("gen")
        let oldDepth = metrics.depth, oldViewGen = viewGen
        if let v = reply["view"] as? [String: Any] {
            view = v
            viewGen = v.int("gen")
            header.update(view: view)
        }
        let nav: CGFloat = animated && visible && depth != oldDepth ? (depth > oldDepth ? 1 : -1) : 0
        let selectedID = selectedItem.map { items[$0].str("id") }
        // Only a row the user moved to sticks; the default follows the top row as late results arrive.
        let stickyID = selectedItem.flatMap { $0 > 0 ? selectedID : nil }
        if header.field.stringValue != restoringParent?.text { restoringParent = nil }
        let restored = restoringParent
        if oldViewGen != viewGen || header.field.stringValue != lastText { Icons.cancelQueued() }
        items = collapsed ? [] : reply.list("items")
        header.field.setSpans(reply["spans"] as? [Any] ?? [], for: text)
        prefetchIcons()
        rebuildRows()
        answerIndex = -1
        strip.items = items
        footer.total = max(items.count, reply.int("total"))
        if actionNavigation == nil { footer.problems = reply.int("errors") }
        table.reloadData()
        var target = selectableRows.first
        if let restored {
            let selection = restored.selection(in: items)
            target = selection.index.map { selectableRows[$0] }
            if selection.found { restoringParent = nil }
        } else if animated, oldViewGen == viewGen, let stickyID, !stickyID.isEmpty, header.field.stringValue == lastText,
                  let index = items.firstIndex(where: { $0.str("id") == stickyID }) {
            target = selectableRows[index]
        }
        let tr = CACurrentMediaTime()
        select(target, scroll: restored == nil)
        let id = selectedItem.map { items[$0].str("id") }
        if oldDepth != depth || (lastText != text && id != selectedID) {
            previewWork?.cancel()
            previewWork = nil
            preview.update(nil)
        }
        lastText = text
        let td = CACurrentMediaTime()
        if Trace.on { Trace.log(String(format: "  core %.2f  reload %.2f  detail %.2f  engine %@us", (tq - t0) * 1000, (tr - tq) * 1000, (td - tr) * 1000, "\(reply.int("took_us"))")) }
        if inApp { stage.show(view: view) } else { stage.clear() }
        layout(animated: animated && visible)
        if !metrics.bar, let restored, let target { restoreScroll(to: target, offset: restored.rowOffset) }
        if nav != 0, Theme.launcher.animateResults, !inApp { Motion.slide(scroll.layer, nav) }
    }

    private var lastText = ""
    private var restoredCaret: NSRange?

    func syncView(text: String? = nil) {
        let info = Core.dict("view.info")
        if let actionNavigation, actionNavigation.generation == info.int("gen"), text == nil { return }
        let origin = closeActions()
        prepareView(info, text: text, parent: origin)
        requery(viewPrepared: true)
        focus()
    }

    private func parentView() -> ParentView {
        let index = selectedItem
        let offset = index.map { table.rect(ofRow: selectableRows[$0]).minY - table.visibleRect.minY } ?? 0
        return ParentView(text: header.field.stringValue, expanded: expanded, id: index.map { items[$0].str("id") } ?? "",
                          index: index, rowOffset: offset, caret: header.field.currentEditor()?.selectedRange)
    }

    private func restore(_ parent: ParentView) {
        restoringParent = parent
        restoredCaret = parent.caret
        header.field.stringValue = parent.text
        expanded = parent.expanded
    }

    private func prepareView(_ info: [String: Any], text: String? = nil, fallback: String? = nil, parent: ParentView? = nil) {
        guard info.int("gen") != viewGen else {
            if let text { header.field.stringValue = text }
            return
        }
        let next = info.int("depth")
        if next > depth, visible {
            parents[depth] = parent ?? parentView()
            restoringParent = nil
        } else if next < depth {
            restoringParent = text == nil ? parents[next] : nil
            restoredCaret = restoringParent?.caret
            parents = parents.filter { $0.key < next }
            expanded = restoringParent?.expanded ?? false
        }
        header.field.stringValue = text ?? restoringParent?.text ?? fallback ?? info.str("text")
        viewGen = -1
    }

    private func resetViews() {
        PadNode.flush(in: stage)
        _ = closeActions()
        parents.removeAll()
        restoredCaret = nil
        restoringParent = nil
        Core.call("view.reset")
    }

    private func restoreScroll(to row: Int, offset: CGFloat) {
        let clip = scroll.contentView
        var next = clip.bounds
        next.origin.y = table.rect(ofRow: row).minY - offset
        clip.scroll(to: clip.constrainBoundsRect(next).origin)
        scroll.reflectScrolledClipView(clip)
        pin(animated: false)
    }

    var selectedItem: Int? {
        guard table.selectedRow >= 0, table.selectedRow < rows.count, case let .item(i) = rows[table.selectedRow] else { return nil }
        return i
    }

    private func select(_ row: Int?, scroll: Bool = true) {
        let prev = table.selectedRow
        let origin = table.visibleRect.origin
        if let row {
            table.selectRowIndexes([row], byExtendingSelection: false)
            if metrics.bar { table.scrollRowToVisible(row) }
            else if scroll { table.scrollRowToVisible(row == 1 ? 0 : row) }
        } else {
            table.deselectAll(nil)
        }
        let animated = glide && table.visibleRect.origin == origin && prev != table.selectedRow
        glide = false
        pin(animated: animated)
        if animated, Theme.launcher.selection == "accent" {
            for r in [prev, table.selectedRow] where r >= 0 && r < rows.count {
                Motion.crossfade(table.view(atColumn: 0, row: r, makeIfNecessary: false)?.layer, Motion.feel.glide)
            }
        }
        scheduleDetail()
    }

    private func pin(animated: Bool) {
        syncAnswer()
        let r = table.selectedRow
        if metrics.bar {
            strip.selected = selectedItem ?? -1
            pill.move(to: nil, animated: false)
            return
        }
        let width = scroll.frame.width - LauncherLayout.pillInset * 2
        guard r >= 0, r < rows.count, width > 0 else { pill.move(to: nil, animated: false); return }
        let f = table.rect(ofRow: r)
        pill.move(to: LauncherLayout.selectionFrame(in: f, width: scroll.frame.width), animated: animated)
    }

    private var previewWork: DispatchWorkItem?
    private var detailWork: DispatchWorkItem?
    private var detailKey = ""
    private var previewMode = Theme.launcher.preview
    private var layoutMode = Theme.launcher.layout
    private var wingsOpen: Bool { expanded || depth > 0 || actionNavigation != nil }

    private func scheduleDetail() {
        guard detailWork == nil else { return }
        let w = DispatchWorkItem { [weak self] in self?.refreshDetail() }
        detailWork = w
        DispatchQueue.main.async(execute: w)
    }

    func ensureDetail() {
        if let w = detailWork, !w.isCancelled {
            w.cancel()
            refreshDetail()
        }
    }

    private func refreshDetail() {
        detailWork = nil
        let action = actionNavigation == nil ? nil : selectedItem.map { items[$0] }
        let key = "\(gen):" + (action?.str("id") ?? String(selectedItem ?? -1))
        if key == detailKey { return }
        detailKey = key
        if actionNavigation != nil {
            let group = !(action?.list("children") ?? []).isEmpty
            detail = ["actions": action == nil ? [] : [["name": group ? "Open Group" : "Run",
                                                        "key": group ? "right" : "enter", "drill": group]]]
            footer.update(detail: detail, item: action, view: view)
            return
        }
        detail = selectedItem.map { Core.dict("detail", ["index": $0, "gen": gen]) } ?? [:]
        footer.update(detail: detail, item: selectedItem.map { items[$0] }, view: view)
        previewWork?.cancel()
        let t = Theme.launcher
        let enabled = t.preview != "never" && !t.singleLine && !inApp && !(t.topMode == "wings" && !wingsOpen)
        let value = enabled ? detail["preview"].flatMap { $0 is NSNull ? nil : $0 } : nil
        let fallback = value == nil && enabled && t.preview == "always" ? selectedItem.map { items[$0] } : nil
        guard value != nil || fallback != nil else {
            if !preview.isHidden {
                preview.update(nil)
                layout(animated: true)
            }
            return
        }
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.visible, self.detailKey == key, !self.typing else { return }
            self.previewWork = nil
            let tt = CACurrentMediaTime()
            defer { Trace.log(String(format: "preview %.2f ms", (CACurrentMediaTime() - tt) * 1000)) }
            let had = !self.preview.isHidden
            if had { Motion.fade(self.preview.layer) }
            self.preview.update(value, fallback: fallback)
            if had != !self.preview.isHidden {
                self.layout(animated: true)
                if !had { Motion.fade(self.preview.layer, Motion.feel.xfade * 1.5, from: 0) }
            }
        }
        previewWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (preview.isHidden ? 0.12 : 0.04), execute: w)
    }

    func move(_ delta: Int, wraps: Bool = true) {
        let count = selectableRows.count
        guard count > 0 else { return }
        restoringParent = nil
        let index = (selectedItem ?? (delta > 0 ? -1 : count)) + delta
        let next = wraps ? ((index % count) + count) % count : max(0, min(index, count - 1))
        glide = Theme.launcher.glide && Motion.on && !repeating
        select(selectableRows[next])
    }

    func activate(key: String = "", path: [Int] = []) {
        guard let i = selectedItem else { return }
        if actionNavigation != nil {
            activateAction(items[i], groupsOnly: key == "right")
            return
        }
        restoringParent = nil
        detailKey = ""
        let q = header.field.stringValue
        if depth == 0, !q.isEmpty {
            history.removeAll { $0 == q }
            history.append(q)
            if history.count > 50 { history.removeFirst() }
        }
        let reply = Core.dict("activate", ["index": i, "gen": gen, "key": key, "path": path])
        finishActivation(reply)
    }

    private func finishActivation(_ reply: [String: Any]) {
        let toast = reply.str("toast")
        if !toast.isEmpty { footer.flash(toast) }
        if reply.bool("hide") {
            hide()
        } else if reply.bool("view") {
            syncView()
        } else if visible {
            requery()
        }
    }

    func pop() {
        PadNode.flush(in: stage)
        if var navigation = actionNavigation, let page = navigation.pages.last {
            if navigation.pages.count == 1 {
                _ = closeActions()
            } else {
                navigation.pages.removeLast()
                actionNavigation = navigation
                restore(page.parent)
            }
            detailKey = ""
            requery(viewPrepared: true)
            focus()
            return
        }
        let r = Core.dict("view.pop")
        guard r.bool("popped") else { return }
        prepareView(r.dict("view"), fallback: r.str("text"))
        requery(viewPrepared: true)
        focus()
    }

    // MARK: keys

    private func installMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] e in
            guard let self, e.window === self.panel else { return e }
            if e.type == .flagsChanged {
                self.updateNumberHints(e.modifierFlags)
                return e
            }
            return self.handle(e) ? nil : e
        }
    }

    private var repeating = false
    private var history: [String] = []
    private var showNumberHints = false

    private func updateNumberHints(_ flags: NSEvent.ModifierFlags) {
        let show = Theme.launcher.keyNumbers && flags.intersection([.command, .control, .option, .shift]) == .command
        guard show != showNumberHints else { return }
        showNumberHints = show
        table.enumerateAvailableRowViews { view, row in
            guard self.rows.indices.contains(row), case let .item(index) = self.rows[row] else { return }
            (view.view(atColumn: 0) as? ItemCell)?.numberHint = show && index < 9 ? index + 1 : nil
        }
    }

    private func handle(_ e: NSEvent) -> Bool {
        Trace.key(e.timestamp)
        let chord = Theme.launcher.key(Keys.chord(e))
        updateNumberHints(e.modifierFlags)
        repeating = e.isARepeat
        if let editor = header.field.currentEditor() as? NSTextView, editor.hasMarkedText() { return false }
        if typing {
            typing = false
            requery()
        }
        if inApp {
            if chord == "escape" && !stage.wantsEscape { pop(); return true }
            if chord == "left", !(panel.firstResponder is SegmentedNode), parents[depth - 1] != nil, atQueryEdge(e, end: false) {
                return stageBack(chord, e)
            }
            if chord == "cmd+w" { hide(); return true }
            if chord == "cmd+," { Settings.shared.show(page: nil); return true }
            if header.field.currentEditor() != nil && view.dict("data").bool("input") && !chord.hasPrefix("cmd+") {
                if ["up", "down", "enter", "tab"].contains(chord) { return stage.key(chord, e) }
                return false
            }
            return stage.key(chord, e)
        }
        let edits: [String: Selector] = ["cmd+a": #selector(NSText.selectAll(_:)), "cmd+c": #selector(NSText.copy(_:)),
                                         "cmd+x": #selector(NSText.cut(_:)), "cmd+v": #selector(NSText.paste(_:)),
                                         "cmd+z": #selector(EditActions.undo(_:)), "shift+cmd+z": #selector(EditActions.redo(_:))]
        if let sel = edits[chord], panel.firstResponder is NSTextView {
            if chord == "cmd+c", let editor = header.field.currentEditor(), editor.selectedRange.length == 0, selectedItem != nil,
               hasAction(chord) {
                activate(key: chord)
                return true
            }
            NSApp.sendAction(sel, to: nil, from: panel)
            return true
        }
        if Theme.launcher.topMode == "wings", !wingsOpen, ["down", "ctrl+n", "ctrl+j", "tab"].contains(chord) {
            expanded = true
            detailKey = ""
            requery()
            return true
        }
        if collapsed, chord == "up", let last = history.last {
            header.field.stringValue = last
            requery()
            focus(selectAll: true)
            return true
        }
        if collapsed, ["down", "ctrl+n", "ctrl+j", "tab"].contains(chord) {
            expanded = true
            requery()
            return true
        }
        switch chord {
        case "down", "ctrl+n": move(1)
        case "up", "ctrl+p": move(-1)
        case "ctrl+j" where Theme.launcher.keyVim: move(1)
        case "ctrl+k" where Theme.launcher.keyVim:
            // Kill-line has nothing to cut with the caret at the end, so Control-K moves only there.
            guard caretAtEnd else { return false }
            move(-1)
        case "home": move(-(selectedItem ?? selectableRows.count), wraps: false)
        case "end": move(selectableRows.count - 1 - (selectedItem ?? -1), wraps: false)
        case "cmd+[":
            guard depth > 0 || actionNavigation != nil else { return false }
            pop()
        case "tab":
            if hasAction("tab") { activate(key: "tab") } else { move(1) }
        case "shift+tab": move(-1)
        case "pagedown": move(strip.isHidden ? Theme.launcher.maxRows : strip.page, wraps: false)
        case "pageup": move(strip.isHidden ? -Theme.launcher.maxRows : -strip.page, wraps: false)
        case "enter": activate()
        case "right" where !strip.isHidden:
            guard atStripEdge(e) else { return false }
            move(1, wraps: false)
        case "left" where !strip.isHidden:
            guard atStripEdge(e), (selectedItem ?? 0) > 0 else { return false }
            move(-1, wraps: false)
        case "right":
            guard atQueryEdge(e, end: true), selectedItem != nil else { return false }
            if actionNavigation != nil { activate(key: "right") }
            else if hasDrill() { activate(key: "drill") }
            else { showActions() }
        case "left":
            guard depth > 0, atQueryEdge(e, end: false) else { return false }
            if actionNavigation != nil || parents[depth - 1] != nil { pop() }
            else if hasAction(chord) { activate(key: chord) }
            else { pop() }
        case "escape":
            if depth > 0 { pop() } else if !header.field.stringValue.isEmpty {
                header.field.stringValue = ""
                expanded = false
                requery()
            } else if expanded {
                expanded = false
                requery()
            } else { hide() }
        case "cmd+escape":
            resetViews()
            syncView(text: "")
        case "delete":
            guard header.field.stringValue.isEmpty, depth > 0 else { return false }
            pop()
        case "cmd+k":
            guard actionNavigation != nil else { showActions(); return true }
            _ = closeActions()
            detailKey = ""
            requery(viewPrepared: true)
            focus()
        case "cmd+y":
            if hasAction(chord) {
                activate(key: chord)
            } else if let file = selectedItem.map({ items[$0] })?.str("icon"), file.hasPrefix("file:") {
                Host.quicklook(String(file.dropFirst(5)))
            } else { return false }
        case "cmd+,": Settings.shared.show(page: nil)
        case "cmd+w": hide()
        default:
            if Theme.launcher.keyNumbers, chord.hasPrefix("cmd+"), let n = Int(chord.dropFirst(4)), (1...9).contains(n) {
                guard n <= selectableRows.count else { return false }
                select(selectableRows[n - 1])
                activate()
                return true
            }
            guard hasAction(chord) else { return false }
            activate(key: chord)
        }
        return true
    }

    private func stageBack(_ chord: String, _ event: NSEvent) -> Bool {
        let responder = panel.firstResponder
        let queryEditor = header.field.currentEditor()
        if responder is NSTextView, responder !== queryEditor { return false }
        if responder is NSControl, !(responder is ButtonNode) { return false }
        if stage.key(chord, event) { return true }
        guard responder == nil || responder === panel || responder === stage || responder === queryEditor
                || responder is ButtonNode else { return false }
        pop()
        return true
    }

    /// dmenu: ←/→ step through matches while the caret sits at the end of the query, and edit text otherwise.
    private func atStripEdge(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty && caretAtEnd
    }

    private var caretAtEnd: Bool {
        guard let editor = header.field.currentEditor() as? NSTextView else { return true }
        return editor.selectedRange.length == 0 && editor.selectedRange.location == editor.string.utf16.count
    }

    private func atQueryEdge(_ event: NSEvent, end: Bool) -> Bool {
        guard !event.isARepeat, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        guard let editor = header.field.currentEditor() as? NSTextView else { return true }
        return editor.selectedRange.length == 0 && editor.selectedRange.location == (end ? editor.string.utf16.count : 0)
    }

    private func hasDrill() -> Bool {
        ensureDetail()
        return detail.list("actions").contains { $0.bool("drill") && $0.str("disabled").isEmpty }
    }

    private func bound(_ chord: String, in actions: [[String: Any]]) -> Bool {
        actions.contains {
            $0.str("disabled").isEmpty && $0["enabled"] as? Bool != false
                && ($0.str("key") == chord || bound(chord, in: $0.list("children")))
        }
    }

    private func hasAction(_ chord: String) -> Bool {
        ensureDetail()
        return bound(chord, in: detail.list("actions"))
    }

    private var typing = false

    func controlTextDidChange(_ obj: Notification) {
        restoringParent = nil
        if inApp {
            Core.call("ui.event", ["app": view.dict("data").int("app"), "node": 0, "type": "query",
                                   "text": header.field.stringValue])
            stage.render()
            layout(animated: true)
            return
        }
        guard !typing else { return }
        typing = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.typing else { return }
            self.typing = false
            guard self.visible else { return }
            self.requery()
        }
    }

    // MARK: menus

    func menu(forRow row: Int) -> NSMenu? {
        guard actionNavigation == nil, row >= 0, row < rows.count, case .item = rows[row] else { return nil }
        restoringParent = nil
        select(row)
        ensureDetail()
        return Menus.build(detail.list("actions"), pick: actionPicker())
    }

    func showActions() {
        guard let i = selectedItem else { return }
        if actionNavigation != nil { activate(key: "right"); return }
        let snapshot = Core.dict("view.actions", ["index": i, "gen": gen])
        guard !snapshot.isEmpty else { return }
        let id = snapshot.int("id")
        let page = ActionPage(title: items[i].str("title"), items: snapshot.list("actions"), path: [], parent: parentView())
        actionNavigation = ActionNavigation(id: id, view: view, generation: Core.dict("view.info").int("gen"), pages: [page])
        openActionPage()
    }

    private func openActionPage() {
        restoredCaret = nil
        header.field.stringValue = ""
        restoringParent = nil
        detailKey = ""
        previewWork?.cancel()
        previewWork = nil
        preview.update(nil)
        requery(viewPrepared: true)
        focus()
    }

    @discardableResult
    private func closeActions() -> ParentView? {
        guard let navigation = actionNavigation, let origin = navigation.pages.first?.parent else { return nil }
        actionNavigation = nil
        if navigation.id != 0 { Core.call("view.actions.close", ["id": navigation.id]) }
        Icons.cancelQueued()
        view = navigation.view
        viewGen = navigation.generation
        detailKey = ""
        restore(origin)
        return origin
    }

    private func activateAction(_ item: [String: Any], groupsOnly: Bool) {
        guard var navigation = actionNavigation, let path = item["path"] as? [Int] else { return }
        let children = item.list("children")
        if groupsOnly, children.isEmpty { return }
        let disabled = item.str("disabled")
        if !disabled.isEmpty { footer.flash(disabled); return }
        if !children.isEmpty {
            navigation.pages.append(ActionPage(title: item.str("title"), items: children, path: path, parent: parentView()))
            actionNavigation = navigation
            openActionPage()
            return
        }
        let reply = Core.dict("view.actions.activate", ["id": navigation.id, "path": path])
        if reply.isEmpty {
            _ = closeActions()
            requery(viewPrepared: true)
            footer.flash("Actions changed. Open them again.")
            focus()
            return
        }
        let toast = reply.str("toast")
        if !toast.isEmpty { footer.flash(toast) }
        if reply.bool("hide") { hide() }
        else if reply.bool("view") { syncView() }
    }

    private func actionPicker() -> ([Int]) -> Void {
        let snapshot = gen
        let index = selectedItem
        return { [weak self] path in
            guard let self, self.visible else { return }
            guard self.gen == snapshot, self.selectedItem == index else {
                self.footer.flash("Results changed. Reopen Actions.")
                return
            }
            self.activate(path: path)
        }
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .section = rows[row] { return Theme.launcher.sectionHeight }
        return Theme.launcher.rowHeight
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .item = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("row")
        if let v = tableView.makeView(withIdentifier: id, owner: nil) as? RowView { return v }
        let v = RowView()
        v.identifier = id
        return v
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case let .section(title):
            let id = NSUserInterfaceItemIdentifier("section")
            let v = tableView.makeView(withIdentifier: id, owner: nil) as? SectionCell ?? SectionCell()
            v.identifier = id
            v.title = title
            return v
        case let .item(i):
            let id = NSUserInterfaceItemIdentifier("item")
            let v = tableView.makeView(withIdentifier: id, owner: nil) as? ItemCell ?? ItemCell()
            v.identifier = id
            v.item = items[i]
            v.onPress = accessiblePick(for: i)
            v.numberHint = showNumberHints && i < 9 ? i + 1 : nil
            return v
        }
    }

    private func accessiblePick(for index: Int) -> () -> Bool {
        let target = result(at: index)
        return { [weak self] in
            guard let self, self.selectableRows.indices.contains(index),
                  self.pointerResult(at: self.selectableRows[index]) == target,
                  self.items[index].str("disabled").isEmpty else { return false }
            self.select(self.selectableRows[index])
            self.activate()
            return true
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if let e = NSApp.currentEvent, [.leftMouseDown, .leftMouseUp, .rightMouseDown].contains(e.type) { scheduleDetail() }
    }

    // MARK: layout

    func applyTheme() {
        let t = Theme.launcher
        if previewMode != t.preview || layoutMode != t.layout {
            previewMode = t.preview
            layoutMode = t.layout
            detailKey = ""
            if t.preview != "never", !t.singleLine, visible { scheduleDetail() }
        }
        backdrop.apply(t)
        // The collapsed pill and the open list tint the same glass at the same size.
        backdrop.glassFloor = t.headerHeight + 1 + t.listInset * 2 + CGFloat(t.maxRows) * t.rowHeight + t.footerHeight
        header.apply(t)
        headerFit = "?"
        if visible { restoreWindowLevel() }
        preview.restyle()
        panel.hasShadow = t.shadow
        panel.invalidateShadow()
        if t.preview == "never" || t.singleLine {
            previewWork?.cancel()
            previewWork = nil
            preview.update(nil)
        }
        if !t.animate || t.reduceMotion {
            if closing { finish() }
            seeding = nil
            backdrop.content.layer?.removeAnimation(forKey: "grow")
            backdrop.content.layer?.removeAnimation(forKey: "fade")
            scroll.layer?.removeAllAnimations()
            preview.layer?.removeAllAnimations()
        }
        pill.updateLayer()
        empty.tint(text: t.text, dim: t.dim)
        for v in [divider, footer] as [NSView] { v.needsDisplay = true }
        if visible { prefetchIcons() }
        if renderedSections != showsSections {
            let index = selectedItem
            rebuildRows()
            table.reloadData()
            if let index, selectableRows.indices.contains(index) { select(selectableRows[index]) }
        } else {
            table.reloadData()
        }
        hideOnBlur = t.hideOnBlur
        if visible { layout(animated: false) }
    }

    private func prefetchIcons() {
        let t = Theme.launcher
        guard t.icons else { return }
        Icons.prefetch(items.prefix(t.maxRows + 2).map { $0.str("icon") }, size: t.iconSize)
    }

    func layout(animated: Bool) {
        if closing, frameTransition.running { return }
        let t = Theme.launcher
        let app = inApp
        edge = (t.topMode.isEmpty || (app && t.topMode != "island") ? nil : screen ?? NSScreen.main).map(TopEdge.init)
        let mode = edge == nil ? "" : t.topMode
        fitHeader(mode)
        let wings = mode == "wings"
        let line = wings && !wingsOpen
        let band = edge?.bar ?? 0
        let wing = edge.map { wingWidth($0, t) } ?? 0
        let bar = mode == "menubar" || (mode.isEmpty && t.singleLine && !app && actionNavigation == nil)
        let headerH = wings ? 0 : mode == "menubar" ? band : bar ? t.barHeight : t.headerHeight
        var width = LauncherLayout.panelWidth(t, split: false)
        var bodyH: CGFloat = 0
        let showEmpty = !app && !bar && !line && rows.isEmpty && (!header.field.stringValue.isEmpty || depth > 0)
        let showPreview = !bar && !line && !app && !rows.isEmpty && t.preview != "never" && !preview.isHidden
            && (!wings || wing * 2 >= 600)
        let stageSize = app ? stage.preferredSize(view: view) : .zero
        if app {
            width = max(stageSize.width + 24, 360)
            bodyH = stageSize.height + 24
        } else if !bar, !line, let lastRow = selectableRows.prefix(t.maxRows).last {
            bodyH = rows.prefix(lastRow + 1).reduce(t.listInset * 2) { $0 + (isSection($1) ? t.sectionHeight : t.rowHeight) }
        } else if showEmpty {
            fillEmpty()
            bodyH = empty.preferredHeight
        }
        if showPreview {
            width = LauncherLayout.panelWidth(t, split: true)
            bodyH = max(bodyH, LauncherLayout.minimumPreviewHeight)
        }
        let footerH = !bar && !line && !app && t.footer && (!rows.isEmpty || (showEmpty && t.problems && footer.problems > 0)) ? t.footerHeight : 0
        let lead = mode == "island" || wings ? band : 0
        let height = lead + headerH + bodyH + footerH + (bodyH > 0 && !wings ? 1 : 0)
        let inset = bar ? 0 : t.listInset
        if scroll.contentInsets.top != inset {
            scroll.contentInsets = NSEdgeInsets(top: inset, left: 0, bottom: inset, right: 0)
        }
        let scrollerStyle: NSScroller.Style = !bar && t.scrollbar == "always" ? .legacy : .overlay
        if scroll.scrollerStyle != scrollerStyle { scroll.scrollerStyle = scrollerStyle }
        let hasScroller = !bar && t.scrollbar != "hidden"
        if scroll.hasVerticalScroller != hasScroller { scroll.hasVerticalScroller = hasScroller }

        var m = Metrics(header: headerH, footer: footerH, split: showPreview, app: app, body: bodyH > 0, depth: depth,
                        stage: stageSize.width, bar: bar)
        let frame: NSRect
        if let e = edge {
            let s = mode == "menubar" ? 0 : e.shoulder
            let gap = e.notch?.width ?? 0
            let inner = mode == "menubar" ? e.frame.width : wings ? 2 * wing + gap
                : min(max(width, gap + 2 * e.housing + 120), e.frame.width - 2 * s - 24)
            let w = e.px(inner + 2 * s)
            let h = mode == "menubar" ? band : e.px(min(height, e.frame.height * 0.85))
            let x = mode == "menubar" ? e.frame.minX
                : e.notch.map { wings ? $0.minX - wing - s : e.px($0.midX - w / 2) } ?? e.px(e.frame.midX - w / 2)
            frame = NSRect(x: x, y: e.frame.maxY - h, width: w, height: h)
            m.mode = mode
            m.band = band
            m.shoulder = s
            m.housing = mode == "menubar" ? 0 : e.housing
            m.radius = mode == "menubar" ? 0 : line ? e.housing : max(e.housing, t.radius)
            m.wing = wing
            m.gap = gap
            m.gapX = mode == "menubar" ? e.notch.map { $0.minX - x } ?? 0 : s + wing
            m.width = w
            m.scale = e.scale
        } else {
            let area = (screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let docked = bar && t.docked
            width = docked ? area.width : min(width, area.width - 40)
            var midX = area.midX
            var topY = area.maxY - area.height * t.top
            if t.position == "center" {
                let full = bar || app ? height : headerH + 1 + t.listInset * 2 + CGFloat(t.maxRows) * t.rowHeight + (t.footer ? t.footerHeight : 0)
                topY = area.midY + max(height, full) / 2
            }
            if t.position == "mouse", let p = anchor {
                midX = max(area.minX + width / 2 + 20, min(area.maxX - width / 2 - 20, p.x))
                topY = max(area.minY + headerH + 20, min(area.maxY - 20, p.y + headerH / 2))
            }
            let margin: CGFloat = docked ? 0 : 20
            let minHeight = min(height, app ? height : headerH + t.listInset * 2 + t.sectionHeight + t.rowHeight * 3 + footerH)
            let top = min(area.maxY, max(topY, area.minY + margin + minHeight)).rounded()
            let h = min(height, max(headerH, top - area.minY - (docked ? 0 : 20))).rounded()
            frame = NSRect(x: (midX - width / 2).rounded(), y: top - h, width: width.rounded(), height: h)
        }

        backdrop.corner(edge == nil ? t.radius : 0)
        divider.isHidden = bodyH == 0
        scroll.isHidden = app || rows.isEmpty || line
        empty.isHidden = !showEmpty
        stage.isHidden = !app
        metrics = m
        if animated && Motion.moves && visible && frame != panel.frame {
            let duration = Motion.feel.frame * (frame.width == panel.frame.width ? 0.48 : 0.62)
            frameTransition.animate(to: frame, duration: duration, in: backdrop)
        } else {
            frameTransition.stop()
            if frame != panel.frame {
                panel.setFrame(frame, display: false)
                panel.invalidateShadow()
            }
        }
        place()
    }

    private func fillEmpty() {
        let q = header.field.stringValue
        let e = view.dict("data").dict("empty")
        if !q.isEmpty {
            empty.set(icon: "magnifyingglass", title: "No Results",
                      subtitle: depth > 0 ? "Try a shorter search or press Esc to go back." : "Try a shorter search or press Esc to clear it.", compact: true)
        } else {
            empty.set(icon: e.str("icon"), title: e.str("title").isEmpty ? "No Items" : e.str("title"), subtitle: e.str("subtitle"), action: e.str("action"))
        }
    }

    struct Metrics {
        var header: CGFloat = 58, footer: CGFloat = 0, split = false, app = false, body = false, depth = 0, stage: CGFloat = 0, bar = false
        var mode = "", band: CGFloat = 0, shoulder: CGFloat = 0, housing: CGFloat = 0, radius: CGFloat = 0
        var wing: CGFloat = 0, gap: CGFloat = 0, gapX: CGFloat = 0, width: CGFloat = 0, scale: CGFloat = 1
    }
    private(set) var metrics = Metrics()

    private func place() {
        let b = backdrop.bounds
        let m = metrics
        let t = Theme.launcher
        strip.isHidden = !m.bar
        seam.isHidden = m.mode != "wings" || m.gap > 0
        outline(b, m)
        if m.bar {
            let hasResults = !items.isEmpty
            let left = m.gap > 0 ? m.gapX - 8 : b.width
            let text = header.field.stringValue as NSString
            let need = ceil(text.size(withAttributes: [.font: header.field.font ?? t.font(t.querySize)]).width)
                + t.padding * 2 + (t.icons ? t.iconSize + UI.Space.m : 0) + UI.Space.s
            let queryWidth = hasResults ? min(max(LauncherLayout.barQueryWidth(left), need), (left * 0.6).rounded(), left) : left
            header.problems = t.problems ? footer.problems : 0
            header.frame = NSRect(x: 0, y: 0, width: queryWidth, height: b.height)
            divider.frame = NSRect(x: queryWidth, y: 0, width: 1, height: b.height)
            divider.isHidden = true
            footer.isHidden = true
            empty.isHidden = true
            scroll.frame = .zero
            scroll.isHidden = true
            strip.frame = hasResults ? NSRect(x: queryWidth, y: 0, width: b.width - queryWidth, height: b.height) : .zero
            strip.notch = m.gap > 0 ? (m.gapX - queryWidth - 4)...(m.gapX + m.gap - queryWidth + 4) : nil
            pin(animated: false)
            return
        }
        var a = b
        if m.mode == "island" || m.mode == "wings" {
            a = NSRect(x: m.shoulder, y: 0, width: max(0, b.width - 2 * m.shoulder), height: max(0, b.height - m.band))
        }
        let rule: CGFloat = m.mode == "wings" ? 0 : 1
        if m.mode == "wings" {
            let dx = ((b.width - m.width) / 2).rounded(), y = b.height - m.band
            header.problems = t.problems ? footer.problems : 0
            header.frame = NSRect(x: dx + m.shoulder, y: y, width: m.wing, height: m.band)
            answer.frame = NSRect(x: dx + m.gapX + m.gap, y: y, width: m.wing, height: m.band)
            let hair = 1 / m.scale, h = (m.band * 0.5).rounded()
            seam.frame = NSRect(x: dx + m.gapX - hair / 2, y: y + ((m.band - h) / 2).rounded(), width: hair, height: h)
        } else {
            header.problems = m.footer == 0 && t.problems ? footer.problems : 0
            header.frame = NSRect(x: a.minX, y: a.maxY - m.header, width: a.width, height: m.header)
        }
        syncAnswer()
        divider.isHidden = !m.body || rule == 0
        divider.frame = NSRect(x: a.minX, y: a.maxY - m.header - 1, width: a.width, height: 1)
        let available = max(0, a.height - m.header - rule)
        footer.isHidden = m.footer == 0 || available <= m.footer
        footer.frame = NSRect(x: a.minX, y: a.minY, width: a.width, height: m.footer)
        let body = NSRect(x: a.minX, y: a.minY + m.footer, width: a.width, height: max(0, available - m.footer))
        let list = LauncherLayout.listFrame(in: body, theme: t, split: m.split)
        scroll.frame = list
        preview.frame = NSRect(x: t.previewLeft ? body.minX : list.maxX, y: body.minY,
                               width: body.width - list.width, height: body.height)
        let sw = max(0, min(body.width - 24, m.stage))
        stage.frame = m.app ? NSRect(x: body.minX + ((body.width - sw) / 2).rounded(), y: body.minY + 12, width: sw, height: max(0, body.height - 24)) : body
        empty.frame = NSRect(x: scroll.frame.minX, y: body.minY, width: scroll.frame.width, height: body.height)
        if table.selectedRow >= 0, pill.alphaValue == 0 || pill.frame.width != list.width - LauncherLayout.pillInset * 2 { pin(animated: false) }
        if Trace.on, !tracedSelection, pill.alphaValue > 0 {
            tracedSelection = true
            traceGeometry("first selection")
        }
    }

    /// One shape for every state, from the seed to fully open: shoulders and corners follow the growth.
    private func outline(_ b: NSRect, _ m: Metrics) {
        guard !m.mode.isEmpty else { backdrop.outline(nil); return }
        var p: CGFloat = 1
        if let s = seeding, m.width > s.width { p = max(0, min(1, (b.width - s.width) / (m.width - s.width))) }
        let px = { (v: CGFloat) in (v * m.scale).rounded() / m.scale }
        let r = px(m.housing + (m.radius - m.housing) * p), s = px(m.shoulder * p)
        if m.mode == "island" {
            let x0 = edge?.notch.map { $0.minX - panel.frame.minX } ?? 0
            backdrop.outline(TopShape.island(b.size, column: x0, m.gap, band: m.band, fillet: px(m.housing * p),
                                             shoulder: s, radius: r), band: m.band)
        } else {
            backdrop.outline(TopShape.path(b.size, shoulder: s, radius: r), band: m.band)
        }
    }

    private var answerGen = 0
    private var answerIndex = -1

    private func syncAnswer() {
        guard metrics.mode == "wings", let index = selectedItem else {
            answer.isHidden = true
            return
        }
        if answer.isHidden || answerGen != gen || answerIndex != index {
            answerGen = gen
            answerIndex = index
            answer.item = items[index]
        }
        answer.isHidden = false
    }

    private func fitHeader(_ mode: String) {
        let band = edge?.bar ?? 0
        let key = mode == "menubar" || mode == "wings" ? "\(mode)\(band)" : ""
        guard key != headerFit else { return }
        headerFit = key
        let t = key.isEmpty ? Theme.launcher : Theme.launcher.fitted(to: band)
        header.apply(t)
        strip.previewTheme = key.isEmpty ? nil : t
        answer.previewTheme = t
    }

    private func wingWidth(_ e: TopEdge, _ t: Theme) -> CGFloat {
        let room = e.notch.map { min($0.minX - e.frame.minX, e.frame.maxX - $0.maxX) } ?? e.frame.width / 2
        return e.px(max(160, min(t.width / 2, room - e.shoulder - 8)))
    }

    private func traceGeometry(_ phase: String) {
        let outer = backdrop.layer
        let glass = backdrop.subviews.lazy.compactMap { $0 as? NSGlassEffectView }.first
        let row = pill.alphaValue > 0 ? pill.layer?.cornerRadius : nil
        let overlay = backdrop.content.layer?.backgroundColor?.alpha ?? 0
        let appearance = "\(backdrop.effectiveAppearance.name.rawValue)/\(backdrop.content.effectiveAppearance.name.rawValue)"
        Trace.log("launcher geometry \(phase) height=\(backdrop.bounds.height) outer=\(outer?.cornerRadius ?? -1) glass=\(glass?.cornerRadius ?? -1) clip=\(outer?.masksToBounds ?? false) row=\(row ?? -1) requested=\(Theme.launcher.radius)/\(Theme.launcher.selectionRadius) alpha=\(panel.alphaValue) overlay=\(overlay) appearance=\(appearance)")
    }

    fileprivate struct PointerResult: Equatable {
        let id: String
        let presentation: Int
        let index: Int
        let view: Int
        let query: String
        let actions: Int?
        let path: [Int]?
    }

    fileprivate func pointerResult(at row: Int) -> PointerResult? {
        guard visible, !typing, rows.indices.contains(row), case let .item(index) = rows[row] else { return nil }
        return result(at: index)
    }

    private func result(at index: Int) -> PointerResult {
        PointerResult(id: items[index].str("id"), presentation: presentation, index: index, view: viewGen, query: header.field.stringValue,
                             actions: actionNavigation?.id, path: actionNavigation?.pages.last?.path)
    }

    fileprivate func pressResult(at row: Int) -> PointerResult? {
        guard let result = pointerResult(at: row) else { return nil }
        restoringParent = nil
        select(row, scroll: false)
        return result
    }

    fileprivate func releaseResult(_ result: PointerResult, at row: Int) {
        guard pointerResult(at: row) == result else { return }
        select(row, scroll: false)
        activate()
    }

    fileprivate func dragWriters(for result: PointerResult) -> [NSPasteboardWriting] {
        let index = result.index
        guard actionNavigation == nil, selectableRows.indices.contains(index),
              pointerResult(at: selectableRows[index]) == result,
              items[index].bool("drag"), items[index].str("disabled").isEmpty else { return [] }
        let payload = Core.dict("detail", ["index": index, "gen": gen]).dict("drag")
        return Drag.writers(payload)
    }

    func hover(_ row: Int) {
        guard Theme.launcher.hoverSelect, row >= 0, row < rows.count, row != table.selectedRow, case .item = rows[row] else { return }
        restoringParent = nil
        glide = Theme.launcher.glide && Motion.on
        select(row, scroll: false)
    }

    private var showsSections: Bool { Theme.launcher.sections && (!Theme.launcher.singleLine || actionNavigation != nil) }
    private var renderedSections = true

    private func rebuildRows() {
        renderedSections = showsSections
        var out: [Row] = []
        selectableRows.removeAll(keepingCapacity: true)
        var section = ""
        for (i, item) in items.enumerated() {
            let s = item.str("section")
            if s != section {
                section = s
                if !s.isEmpty && renderedSections { out.append(.section(s)) }
            }
            selectableRows.append(out.count)
            out.append(.item(i))
        }
        rows = out
    }

    private func isSection(_ r: Row) -> Bool {
        if case .section = r { return true }
        return false
    }
}

final class ResultsTable: NSTableView {
    private struct Press {
        let point: NSPoint
        let result: Launcher.PointerResult
        let click: Bool

        func moved(to location: NSPoint) -> Bool {
            hypot(location.x - point.x, location.y - point.y) >= Drag.threshold
        }
    }

    weak var launcher: Launcher?
    private var lastMouse = NSPoint(x: -1, y: -1)
    private var area: NSTrackingArea?
    private let dragSource = Drag.Source()
    private var press: Press?
    private var trackingPress = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(a)
        area = a
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let p = event.locationInWindow
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        trackingPress = false
        press = nil
        guard modifiers.isEmpty, let result = launcher?.pressResult(at: row(at: convert(p, from: nil))) else {
            super.mouseDown(with: event)
            return
        }
        press = Press(point: p, result: result, click: event.clickCount == 1)
        trackingPress = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard trackingPress else { super.mouseDragged(with: event); return }
        guard let press, press.moved(to: event.locationInWindow) else { return }
        self.press = nil
        guard let writers = launcher?.dragWriters(for: press.result), !writers.isEmpty else { return }
        trackingPress = false
        let anchor = convert(press.point, from: nil)
        let session = beginDraggingSession(with: writers.map { Drag.item($0, at: anchor) }, event: event, source: dragSource)
        session.draggingFormation = .pile
    }

    override func mouseUp(with event: NSEvent) {
        guard trackingPress else { super.mouseUp(with: event); return }
        let press = self.press
        self.press = nil
        trackingPress = false
        let p = event.locationInWindow
        guard let press, press.click, !press.moved(to: p) else { return }
        launcher?.releaseResult(press.result, at: row(at: convert(p, from: nil)))
    }

    override func mouseMoved(with e: NSEvent) {
        guard !trackingPress, !Drag.active else { return }
        let screen = NSEvent.mouseLocation
        guard screen != lastMouse else { return }
        let first = lastMouse.x < 0
        lastMouse = screen
        if first { return }
        launcher?.hover(row(at: convert(e.locationInWindow, from: nil)))
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        launcher?.menu(forRow: row(at: convert(event.locationInWindow, from: nil)))
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        (sender.draggingSource as? Drag.Source) === dragSource ? [] : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        (sender.draggingSource as? Drag.Source) === dragSource ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { Drag.accept(sender) }
}

enum LauncherLayout {
    static let minimumPreviewHeight: CGFloat = 176
    static let pillInset: CGFloat = 8

    static func panelWidth(_ theme: Theme, split: Bool) -> CGFloat {
        split ? max(theme.width, min(theme.width * 1.42, 1040)) : theme.width
    }

    static func listFrame(in body: NSRect, theme: Theme, split: Bool) -> NSRect {
        let minimum = min(body.width * 0.55, max(240, theme.padding * 2 + (theme.icons ? theme.iconSize + 12 : 0) + 172))
        let width = split ? floor(max(minimum, body.width * (1 - theme.previewWidth))) : body.width
        return NSRect(x: split && theme.previewLeft ? body.maxX - width : body.minX, y: body.minY,
                      width: width, height: body.height)
    }

    static func barQueryWidth(_ width: CGFloat) -> CGFloat { floor(min(width * 0.42, max(240, width * 0.3))) }

    static func selectionFrame(in row: NSRect, width: CGFloat) -> NSRect {
        NSRect(x: row.minX + pillInset, y: row.minY + 1, width: max(0, width - pillInset * 2), height: max(0, row.height - 2))
    }
}

final class BarStrip: DrawnView {
    var previewTheme: Theme? { didSet { widths.removeAll(keepingCapacity: true); needsDisplay = true } }
    var items: [[String: Any]] = [] {
        didSet {
            first = 0
            hits.removeAll(keepingCapacity: true)
            widths.removeAll(keepingCapacity: true)
            needsDisplay = true
        }
    }
    private var widths: [Int: CGFloat] = [:]
    var selected = -1 { didSet { if selected != oldValue { needsDisplay = true } } }
    var onPick: ((Int) -> Void)?
    /// A stretch the matches jump over, such as the notch.
    var notch: ClosedRange<CGFloat>? { didSet { if notch != oldValue { needsDisplay = true } } }
    private var first = 0
    private var hits: [(Int, NSRect)] = []
    var page: Int { max(1, hits.count) }
    private let arrow: CGFloat = 20
    private let gap: CGFloat = 2

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let hit = hits.first(where: { $0.1.contains(p) }) { onPick?(hit.0) }
    }

    private func label(_ item: [String: Any], _ t: Theme, ink: NSColor?) -> NSAttributedString {
        let disabled = !item.str("disabled").isEmpty
        let s = NSMutableAttributedString(string: item.str("title"), attributes: [
            .font: t.font(), .foregroundColor: ink ?? (disabled ? t.faint : t.text),
        ])
        if t.subtitles, !item.str("subtitle").isEmpty {
            s.append(NSAttributedString(string: "  " + item.str("subtitle"), attributes: [
                .font: t.font(t.subtitleSize), .foregroundColor: ink?.withAlphaComponent(0.78) ?? t.dim,
            ]))
        }
        return s
    }

    private func icon(_ t: Theme) -> CGFloat { t.icons ? max(0, min(t.iconSize, bounds.height - 8)) : 0 }

    private func width(_ index: Int, _ t: Theme) -> CGFloat {
        if widths[index] == nil { widths[index] = ceil(label(items[index], t, ink: nil).size().width) + 20 }
        let i = icon(t)
        return min((widths[index] ?? 0) + (i > 0 ? i + 8 : 0), max(80, bounds.width * 0.45))
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = previewTheme ?? Theme.launcher
        hits = []
        guard !items.isEmpty else { return }
        if items.indices.contains(selected) {
            let previous = first
            first = selected
            var x = bounds.maxX - arrow
            while first >= previous {
                let w = width(first, t)
                if let g = notch, x > g.lowerBound, x - w < g.upperBound { x = g.lowerBound }
                if x - w < arrow {
                    first = min(first + 1, selected)
                    break
                }
                x -= w + gap
                if first == previous { break }
                first -= 1
            }
            setAccessibilityElement(true)
            setAccessibilityRole(.staticText)
            setAccessibilityLabel("\(items[selected].str("title")), \(selected + 1) of \(items.count)")
        }
        first = min(first, items.count - 1)
        let inset: CGFloat = t.selectionRadius > 0 ? 4 : 0
        let dark = effectiveAppearance.isDark
        var x = arrow
        var more = false
        for i in first..<items.count {
            let needed = width(i, t)
            if let g = notch, x < g.upperBound, x + needed > g.lowerBound { x = max(x, g.upperBound) }
            let w = min(needed, bounds.maxX - arrow - x)
            if w <= 0 || (i > first && w < needed) { more = true; break }
            let r = NSRect(x: x, y: inset, width: w, height: bounds.height - inset * 2)
            let on = i == selected
            if on { t.paintSelection(r, dark: dark) }
            let ink: NSColor? = on && t.selection == "accent" ? t.onAccent : nil
            var tx = r.minX + 10
            let size = icon(t)
            if size > 0, let img = Icons.artwork(items[i].str("icon"), size: size, fallback: "command") {
                let ir = NSRect(x: tx, y: ((bounds.height - size) / 2).rounded(), width: size, height: size)
                Icons.draw(img, in: ir, tint: img.isTemplate ? (ink ?? t.text) : nil, alpha: 1)
                tx += size + 8
            }
            let s = NSMutableAttributedString(attributedString: label(items[i], t, ink: ink))
            let p = NSMutableParagraphStyle()
            p.lineBreakMode = .byTruncatingTail
            s.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: s.length))
            let h = ceil(s.size().height)
            s.draw(with: NSRect(x: tx, y: ((bounds.height - h) / 2).rounded(), width: max(0, r.maxX - 10 - tx), height: h),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            hits.append((i, r))
            x += w + gap
        }
        func mark(_ text: String, _ x: CGFloat) {
            let s = NSAttributedString(string: text, attributes: [.font: t.font(), .foregroundColor: t.dim])
            s.draw(at: NSPoint(x: x + (arrow - s.size().width) / 2, y: ((bounds.height - s.size().height) / 2).rounded()))
        }
        if first > 0 { mark("<", 0) }
        if more { mark(">", bounds.maxX - arrow) }
    }
}

final class Hairline: DrawnView {
    var previewTheme: Theme? { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.width >= bounds.height ? NSRect(x: 0, y: bounds.maxY - px, width: bounds.width, height: 0)
            : NSRect(x: 0, y: 0, width: 0, height: bounds.height)
        UI.hairline(r, in: self, theme: previewTheme ?? Theme.launcher)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }
}

final class RowView: NSTableRowView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var isSelected: Bool {
        didSet {
            guard isSelected != oldValue else { return }
            subviews.forEach {
                $0.setAccessibilitySelected(isSelected)
                if Theme.launcher.selection == "accent" { $0.needsDisplay = true }
            }
        }
    }
    override var isEmphasized: Bool { get { true } set {} }

    override func drawBackground(in dirtyRect: NSRect) {}
}

final class SectionCell: DrawnView {
    var previewTheme: Theme? { didSet { needsDisplay = true } }
    var title = "" {
        didSet {
            needsDisplay = true
            setAccessibilityElement(true)
            setAccessibilityRole(.staticText)
            setAccessibilityLabel(title)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = previewTheme ?? Theme.launcher
        let s = NSAttributedString(string: title, attributes: [
            .font: t.font(t.sectionSize, .semibold), .foregroundColor: t.dim,
        ])
        let x = max(t.padding, LauncherLayout.pillInset + UI.Space.s)
        s.draw(with: NSRect(x: x, y: ((bounds.height - s.size().height) / 2).rounded(), width: max(0, bounds.width - x * 2), height: ceil(s.size().height)),
               options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

private struct AliasBadge {
    enum Match: String { case exact, prefix, ambiguous }
    let text: String
    let match: Match?

    init?(_ item: [String: Any]) {
        match = Match(rawValue: item.str("alias_match"))
        let raw = item.str("matched_alias")
        text = raw.isEmpty ? item.str("alias") : raw
        if text.isEmpty { return nil }
    }

    var label: String {
        switch match {
        case .exact: "Exact alias \(text)"
        case .prefix: "Alias prefix \(text)"
        case .ambiguous: "Shared alias \(text)"
        case nil: "Alias \(text)"
        }
    }

    var title: String { match == .ambiguous ? "Shared · \(text)" : text }
}

final class ItemCell: DrawnView {
    var previewTheme: Theme? { didSet { needsDisplay = true } }
    var previewSelected: Bool? { didSet { needsDisplay = true } }
    var onPress: (() -> Bool)?
    var numberHint: Int? { didSet { if numberHint != oldValue { needsDisplay = true } } }
    var item: [String: Any] = [:] {
        didSet {
            needsDisplay = true
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityEnabled(item.str("disabled").isEmpty)
            let extra = item.str("disabled").isEmpty ? item.str("subtitle") : item.str("disabled")
            let alias = AliasBadge(item)
            let state = item.str("mark") == "running" ? "Running" : item.str("mark") == "on" ? "On" : ""
            let fields = [item.str("title"), extra, alias?.label ?? "", item.str("badge"), state].filter { !$0.isEmpty }
            toolTip = fields.joined(separator: "\n")
            setAccessibilityLabel(fields.joined(separator: ", "))
        }
    }

    private var selected: Bool { previewSelected ?? (superview as? NSTableRowView)?.isSelected ?? false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func accessibilityPerformPress() -> Bool {
        item.str("disabled").isEmpty && (onPress?() ?? false)
    }

    override func draw(_ dirtyRect: NSRect) {
        let tt = CACurrentMediaTime()
        defer { if Trace.on { let d = (CACurrentMediaTime() - tt) * 1000; Trace.draws += 1; Trace.drawMs += d; if d > 1 { Trace.log(String(format: "draw %@ %.2f ms", item.str("title"), d)) } } }
        let t = previewTheme ?? Theme.launcher
        let disabled = !item.str("disabled").isEmpty
        let onAccent = selected && t.selection == "accent"
        let ink = t.onAccent
        let (primary, secondary) = UI.ink(t, selected: selected, disabled: disabled)
        var x = max(t.padding, LauncherLayout.pillInset + UI.Space.s)
        let h = bounds.height
        if t.icons {
            let size = t.iconSize
            let r = NSRect(x: x, y: ((h - size) / 2).rounded(), width: size, height: size)
            let spec = item.str("icon")
            let inner = (size * 0.8).rounded()
            let ri = r.insetBy(dx: (size - inner) / 2, dy: (size - inner) / 2)
            if item.bool("plugin_symbol"), t.iconStyle == "tile", spec.hasPrefix("symbol:"), let tile = Icons.tile(String(spec.dropFirst(7)), size: inner) {
                tile.draw(in: ri, from: .zero, operation: .sourceOver, fraction: disabled ? 0.4 : 1, respectFlipped: true, hints: nil)
            } else if let img = Icons.artwork(spec, size: size, fallback: "command") {
                Icons.draw(img, in: img.isTemplate ? ri : r, tint: img.isTemplate ? (onAccent ? ink : t.text) : nil, alpha: disabled ? 0.4 : 1)
            }
            if item.str("mark") == "running" || item.str("mark") == "on" {
                (onAccent ? ink : t.dim).setFill()
                NSBezierPath(ovalIn: NSRect(x: x - 9, y: h / 2 - 2, width: 4, height: 4)).fill()
            }
            x += size + 12
        }
        var right = bounds.width - max(t.padding, LauncherLayout.pillInset + UI.Space.s)
        if let numberHint {
            let s = NSAttributedString(string: "⌘\(numberHint)",
                                       attributes: [.font: t.font(12, .medium), .foregroundColor: secondary])
            right -= ceil(s.size().width)
            s.draw(at: NSPoint(x: right, y: ((h - s.size().height) / 2).rounded()))
            right -= 14
        }
        let badge = item.str("badge")
        if !badge.isEmpty && t.badges {
            let s = NSAttributedString(string: badge, attributes: [.font: t.font(12), .foregroundColor: secondary])
            let w = min(ceil(s.size().width), bounds.width * 0.3)
            s.draw(with: NSRect(x: right - w, y: (h - s.size().height) / 2, width: w, height: s.size().height),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            right -= w + 14
        }
        let titleText = item.str("title")
        let sub = disabled ? item.str("disabled") : (t.subtitles ? item.str("subtitle") : "")
        let titleHeight = UI.lineHeight(t.font())
        let subHeight = UI.lineHeight(t.font(t.subtitleSize))
        let stacked = t.stacked && !sub.isEmpty && h >= titleHeight + subHeight + 3
        let topY = ((h - titleHeight + (stacked ? subHeight + 1 : 0)) / 2).rounded()
        let title = NSMutableAttributedString(string: titleText, attributes: [.font: t.font(nil, stacked ? .medium : .regular), .foregroundColor: primary])
        if let hl = item["hl"] as? [Int], !disabled, t.highlight {
            var attrs: [NSAttributedString.Key: Any] = [.font: t.font(nil, .bold)]
            switch t.matchStyle {
            case "underline": attrs = [.underlineStyle: NSUnderlineStyle.single.rawValue]
            case "color" where !onAccent:
                let bg = t.background ?? .windowBackgroundColor
                if Theme.contrast(t.accent, bg) >= 4.5 { attrs[.foregroundColor] = t.accent }
            default: break
            }
            var start = 0, hit = 0
            for (i, character) in titleText.enumerated() {
                guard hit < hl.count else { break }
                let length = character.utf16.count
                if hl[hit] == i {
                    title.addAttributes(attrs, range: NSRange(location: start, length: length))
                    hit += 1
                }
                start += length
            }
        }
        if let alias = AliasBadge(item) {
            let tw = ceil(title.size().width)
            let size = max(9, t.fontSize - 4)
            let label = alias.title as NSString
            let font = t.font(size, alias.match == .exact ? .semibold : .medium)
            let width = label.size(withAttributes: [.font: font]).width
            let cw = min(ceil(width) + 12, bounds.width * 0.3)
            let ch = ceil(font.ascender - font.descender + font.leading) + 4
            let fitsInline = !stacked && x + tw + 8 + cw < right
            if fitsInline || ((stacked || alias.match != nil) && right - x > cw + 50) {
                let chipX = fitsInline ? x + tw + 8 : right - cw
                let chip = NSRect(x: chipX, y: ((h - ch) / 2).rounded(), width: cw, height: ch)
                let accent = onAccent ? ink : (alias.match == .ambiguous ? t.color("warn") : t.accent)
                let fill = onAccent ? NSColor.clear : (alias.match == .exact ? accent.withAlphaComponent(0.24) : t.text.withAlphaComponent(0.07))
                fill.setFill()
                NSBezierPath(roundedRect: chip, xRadius: 5, yRadius: 5).fill()
                (alias.match == nil ? t.text.withAlphaComponent(0.1) : accent.withAlphaComponent(0.6)).setStroke()
                let border = NSBezierPath(roundedRect: chip.insetBy(dx: 0.5, dy: 0.5), xRadius: 4.5, yRadius: 4.5)
                border.lineWidth = alias.match == nil ? 0.5 : 1
                border.stroke()
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineBreakMode = .byTruncatingTail
                label.draw(in: chip.insetBy(dx: 6, dy: 2), withAttributes: [
                    .font: font, .foregroundColor: onAccent ? ink : (alias.match == .exact ? primary : t.dim),
                    .paragraphStyle: paragraph,
                ])
                if fitsInline {
                    let th0 = ceil(title.size().height)
                    title.draw(with: NSRect(x: x, y: ((h - th0) / 2).rounded(), width: tw, height: th0), options: [.usesLineFragmentOrigin])
                    title.setAttributedString(NSAttributedString(string: "\u{200B}", attributes: [.font: t.font(), .foregroundColor: primary]))
                    x = chip.maxX + 2
                } else {
                    right = chip.minX - 8
                }
            }
        }
        if stacked {
            let font = t.font(t.subtitleSize)
            let line = UI.lineHeight(font)
            UI.text(sub, in: NSRect(x: x, y: topY - line - 1, width: max(0, right - x), height: line), font: font, color: secondary)
        } else if !sub.isEmpty {
            title.append(NSAttributedString(string: "  " + sub, attributes: [.font: t.font(t.subtitleSize), .foregroundColor: secondary]))
        }
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        title.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: title.length))
        let th = ceil(title.size().height)
        title.draw(with: NSRect(x: x, y: stacked ? topY : ((h - th) / 2).rounded(), width: max(0, right - x), height: th),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

final class HeaderView: NSView {
    let field = QueryField()
    var problems = 0 { didSet { if problems != oldValue { refreshProblems() } } }
    var onProblems: (() -> Void)?
    private let problemButton = NSButton()
    private let icon = NSImageView()
    let crumb = CrumbView()
    private var view: [String: Any] = [:]
    private var theme = Theme.launcher

    override init(frame: NSRect) {
        super.init(frame: frame)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.lineBreakMode = .byTruncatingTail
        field.setAccessibilityLabel("Search Zwei")
        icon.imageScaling = .scaleProportionallyDown
        icon.contentTintColor = theme.dim
        problemButton.isBordered = false
        problemButton.imagePosition = .imageLeading
        problemButton.target = self
        problemButton.action = #selector(showProblems)
        problemButton.isHidden = true
        for v in [icon, crumb, field, problemButton] as [NSView] { addSubview(v) }
    }

    @objc private func showProblems() { onProblems?() }

    private func refreshProblems() {
        problemButton.isHidden = problems == 0
        guard problems > 0 else { needsLayout = true; return }
        let text = problems == 1 ? "1 problem" : "\(problems) problems"
        problemButton.image = Icons.image("symbol:exclamationmark.triangle.fill", size: 13)
        problemButton.contentTintColor = theme.color("warn")
        problemButton.attributedTitle = NSAttributedString(string: text, attributes: [.font: theme.font(12), .foregroundColor: theme.color("warn")])
        problemButton.setAccessibilityLabel(text)
        needsLayout = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ t: Theme) {
        theme = t
        field.font = t.font(t.querySize)
        field.textColor = t.text
        field.theme = t
        icon.contentTintColor = t.dim
        crumb.needsDisplay = true
        update(view: view)
    }

    func updateIcon() {
        let data = view.dict("data")
        let depth = view.int("depth")
        var symbol = data.str("icon")
        if symbol.isEmpty { symbol = depth > 0 ? "symbol:chevron.left" : theme.searchIcon }
        if !symbol.isEmpty, !symbol.contains(":") { symbol = "symbol:" + symbol }
        let image = Icons.cached(symbol, size: theme.iconSize)
        icon.image = image ?? (symbol.isEmpty ? nil : Icons.image("symbol:magnifyingglass", size: theme.iconSize))
        icon.isHidden = icon.image == nil
    }

    func update(view: [String: Any]) {
        self.view = view
        let data = view.dict("data")
        let depth = view.int("depth")
        updateIcon()
        crumb.title = view.str("title")
        field.setAccessibilityLabel(crumb.title.isEmpty ? "Search Zwei" : "Search " + crumb.title)
        crumb.isHidden = crumb.title.isEmpty
        let fallback = theme.placeholder
        let placeholder = view.str("placeholder").isEmpty ? (depth > 0 ? "" : fallback) : view.str("placeholder")
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .font: field.font ?? theme.font(theme.querySize), .foregroundColor: theme.dim,
        ])
        field.isHidden = data.str("kind") == "app" && !data.bool("input")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let size = min(theme.iconSize, max(0, h - 6))
        let pad = theme.padding
        icon.frame = NSRect(x: pad, y: ((h - size) / 2).rounded(), width: size, height: size)
        var x: CGFloat = icon.isHidden ? pad : pad + size + 12
        if !crumb.isHidden {
            let w = min(crumb.fittingWidth, floor(bounds.width * 0.45))
            crumb.frame = NSRect(x: x, y: ((h - 24) / 2).rounded(), width: w, height: 24)
            x += w + 8
        }
        var right = bounds.width - 18
        if !problemButton.isHidden {
            let s = problemButton.fittingSize
            right -= s.width
            problemButton.frame = NSRect(x: right, y: ((h - s.height) / 2).rounded(), width: s.width, height: s.height)
            right -= 10
        }
        let fh = field.intrinsicContentSize.height
        field.frame = NSRect(x: x, y: ((h - fh) / 2).rounded(), width: max(0, right - x), height: fh)
    }
}

final class CrumbView: DrawnView {
    var onBack: (() -> Void)?
    var title = "" {
        didSet {
            setAccessibilityElement(!title.isEmpty)
            setAccessibilityRole(.button)
            setAccessibilityLabel("Back from " + title)
            toolTip = "Back from " + title + " (⌘[)"
            needsDisplay = true
        }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseDown(with event: NSEvent) { onBack?() }
    override func accessibilityPerformPress() -> Bool {
        guard let onBack, !isHidden else { return false }
        onBack()
        return true
    }

    private var text: NSAttributedString {
        NSAttributedString(string: title, attributes: [.font: Theme.launcher.font(12, .medium), .foregroundColor: Theme.launcher.dim])
    }

    var fittingWidth: CGFloat { ceil(text.size().width) + 34 }

    override func draw(_ dirtyRect: NSRect) {
        Theme.launcher.text.withAlphaComponent(0.08).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        if let arrow = UI.symbol("chevron.backward", nil, size: 10, weight: .semibold) {
            Icons.draw(arrow, in: NSRect(x: 8, y: (bounds.height - 10) / 2, width: 10, height: 10), tint: Theme.launcher.dim, alpha: 1)
        }
        let s = NSMutableAttributedString(attributedString: text)
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        s.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: s.length))
        let h = ceil(s.size().height)
        s.draw(with: NSRect(x: 22, y: ((bounds.height - h) / 2).rounded(), width: max(0, bounds.width - 33), height: h),
               options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

final class FooterView: DrawnView {
    var previewTheme: Theme? { didSet { needsDisplay = true } }
    var problems = 0 { didSet { if problems != oldValue { needsDisplay = true } } }
    var onProblems: (() -> Void)?
    var total = 0 { didSet { if total != oldValue { needsDisplay = true } } }
    private var actions: [[String: Any]] = []
    private var viewingActions = false
    private var note = ""
    private var disabledReason = ""
    private var kind = ""
    private var flashUntil = Date.distantPast
    private var problemRect = NSRect.zero

    func update(detail: [String: Any], item: [String: Any]?, view: [String: Any]) {
        actions = detail.list("actions")
        viewingActions = view.dict("data").str("kind") == "actions"
        disabledReason = item?.str("disabled") ?? ""
        if Date() > flashUntil { note = disabledReason; kind = "" }
        needsDisplay = true
    }

    func flash(_ text: String, kind: String = "") {
        note = text
        self.kind = kind
        flashUntil = Date().addingTimeInterval(2.5)
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
            guard let self, Date() > self.flashUntil else { return }
            self.note = self.disabledReason
            self.kind = ""
            self.needsDisplay = true
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onProblems, !problemRect.isEmpty else { return false }
        onProblems()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        if problemRect.contains(convert(event.locationInWindow, from: nil)) { onProblems?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = previewTheme ?? Theme.launcher
        UI.hairline(NSRect(x: 0, y: bounds.height - px, width: bounds.width, height: 0), in: self, theme: t)
        let row = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - px)
        let label = t.font(UI.Size.footnote), keyFont = t.font(UI.Size.caption, .medium)
        var right = bounds.width - UI.Space.l
        var spoken: [String] = []
        defer {
            if !problemRect.isEmpty { spoken.append(problems == 1 ? "1 problem" : "\(problems) problems") }
            setAccessibilityElement(!spoken.isEmpty || !note.isEmpty)
            setAccessibilityRole(problemRect.isEmpty ? .staticText : .button)
            setAccessibilityLabel(([note] + spoken.reversed()).filter { !$0.isEmpty }.joined(separator: ", "))
        }
        func width(_ s: String, _ f: NSFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: f]).width) }
        func hint(_ name: String, _ key: String) {
            let shown = Keys.display(key)
            let kw = max(20, width(shown, keyFont) + 10)
            let lw = width(name, label)
            guard right >= kw + lw + (note.isEmpty && problems == 0 ? 28 : 144) else { return }
            spoken.append("\(name), \(shown)")
            let cap = snap(NSRect(x: right - kw, y: row.midY - 9, width: kw, height: 18))
            t.text.withAlphaComponent(0.07).setFill()
            NSBezierPath(roundedRect: cap, xRadius: UI.Radius.chip, yRadius: UI.Radius.chip).fill()
            UI.text(shown, centeredIn: cap, font: keyFont, color: t.dim, align: .center)
            right = cap.minX - 7
            UI.text(name, centeredIn: NSRect(x: right - lw, y: row.minY, width: lw, height: row.height), font: label, color: t.dim)
            right -= lw + UI.Space.l
        }
        let real = actions.filter { !$0.bool("separator") && $0["header"] == nil }
        if t.footerHints {
            if let drill = real.first(where: { $0.bool("drill") && $0.str("disabled").isEmpty }) {
                hint(drill.str("name"), t.shown("right"))
                if real.count > 1 { hint("Actions", t.shown("cmd+k")) }
            } else if !viewingActions, !real.isEmpty {
                hint("Actions", t.shown("right"))
            }
            if let primary = real.first(where: { $0.str("key") == "enter" }) { hint(primary.str("name"), t.shown("enter")) }
        }

        var x: CGFloat = 18
        func badge(_ symbol: String, _ text: String, _ ink: NSColor, limit: CGFloat) -> CGFloat {
            let icon = snap(NSRect(x: x, y: row.midY - 7, width: 14, height: 14))
            Icons.image("symbol:" + symbol, size: 14).map { Icons.draw($0, in: icon, tint: ink, alpha: 1) }
            let w = min(width(text, label), max(0, limit - x - 19))
            UI.text(text, centeredIn: NSRect(x: x + 19, y: row.minY, width: w, height: row.height), font: label, color: ink)
            return 19 + w
        }
        problemRect = .zero
        if problems > 0 && t.problems {
            let w = badge("exclamationmark.triangle.fill", problems == 1 ? "1 problem" : "\(problems) problems",
                          t.color("warn"), limit: right)
            problemRect = NSRect(x: x, y: 0, width: w, height: bounds.height)
            x += w + 14
        }
        let limit = right - UI.Space.s
        guard !note.isEmpty else {
            if t.resultCount, total > 0, problemRect.isEmpty {
                let count = total == 1 ? "1 result" : "\(total) results"
                if width(count, label) <= limit - x {
                    UI.text(count, centeredIn: NSRect(x: x, y: row.minY, width: limit - x, height: row.height), font: label, color: t.dim)
                    spoken.append(count)
                }
            }
            return
        }
        switch kind {
        case "error": _ = badge("exclamationmark.circle.fill", note, t.color("error"), limit: limit)
        case "warn": _ = badge("exclamationmark.triangle.fill", note, t.color("warn"), limit: limit)
        default: UI.text(note, centeredIn: NSRect(x: x, y: row.minY, width: max(0, limit - x), height: row.height), font: label, color: t.dim)
        }
    }
}
