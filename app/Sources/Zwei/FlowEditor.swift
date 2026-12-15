import AppKit
import SwiftUI

private let flowKind = NSPasteboard.PasteboardType("net.computatorium.zwei.flow-kind")

final class FlowEditor: NSObject, NSWindowDelegate, NSTextViewDelegate {
    static var shared: FlowEditor?

    let window: NSWindow
    let list = FlowList()
    let canvas = FlowCanvas()
    let toolbox = Toolbox()
    let code = CodeView()
    let inspector = InspectorModel()
    let mode = NSSegmentedControl(labels: ["", "", ""], trackingMode: .selectAny, target: nil, action: nil)
    let stage = StageArea()
    private let split = NSSplitViewController()
    private var mainItem = NSSplitViewItem()
    private var codeItem = NSSplitViewItem()
    private let workspace = NSView()
    private var name = "" {
        didSet { window.subtitle = name; stage.title.stringValue = name; stage.needsLayout = true }
    }
    private let backdrop = Backdrop(frame: .zero)
    private var designing = false
    private lazy var designer = WorkflowDesigner(
        source: { [weak self] in self?.code.string ?? "" },
        write: { [weak self] before, after in
            guard let self else { throw CocoaError(.fileNoSuchFile) }
            try self.writeDesign(before: before, after: after)
        },
        create: { [weak self] in self?.newFormWorkflow() },
        export: { [weak self] in if let self, let path = self.path { self.exportFlow(path) } },
        exportDraft: { [weak self] in self?.exportFormDraft() },
        dirtyChanged: { [weak self] formDirty in
            if let self { self.window.isDocumentEdited = self.dirty || formDirty }
        }
    )
    private let codeScroll = NSScrollView()
    private let codePane = CodePane()
    private let inspectorPanel = NSView()
    private lazy var toolsPane = WorkflowPane("Toolbox", toolbox, width: 240, initial: .left, split: split, owner: window)
    private lazy var detailsPane = WorkflowPane("Inspector", inspectorPanel, width: 260, initial: .right, split: split, owner: window)

    var kinds: [String: Kind] = [:]
    var ordered: [Kind] = []
    var groups: [(String, String)] = []
    var entries: [Entry] = []
    var graph = Graph()
    var path: String?
    private var undo: [(graph: Graph, source: String)] = []
    private var redo: [(graph: Graph, source: String)] = []
    /// The Lua the graph was last parsed from or rendered to; the start of the next text-edit undo step.
    private var committed = ""
    private var saveWork: DispatchWorkItem?
    private var parseWork: DispatchWorkItem?
    private var writing = false
    private var revision: String?
    private var dirty = false { didSet { window.isDocumentEdited = dirty || designer.isDirty } }
    private var allowDraft = false
    private var saveFailure: String?
    private var savedDiagnostic: String?

    private struct DocumentError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func open(_ path: String?) {
        let e = shared ?? FlowEditor()
        shared = e
        let reopening = !e.window.isVisible
        Windows.present(e.window)
        if e.code.luaTypes == nil {
            let types = Core.dict("status").dict("paths").str("types")
            if !types.isEmpty { e.code.luaTypes = URL(fileURLWithPath: types, isDirectory: true) }
        }
        FlowPrefs.reload()
        if reopening || e.kinds.isEmpty { e.reloadKinds() }
        e.list.reload()
        if let path { e.load(path) }
        else if reopening, let current = e.path, !e.dirty, !e.designer.isDirty {
            if !FileManager.default.fileExists(atPath: current) { e.discardDocument() }
            else if (try? e.snapshot(current).revision) != e.revision { e.loadRevision(current) }
        }
        if path == nil, e.path == nil, let first = e.list.flows.first { e.load(first.str("path")) }
        e.placeholder()
        e.updatePanes()
        if !e.designing { e.window.makeFirstResponder(e.mode.isSelected(forSegment: 0) ? e.canvas : e.code) }
        e.updateTrace()
    }

    static func reloadPreferences() {
        FlowPrefs.reload()
        shared?.canvas.refreshGeometry()
    }

    private func updateTrace() {
        guard let path, window.isVisible else { return }
        Core.call("flow.trace", ["on": true, "path": path, "source": committed])
    }

    static func trace(_ a: [String: Any]) {
        guard let e = shared, e.window.isVisible, a.str("flow") == e.path else { return }
        let i = a.int("node") - 1
        guard !e.dirty, i >= 0, i < e.graph.nodes.count, e.graph.nodes[i].kind == a.str("kind"),
              a.int("count") == e.graph.nodes.count else { return }
        let revision = e.revision
        let id = e.graph.nodes[i].id
        DispatchQueue.main.async {
            guard e.window.isVisible, !e.dirty, e.revision == revision, e.path == a.str("flow"), e.graph.nodes[safe: i]?.id == id else { return }
            e.canvas.pulse(node: id, state: a.str("state"), value: a.str("value"), port: a.str("port"))
            if a.str("state") == "error" { e.problem("\(id): " + (a.str("value").split(separator: "\n").first.map(String.init) ?? "")) }
        }
    }

    func problem(_ s: String?) {
        let message = s ?? saveFailure
        stage.banner.message = message
        codePane.banner.message = message
        if designing { designer.problem(message) }
    }

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.title = "Workflows"
        // The native title starts after the sidebar, over a pane docked left of the canvas; the canvas shows
        // the name in its own corner instead. `title` and `subtitle` still feed the Window menu and VoiceOver.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 760, height: 480)

        canvas.editor = self
        toolbox.editor = self
        detailsPane.shouldMove = { [weak self] in self?.inspector.commitPending() ?? true }
        toolsPane.moved = { [weak self] in
            if $0 == .hidden { self?.toolbox.cancelQuickAdd() }
        }
        list.editor = self
        inspector.editor = self
        code.delegate = self

        code.install(in: codeScroll)
        codeScroll.drawsBackground = false
        codePane.scroll = codeScroll

        let host = NSHostingView(rootView: InspectorView(model: inspector))
        host.autoresizingMask = [.width, .height]
        inspectorPanel.addSubview(host)

        stage.canvas = canvas
        stage.model.new = { [weak self] in self?.newFlow() }
        stage.model.browse = { [weak self] in self?.browseTemplates() }
        for v in [canvas, stage.host] as [NSView] { stage.addSubview(v) }

        func vc(_ v: NSView) -> NSViewController {
            let c = NSViewController()
            c.view = v
            return c
        }
        let side = NSSplitViewItem(sidebarWithViewController: vc(list.view))
        side.minimumThickness = 220
        side.maximumThickness = 340
        // Keeps the sidebar's own 260: above the canvas, below a divider drag, so the divider moves.
        stage.frame = workspace.bounds
        workspace.addSubview(stage)
        stage.autoresizingMask = [.width, .height]
        mainItem = NSSplitViewItem(viewController: vc(workspace))
        mainItem.canCollapse = true
        mainItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        mainItem.minimumThickness = 320
        codeItem = NSSplitViewItem(viewController: vc(codePane))
        codeItem.canCollapse = true
        codeItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        codeItem.minimumThickness = 320
        split.splitViewItems = [side, mainItem, codeItem]
        split.splitView.autosaveName = "zwei.flows.split3"
        window.isOpaque = false
        window.backgroundColor = .clear
        let root = NSViewController()
        root.view = backdrop
        root.addChild(split)
        let v = split.view
        v.translatesAutoresizingMaskIntoConstraints = false
        backdrop.content.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: backdrop.content.leadingAnchor), v.trailingAnchor.constraint(equalTo: backdrop.content.trailingAnchor),
            v.topAnchor.constraint(equalTo: backdrop.content.topAnchor), v.bottomAnchor.constraint(equalTo: backdrop.content.bottomAnchor),
        ])
        window.contentViewController = root
        window.setContentSize(NSSize(width: 1180, height: 760))
        window.center()
        window.setFrameAutosaveName("zwei.flows")

        let toolbar = NSToolbar(identifier: "zwei.flows")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        mode.setImage(NSImage(systemSymbolName: "point.3.connected.trianglepath.dotted", accessibilityDescription: "Graph"), forSegment: 0)
        mode.setImage(NSImage(systemSymbolName: "curlybraces", accessibilityDescription: "Lua"), forSegment: 1)
        mode.setImage(NSImage(systemSymbolName: "rectangle.and.pencil.and.ellipsis", accessibilityDescription: "Design"), forSegment: 2)
        mode.setToolTip("Graph", forSegment: 0)
        mode.setToolTip("Lua", forSegment: 1)
        mode.setToolTip("Design", forSegment: 2)
        mode.setSelected(true, forSegment: 0)
        mode.target = self
        mode.action = #selector(modeChanged)
        let view = Core.option("flows.split") as? String ?? "graph"
        mode.setSelected(view != "code", forSegment: 0)
        mode.setSelected(view != "graph", forSegment: 1)
        modeChanged()
    }

    @objc func modeChanged() {
        if !inspector.commitPending() {
            mode.setSelected(!mainItem.isCollapsed, forSegment: 0)
            mode.setSelected(!codeItem.isCollapsed, forSegment: 1)
            mode.setSelected(false, forSegment: 2)
            return
        }
        let wasDesigning = designing
        if mode.isSelected(forSegment: 2), mode.isSelected(forSegment: 0) {
            if designing { mode.setSelected(false, forSegment: 2) }
            else { mode.setSelected(false, forSegment: 0) }
        }
        if designing, !mode.isSelected(forSegment: 2), !designer.finishEditing() {
            mode.setSelected(true, forSegment: 2)
            mode.setSelected(false, forSegment: 0)
        }
        if !designing, mode.isSelected(forSegment: 2), !finishDocument() {
            mode.setSelected(false, forSegment: 2)
        }
        designing = mode.isSelected(forSegment: 2)
        if !designing, !mode.isSelected(forSegment: 0), !mode.isSelected(forSegment: 1) {
            mode.setSelected(true, forSegment: 0)
        }
        let frame = window.frame
        if designing && !wasDesigning {
            designer.problem(saveFailure ?? savedDiagnostic)
            designer.load(path)
            if designer.view.superview == nil {
                designer.view.frame = workspace.bounds
                designer.view.autoresizingMask = [.width, .height]
                workspace.addSubview(designer.view)
            }
        }
        stage.isHidden = designing
        if designing || !mode.isSelected(forSegment: 0) { canvas.stopAnimation() }
        if designing || wasDesigning { designer.view.isHidden = !designing }
        let showMain = designing || mode.isSelected(forSegment: 0)
        let showCode = mode.isSelected(forSegment: 1)
        mainItem.canCollapse = true
        codeItem.canCollapse = true
        if showMain { mainItem.isCollapsed = false }
        if showCode { codeItem.isCollapsed = false }
        mainItem.isCollapsed = !showMain
        codeItem.isCollapsed = !showCode
        // Only the Graph and Lua buttons collapse these: a divider drag past the minimum used to collapse the
        // shown ones too, and with both gone the window shrank to the toolbox.
        mainItem.canCollapse = !showMain
        codeItem.canCollapse = !showCode
        updatePanes()
        if window.frame != frame { window.setFrame(frame, display: true) }
    }

    private func updatePanes() {
        let active = path != nil && !designing && mode.isSelected(forSegment: 0)
        if !active { toolbox.cancelQuickAdd() }
        toolsPane.setAvailable(active)
        detailsPane.setAvailable(active)
    }

    func reloadKinds() {
        Suggestions.cache.removeAll()
        guard let catalog = Core.call("flow.kinds", ["refresh": true]) as? [[String: Any]], !catalog.isEmpty else {
            problem("Could not load workflow blocks. Reopen the editor to retry.")
            return
        }
        ordered = catalog.map(Kind.init)
        kinds = Dictionary(ordered.map { ($0.kind, $0) }, uniquingKeysWith: { a, _ in a })
        groups = (Core.call("flow.groups") as? [[String: Any]] ?? []).map { ($0.str("name"), $0.str("icon")) }
        if groups.isEmpty { groups = ordered.reduce(into: []) { g, k in if !g.contains(where: { $0.0 == k.group }) { g.append((k.group, k.icon)) } } }
        entries = ordered.flatMap { k in [Entry(k)] + k.presets.map { Entry(k, preset: $0) } }
        toolbox.groups = groups.map(\.0)
        toolbox.entries = entries
        list.invalidate()
        canvas.reload()
    }

    func ports(_ n: FNode) -> [String] { kinds[n.kind]?.ports(n) ?? ["out"] }

    private func snapshot(_ p: String) throws -> (source: String, revision: String) {
        guard let r = try Core.checked("flow.read", ["path": p]) as? [String: Any],
              let source = r["source"] as? String, let revision = r["revision"] as? String else {
            throw DocumentError(message: "Zwei could not read this workflow.")
        }
        return (source, revision)
    }

    func load(_ p: String) {
        guard finishDocument() else { list.selection = path; return }
        loadRevision(p)
    }

    private func loadRevision(_ p: String, discardForm: Bool = false) {
        do {
            let doc = try snapshot(p)
            guard let parsed = try Core.checked("flow.parse", ["source": doc.source]) as? [String: Any] else {
                throw DocumentError(message: "Zwei could not read the workflow graph.")
            }
            parseWork?.cancel()
            parseWork = nil
            saveWork?.cancel()
            saveWork = nil
            dirty = false
            saveFailure = nil
            allowDraft = false
            inspector.discardDrafts()
            select(.none)
            canvas.resetTrace()
            path = p
            revision = doc.revision
            graph = Graph(parsed)
            undo = []
            redo = []
            committed = doc.source
            updateTrace()
            name = graph.meta.str("name").isEmpty ? (p as NSString).lastPathComponent : graph.meta.str("name")
            writing = true
            code.setSource(doc.source)
            writing = false
            canvas.reload()
            DispatchQueue.main.async { self.canvas.fit(animated: false, automatic: true) }
            select(.none)
            list.select(p)
            placeholder()
            if designing { designer.load(p, reset: discardForm) }
            let broken = list.flows.first { $0.str("path") == p }?.bool("broken") == true
            let syntax = (Core.call("flow.check", ["source": doc.source, "path": p]) as? [String])?.first
            savedDiagnostic = syntax ?? (broken ? (Core.call("flow.check", ["path": p]) as? [String])?.first : nil)
            problem(savedDiagnostic)
        } catch {
            list.selection = path
            saveFailure = error.localizedDescription
            problem(nil)
        }
    }

    @discardableResult
    func select(_ s: Selection, group: [String] = []) -> Bool {
        let id: String?
        if case let .node(node) = s { id = node } else { id = nil }
        guard inspector.id == id || inspector.commitPending() else { return false }
        canvas.group = group
        canvas.selected = s
        inspector.select(id)
        stage.needsLayout = true
        updatePanes()
        return true
    }

    private func flushParse() {
        guard let pending = parseWork else { return }
        pending.perform()
        pending.cancel()
    }

    @discardableResult
    func change(when valid: (Graph) -> Bool = { _ in true }, _ fn: (inout Graph) -> Void) -> Bool {
        flushParse()
        if dirty, allowDraft, !savePending() { return false }
        if let diagnostic = savedDiagnostic { problem(diagnostic); return false }
        guard let path, valid(graph) else { return false }
        var g = graph
        fn(&g)
        let json = g.json()
        let before = code.string
        let source: String
        do {
            guard let rendered = try Core.checked("flow.render", ["graph": json, "source": before]) as? String else {
                throw DocumentError(message: "Zwei could not render the workflow graph.")
            }
            guard !rendered.utf8.elementsEqual(before.utf8) else { return false }
            try checkSyntax(rendered, at: path)
            guard let parsed = try Core.checked("flow.parse", ["source": rendered]) as? [String: Any] else {
                throw DocumentError(message: "Zwei could not read the rendered graph.")
            }
            g = Graph(parsed)
            source = rendered
        } catch {
            problem(error.localizedDescription)
            return false
        }
        remember(before)
        let wire = canvas.selectedWire
        graph = g
        setGraphSource(source)
        canvas.reload()
        if let wire { select(canvas.wireSelection(wire)) }
        inspector.refresh()
        return true
    }

    private func remember(_ source: String) {
        undo.append((graph, source))
        redo.removeAll()
        var bytes = 0
        for i in undo.indices.reversed() {
            let item = undo[i]
            bytes += item.source.utf8.count + item.graph.nodes.count * 384 + item.graph.wires.count * 128
            if undo.count - i > 200 || (bytes > 16 * 1024 * 1024 && i < undo.count - 1) {
                undo.removeFirst(i + 1)
                break
            }
        }
    }

    var canUndo: Bool { !undo.isEmpty }
    var canRedo: Bool { !redo.isEmpty }

    func undoLast() { travel(back: true) }
    func redoLast() { travel(back: false) }

    private func travel(back: Bool) {
        guard inspector.commitPending() else { return }
        flushParse()
        guard let target = back ? undo.popLast() : redo.popLast() else { return NSSound.beep() }
        if back { redo.append((graph, code.string)) } else { undo.append((graph, code.string)) }
        let ids = Set(target.graph.nodes.map(\.id))
        let keep = canvas.selection.filter(ids.contains)
        let wire = canvas.selectedWire
        graph = target.graph
        setGraphSource(target.source, draft: true)
        canvas.reload()
        select(wire.map(canvas.wireSelection) ?? (keep.last.map(Selection.node) ?? .none), group: keep)
    }

    private func checkSyntax(_ source: String, at path: String) throws {
        guard let problems = try Core.checked("flow.check", ["source": source, "path": path]) as? [String] else {
            throw DocumentError(message: "Zwei could not check the workflow source.")
        }
        if let first = problems.first { throw DocumentError(message: first) }
    }

    private func setGraphSource(_ src: String, draft: Bool = false) {
        committed = src
        writing = true
        code.setSource(src)
        writing = false
        allowDraft = draft
        scheduleSave()
    }

    private func save(_ args: [String: Any]) throws -> (revision: String, diagnostic: String?) {
        guard let r = try Core.checked("flow.save", args) as? [String: Any],
              let revision = r["revision"] as? String else {
            throw DocumentError(message: "Zwei could not confirm the workflow was saved.")
        }
        return (revision, r["error"] as? String)
    }

    private func scheduleSave() {
        guard path != nil else { return }
        dirty = true
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in _ = self?.savePending() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func savePending() -> Bool {
        saveWork?.cancel()
        saveWork = nil
        guard dirty, let path else { return true }
        guard let revision else { return false }
        do {
            let result = try save(["path": path, "source": code.string, "revision": revision, "draft": allowDraft])
            self.revision = result.revision
            dirty = false
            saveFailure = nil
            savedDiagnostic = result.diagnostic
            updateTrace()
            problem(result.diagnostic)
            list.reload(changed: path)
            return true
        } catch {
            saveFailure = "Could not save workflow. " + error.localizedDescription
            problem(nil)
            return false
        }
    }

    func textShouldBeginEditing(_ textObject: NSText) -> Bool { inspector.commitPending() }

    func textDidChange(_ notification: Notification) {
        guard !writing, path != nil else { return }
        if parseWork == nil {
            remember(committed)
        }
        dirty = true
        allowDraft = true
        saveWork?.cancel()
        saveWork = nil
        let src = code.string
        let editingPath = path
        parseWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.parseWork = nil
            guard self.path == editingPath, self.code.string == src else { return }
            var g = Graph(Core.dict("flow.parse", ["source": src]))
            let positions = Dictionary(self.graph.nodes.map { ($0.id, $0.pos) }, uniquingKeysWith: { first, _ in first })
            for i in g.nodes.indices where g.nodes[i].unplaced {
                if let pos = positions[g.nodes[i].id] { g.nodes[i].pos = pos }
            }
            self.committed = src
            let wire = self.canvas.selectedWire
            self.graph = g
            self.canvas.reload()
            if let wire {
                self.select(self.canvas.wireSelection(wire))
            } else {
                let ids = Set(g.nodes.map(\.id))
                let group = self.canvas.selection.filter(ids.contains)
                if group != self.canvas.selection {
                    self.select(group.last.map(Selection.node) ?? .none, group: group)
                }
            }
            self.inspector.refresh()
            if self.designing { self.designer.show() }
            self.scheduleSave()
        }
        parseWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }

    private func finishSaving(formSource: String? = nil) -> Bool {
        if let pending = parseWork {
            pending.perform()
            pending.cancel()
        }
        if savePending() { return true }
        offerRecovery(formSource: formSource)
        return false
    }

    private func finishDocument() -> Bool {
        inspector.commitPending() && finishSaving() && designer.finishEditing()
    }

    private func offerRecovery(formSource: String? = nil) {
        guard let path, window.isVisible, window.attachedSheet == nil else { return }
        let draft = formSource ?? (dirty ? code.string : nil)
        let alert = NSAlert()
        alert.messageText = "Could Not Continue"
        let form = designer.isDirty && formSource == nil
        alert.informativeText = (saveFailure ?? "") + (draft != nil || form ? "\n\nReloading or closing discards all unsaved Lua and form changes." : "")
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Reload from Disk").hasDestructiveAction = draft != nil || form
        alert.addButton(withTitle: "Close and Discard").hasDestructiveAction = true
        if draft != nil { alert.addButton(withTitle: "Save Draft Copy…") }
        if form { alert.addButton(withTitle: "Save Form as JSON…") }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, self.path == path else { return }
            if response == .alertSecondButtonReturn {
                self.loadRevision(path, discardForm: true)
            } else if response == .alertThirdButtonReturn {
                self.discardDocument()
                self.window.close()
            } else if response.rawValue == NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + 3, let draft {
                self.exportSnapshot(Data(draft.utf8), from: path, draft: true)
            } else if form, response.rawValue > NSApplication.ModalResponse.alertThirdButtonReturn.rawValue {
                self.exportFormDraft()
            }
        }
    }

    private func exportFormDraft() {
        guard let path else { return }
        do {
            if let data = try designer.draft() { exportSnapshot(data, from: path, draft: true, form: true) }
        } catch { NSAlert(error: error).beginSheetModal(for: window) }
    }

    private func discardDocument() {
        parseWork?.cancel()
        parseWork = nil
        saveWork?.cancel()
        saveWork = nil
        inspector.discardDrafts()
        path = nil
        designer.load(nil, reset: true)
        dirty = false
        revision = nil
        savedDiagnostic = nil
        saveFailure = nil
        committed = ""
        problem(nil)
        graph = Graph()
        undo.removeAll()
        redo.removeAll()
        canvas.resetTrace()
        canvas.reload()
        code.setSource("")
        name = ""
        list.selection = nil
        select(.none)
        placeholder()
    }

    private func currentSnapshot(_ p: String) throws -> (source: String, revision: String) {
        let doc = try snapshot(p)
        if p == path, doc.revision != revision {
            throw DocumentError(message: "The workflow changed on disk. Reload it before continuing.")
        }
        return doc
    }

    private func uniqueID(for kind: String) -> String {
        let base = Self.idStem(kind)
        var id = base
        var n = 2
        let taken = Set(graph.nodes.map(\.id) + [graph.v, graph.module])
        while taken.contains(id) {
            id = "\(base)\(n)"
            n += 1
        }
        return id
    }

    private static func idStem(_ kind: String) -> String { kind == "command" ? "trigger" : (kind.isEmpty ? "step" : kind) }

    func defaults(_ kind: Kind) -> [[String: Any]] {
        kind.fields.compactMap { f in
            let def = f["default"] ?? ""
            if let key = f["key"] as? String {
                if (def as? String) == "" || (def as? NSNumber).map({ CFGetTypeID($0) == CFBooleanGetTypeID() && !$0.boolValue }) == true { return nil }
                if (def as? [Any])?.isEmpty == true || (def as? [String: Any])?.isEmpty == true { return nil }
                return ["key": key, "value": def]
            }
            if f.str("type") == "code" {
                let s = def as? String ?? ""
                return ["code": s.isEmpty ? "function(input) return input end" : s]
            }
            return ["value": def]
        }
    }

    @discardableResult
    func addNode(kind: String, at p: CGPoint, from: (String, String)? = nil, args preset: [[String: Any]]? = nil, name: String? = nil, replacing old: FWire? = nil, inserting: Bool = false) -> String? {
        guard inspector.commitPending() else { return nil }
        flushParse()
        guard let k = kinds[kind] else { return nil }
        let id = uniqueID(for: name.map(Self.ident) ?? kind)
        let grid = CGFloat(Double(FlowPrefs.grid))
        let pos = FlowPrefs.snap ? CGPoint(x: (p.x / grid).rounded() * grid, y: (p.y / grid).rounded() * grid) : p
        var args = preset ?? defaults(k)
        if kind == "designer_form" {
            guard !graph.nodes.contains(where: { $0.kind == kind }) else {
                problem("This workflow already has a form. Choose Design to edit it.")
                return nil
            }
            do { args = [["key": "design", "value": try WorkflowDesigner.starter()]] }
            catch { problem(error.localizedDescription); return nil }
        }
        let node = FNode(id: id, kind: kind, args: args, comment: "", pos: pos)
        let output = k.ports(node).first
        guard change(when: { g in
            g.node(id) == nil && (!inserting || output != nil)
                && (old.map { !k.trigger && !k.passive && g.wires.contains($0) } ?? true)
        }, { g in
            g.nodes.append(node)
            if let old, let i = g.wires.lastIndex(of: old) {
                g.wires[i].to = id
                if inserting, let output {
                    g.wires[i].points = []
                    g.wires.insert(FWire(from: id, port: output, to: old.to), at: i + 1)
                }
            } else if let (src, port) = from, g.node(src) != nil, !k.trigger, !k.passive {
                g.wires.append(FWire(from: src, port: port, to: id))
            }
        }) else { return nil }
        select(.node(id))
        return id
    }

    static func ident(_ s: String) -> String {
        let t = s.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        let skip: Set<Substring> = ["a", "an", "the", "in", "to", "from", "of", "with", "for", "on", "at"]
        let words = t.split(separator: "_").filter { !skip.contains($0) }.prefix(3).joined(separator: "_")
        guard let c = words.first, c.isLetter else { return "step" }
        return safeIdentifier(words)
    }

    private static func safeIdentifier(_ value: String) -> String {
        LuaLexer.keywords.contains(value) ? value + "_" : value
    }

    @discardableResult
    func add(_ e: Entry, at p: CGPoint, from: (String, String)? = nil, replacing old: FWire? = nil) -> Bool {
        guard e.disabled.isEmpty else { return false }
        return addNode(kind: e.kind, at: p, from: from, args: e.args,
                       name: e.args == nil ? nil : (e.sub.isEmpty ? e.title : e.sub + " " + e.title), replacing: old) != nil
    }

    func duplicate(_ ids: [String]) {
        guard let d = clip(ids) else { return }
        let step = CGFloat(Double(FlowPrefs.grid))
        paste(d, by: CGPoint(x: step * 2, y: step * 4))
    }

    func deleteNode(_ id: String) { delete([id]) }

    func delete(_ ids: [String]) {
        guard inspector.commitPending() else { return }
        let set = Set(ids)
        if change({ g in
            g.nodes.removeAll { set.contains($0.id) }
            g.wires.removeAll { set.contains($0.from) || set.contains($0.to) }
        }) { select(.none) }
    }

    func clip(_ ids: [String]) -> [String: Any]? {
        guard inspector.commitPending() else { return nil }
        flushParse()
        let set = Set(ids)
        let ns = graph.nodes.filter { set.contains($0.id) }
        guard !ns.isEmpty else { return nil }
        var g = graph
        g.nodes = ns
        g.wires = graph.wires.filter { set.contains($0.from) && set.contains($0.to) }
        g.code = []
        return g.json()
    }

    func paste(_ d: [String: Any], by offset: CGPoint) {
        guard inspector.commitPending() else { return }
        flushParse()
        guard let src = Graph.clipboard(d), !src.nodes.isEmpty else { return NSSound.beep() }
        if src.nodes.contains(where: { $0.kind == "designer_form" }),
           (graph.nodes + src.nodes).filter({ $0.kind == "designer_form" }).count > 1 {
            problem("Use one Designed Form per workflow.")
            return
        }
        var names: [String: String] = [:]
        var added: [FNode] = []
        var taken = Set(graph.nodes.map(\.id) + [graph.v, graph.module])
        var next = [String: Int]()
        for n in src.nodes {
            var m = n
            let base = Self.safeIdentifier(Self.idStem(n.id.replacingOccurrences(of: "[0-9]+$", with: "", options: .regularExpression)))
            var i = next[base, default: 2]
            m.id = base
            while !taken.insert(m.id).inserted {
                m.id = "\(base)\(i)"
                i += 1
            }
            next[base] = i
            m.pos = CGPoint(x: n.pos.x + offset.x, y: n.pos.y + offset.y)
            names[n.id] = m.id
            added.append(m)
        }
        let wires = src.wires.compactMap { w -> FWire? in
            guard let a = names[w.from], let b = names[w.to] else { return nil }
            return FWire(from: a, port: w.port, to: b, tension: w.tension, points: w.points.map { CGPoint(x: $0.x + offset.x, y: $0.y + offset.y) })
        }
        guard change({ g in
            g.nodes += added
            g.wires += wires
        }) else { return }
        let ids = added.map(\.id)
        select(.node(ids[ids.count - 1]), group: ids)
    }

    func connect(from: String, port: String, to: String, replacing old: FWire? = nil) {
        guard from != to, old?.to != to else { return }
        change(when: { g in
            guard g.node(from) != nil, let node = g.node(to),
                  kinds[node.kind]?.trigger != true, kinds[node.kind]?.passive != true else { return false }
            return (old.map { g.wires.contains($0) } ?? true)
                && !g.wires.contains { $0.from == from && $0.port == port && $0.to == to }
        }) { g in
            if let old, let i = g.wires.lastIndex(of: old) {
                g.wires[i].to = to
            } else {
                g.wires.append(FWire(from: from, port: port, to: to))
            }
        }
    }

    func rename(_ old: String, _ new: String) -> Bool {
        flushParse()
        let clean = Self.safeIdentifier(new.lowercased().replacingOccurrences(of: "[^a-z0-9_]", with: "_", options: .regularExpression))
        if clean == old { return true }
        guard let first = clean.first, first.isLetter || first == "_", graph.node(clean) == nil,
              clean != graph.v, clean != graph.module else {
            problem("Choose a unique Lua name for this block.")
            return false
        }
        guard change(when: { $0.node(old) != nil }, { g in
            for i in g.nodes.indices where g.nodes[i].id == old { g.nodes[i].id = clean }
            for i in g.wires.indices {
                if g.wires[i].from == old { g.wires[i].from = clean }
                if g.wires[i].to == old { g.wires[i].to = clean }
            }
        }) else { return false }
        select(.node(clean))
        return true
    }

    func autoLayout() {
        guard inspector.commitPending() else { return }
        flushParse()
        let ids = graph.nodes.map(\.id)
        var incoming = Dictionary(ids.map { ($0, 0) }, uniquingKeysWith: { a, _ in a })
        let edges = graph.wires.filter { incoming[$0.from] != nil && incoming[$0.to] != nil }
        let outgoing = Dictionary(grouping: edges, by: \.from)
        for edge in edges { incoming[edge.to, default: 0] += 1 }
        var queue = ids.filter { incoming[$0] == 0 }
        for id in queue { incoming[id] = nil }
        var rank: [String: Int] = [:]
        var index = 0, next = 0
        while index < queue.count || !incoming.isEmpty {
            if index == queue.count {
                while incoming[ids[next]] == nil { next += 1 }
                let id = ids[next]
                queue.append(id)
                incoming[id] = nil
            }
            let id = queue[index]
            let level = rank[id, default: 0] + 1
            index += 1
            for edge in outgoing[id, default: []] {
                guard let count = incoming[edge.to] else { continue }
                rank[edge.to] = max(level, rank[edge.to, default: 0])
                if count == 1 {
                    incoming[edge.to] = nil
                    queue.append(edge.to)
                } else {
                    incoming[edge.to] = count - 1
                }
            }
        }
        var rows: [Int: Int] = [:]
        change { g in
            for i in g.nodes.indices {
                let r = rank[g.nodes[i].id] ?? 0
                let row = rows[r, default: 0]
                rows[r] = row + 1
                g.nodes[i].pos = CGPoint(x: 80 + CGFloat(r) * 280, y: 80 + CGFloat(row) * 110)
            }
            for i in g.wires.indices { g.wires[i].points = [] }
        }
        canvas.fit(animated: true)
    }

    @objc func run() { if let path { runFlow(path) } }

    func runFlow(_ path: String) {
        if path == self.path {
            guard finishDocument(), savedDiagnostic == nil else { return }
        }
        do {
            let doc = try currentSnapshot(path)
            saveFailure = nil
            updateTrace()
            try Core.checked("flow.run", ["path": path, "revision": doc.revision])
            problem(nil)
        } catch {
            saveFailure = "Could not run workflow. " + error.localizedDescription
            problem(nil)
            if path == self.path { offerRecovery() }
        }
    }

    func reloadFlow(_ p: String) {
        guard p == path else { return load(p) }
        guard finishDocument() else { return }
        reloadKinds()
        list.reload()
        loadRevision(p)
    }

    private func ask(_ title: String, _ value: String, _ ok: String, _ done: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(string: value)
        field.placeholderString = "Name"
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 22)
        alert.accessoryView = field
        alert.addButton(withTitle: ok)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { r in
            let s = field.stringValue.trimmingCharacters(in: .whitespaces)
            if r == .alertFirstButtonReturn, !s.isEmpty { done(s) }
        }
    }

    private func freePath(_ name: String) -> String {
        var slug = name.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if slug.isEmpty { slug = "workflow" }
        let dir = (Core.dict("status").dict("paths").str("config") as NSString).appendingPathComponent("flows")
        var file = (dir as NSString).appendingPathComponent("\(slug).lua")
        var n = 2
        while FileManager.default.fileExists(atPath: file) {
            file = (dir as NSString).appendingPathComponent("\(slug)-\(n).lua")
            n += 1
        }
        return file
    }

    @objc func newFlow() {
        ask("New Workflow", "", "Create") { [weak self] name in
            guard let self, self.finishDocument() else { return }
            let file = self.freePath(name)
            var g = Graph()
            g.meta = ["name": name, "icon": "point.3.connected.trianglepath.dotted"]
            g.nodes = [FNode(id: "trigger", kind: "command", args: [["value": name]], comment: "", pos: CGPoint(x: 100, y: 160)),
                       FNode(id: "done", kind: "toast", args: [["value": "Hello from {input}"]], comment: "", pos: CGPoint(x: 400, y: 160))]
            g.wires = [FWire(from: "trigger", port: "out", to: "done")]
            do {
                _ = try self.save(["path": file, "graph": g.json(), "revision": NSNull()])
                self.list.reload()
                self.load(file)
            } catch { self.problem(error.localizedDescription) }
        }
    }

    @objc private func newFormWorkflow() {
        guard finishDocument() else { return }
        ask("New Form Workflow", "", "Create") { [weak self] name in
            guard let self, self.finishDocument() else { return }
            do {
                let source = try WorkflowDesigner.scaffold(name: name)
                let file = self.freePath(name)
                _ = try self.save(["path": file, "source": source, "revision": NSNull()])
                self.list.reload()
                self.loadRevision(file)
                self.mode.setSelected(false, forSegment: 0)
                self.mode.setSelected(true, forSegment: 2)
                self.modeChanged()
            } catch { NSAlert(error: error).beginSheetModal(for: self.window) }
        }
    }

    private func writeDesign(before: String, after: String) throws {
        guard let path, code.string == before else {
            throw DocumentError(message: "The Lua buffer changed before the form could be saved.")
        }
        guard finishSaving(formSource: after), let revision else {
            throw DocumentError(message: saveFailure ?? savedDiagnostic ?? "Save the Lua workflow before editing its form.")
        }

        do {
            let result = try save(["path": path, "source": after, "revision": revision])
            self.revision = result.revision
            dirty = false
            allowDraft = false
            saveFailure = nil
            savedDiagnostic = result.diagnostic
            writing = true
            code.setSource(after)
            writing = false
            var next = Graph(Core.dict("flow.parse", ["source": after]))
            let positions = Dictionary(graph.nodes.map { ($0.id, $0.pos) }, uniquingKeysWith: { first, _ in first })
            for i in next.nodes.indices {
                if let pos = positions[next.nodes[i].id] { next.nodes[i].pos = pos }
            }
            graph = next
            undo = []
            redo = []
            committed = after
            updateTrace()
            canvas.reload()
            inspector.refresh()
            problem(savedDiagnostic)
            list.reload()
        } catch {
            saveFailure = "Could not save the form. " + error.localizedDescription
            problem(nil)
            offerRecovery(formSource: after)
            throw error
        }
    }

    private func metadata(_ source: String, _ key: String, _ value: Any) throws -> String {
        guard let result = try Core.checked("flow.metadata", ["source": source, "key": key, "value": value]) as? String else {
            throw DocumentError(message: "Edit this workflow setting in Lua.")
        }
        return result
    }

    @discardableResult
    private func edit(_ p: String, _ key: String, _ value: Any) -> Bool {
        guard finishDocument(), p != path || savedDiagnostic == nil else { return false }
        do {
            let doc = try currentSnapshot(p)
            let source = try metadata(doc.source, key, value)
            let result = try save(["path": p, "source": source, "revision": doc.revision])
            list.reload()
            guard p == path else { return true }
            revision = result.revision
            savedDiagnostic = result.diagnostic
            graph.meta = Graph(Core.dict("flow.parse", ["source": source])).meta
            committed = source
            updateTrace()
            writing = true
            code.setSource(source)
            writing = false
            undo = []
            redo = []
            name = graph.meta.str("name").isEmpty ? (p as NSString).lastPathComponent : graph.meta.str("name")
            inspector.refresh()
            problem(savedDiagnostic)
            return true
        } catch {
            problem(error.localizedDescription)
            return false
        }
    }

    func editMetadata(_ key: String, _ value: String) -> Bool {
        guard let path else { return false }
        return edit(path, key, value)
    }

    func renameFlow(_ p: String) {
        let old = list.flows.first { $0.str("path") == p }?.str("name") ?? ""
        ask("Rename Workflow", old, "Rename") { [weak self] name in self?.edit(p, "name", name) }
    }

    func duplicateFlow(_ p: String) {
        guard finishDocument(), p != path || savedDiagnostic == nil else { return }
        do {
            let doc = try currentSnapshot(p)
            guard let parsed = try Core.checked("flow.parse", ["source": doc.source]) as? [String: Any] else {
                throw DocumentError(message: "Zwei could not read the workflow graph.")
            }
            let g = Graph(parsed)
            let base = g.meta.str("name").isEmpty ? ((p as NSString).lastPathComponent as NSString).deletingPathExtension : g.meta.str("name")
            let source = try metadata(doc.source, "name", base + " Copy")
            let file = freePath(base + " copy")
            _ = try save(["path": file, "source": source, "revision": NSNull()])
            list.reload()
            load(file)
        } catch { problem(error.localizedDescription) }
    }

    func setEnabled(_ p: String, _ on: Bool) {
        edit(p, "disabled", !on)
    }

    func deleteFlow(_ p: String) {
        if p == path, !finishDocument() { return }
        let expected: String
        do { expected = try currentSnapshot(p).revision }
        catch { problem(error.localizedDescription); return }
        let name = list.flows.first { $0.str("path") == p }?.str("name") ?? "this workflow"
        let alert = NSAlert()
        alert.messageText = "Delete “\(name)”?"
        alert.informativeText = "The workflow file moves to the Trash."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] r in
            guard let self, r == .alertFirstButtonReturn else { return }
            if p == self.path, !self.finishDocument() { return }
            do {
                guard try self.currentSnapshot(p).revision == expected else {
                    throw DocumentError(message: "This workflow changed. Review the new version before deleting it.")
                }
                try FileManager.default.trashItem(at: URL(fileURLWithPath: p), resultingItemURL: nil)
            }
            catch { self.problem(error.localizedDescription); return }
            Core.call("flow.reload", ["path": p])
            self.list.reload()
            guard p == self.path else { return }
            self.discardDocument()
            if let first = self.list.flows.first { self.load(first.str("path")) }
        }
    }

    func placeholder() {
        let empty = graph.nodes.isEmpty && graph.code.isEmpty
        let s: StageModel.State = path == nil ? (list.rows.isEmpty ? .noFlows : .noSelection) : empty ? .blank : .none
        stage.setEmpty(s)
        updatePanes()
    }

    @objc func browseTemplates() {
        guard let templates = Core.call("flow.templates") as? [[String: Any]], !templates.isEmpty else {
            problem("Could not load workflow templates. Reopen Templates to retry.")
            return
        }
        let items = templates.map {
            Template(id: $0.str("id"), name: $0.str("name"), icon: $0.str("icon"), summary: $0.str("summary"))
        }
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 540), styleMask: [.titled, .fullSizeContentView],
                             backing: .buffered, defer: false)
        sheet.titlebarAppearsTransparent = true
        sheet.contentViewController = NSHostingController(rootView: TemplateGallery(items: items) { [weak self, weak sheet] id in
            guard let self else { return }
            if let sheet { self.window.endSheet(sheet) }
            guard let id, self.finishDocument() else { return }
            if id.isEmpty {
                DispatchQueue.main.async { self.newFlow() }
                return
            }
            do {
                let r = try Core.checked("flow.create", ["id": id]) as? [String: Any]
                guard let p = r?["path"] as? String else {
                    throw DocumentError(message: r?["error"] as? String ?? "Could not create this workflow.")
                }
                self.list.reload()
                self.load(p)
            } catch { NSAlert(error: error).beginSheetModal(for: self.window) }
        })
        window.beginSheet(sheet)
    }

    func exportFlow(_ p: String) {
        if p == path, !finishDocument() { return }
        do {
            let doc = try currentSnapshot(p)
            saveFailure = nil
            problem(savedDiagnostic)
            exportSnapshot(Data(doc.source.utf8), from: p)
        } catch {
            saveFailure = "Could not export workflow. " + error.localizedDescription
            problem(nil)
            if p == path { offerRecovery() }
        }
    }

    private func exportSnapshot(_ data: Data, from p: String, draft: Bool = false, form: Bool = false) {
        let panel = NSSavePanel()
        let source = URL(fileURLWithPath: p)
        panel.nameFieldStringValue = draft ? source.deletingPathExtension().lastPathComponent + "-draft.lua" : source.lastPathComponent
        panel.message = draft ? "Save a copy of the unsaved Lua draft." : "Export the workflow as a Lua file you can share."
        if form {
            panel.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + "-form.json"
            panel.message = "Save the unsaved form tree separately from the Lua source."
        }
        panel.beginSheetModal(for: window) { r in
            guard r == .OK, let url = panel.url else { return }
            do {
                if draft, Self.sameFile(source, url) {
                    throw DocumentError(message: "Choose a different file for the draft copy.")
                }
                try Self.export(data, from: source, to: url)
            } catch { NSAlert(error: error).runModal() }
        }
    }

    private static func sameFile(_ a: URL, _ b: URL) -> Bool {
        let a = a.standardizedFileURL.resolvingSymlinksInPath()
        let b = b.standardizedFileURL.resolvingSymlinksInPath()
        if a == b { return true }
        let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let lhs = (try? a.resourceValues(forKeys: keys))?.fileResourceIdentifier as? NSObject,
              let rhs = (try? b.resourceValues(forKeys: keys))?.fileResourceIdentifier as? NSObject else { return false }
        return lhs.isEqual(rhs)
    }

    private static func export(_ data: Data, from source: URL, to destination: URL) throws {
        if !sameFile(source, destination) { try data.write(to: destination, options: .atomic) }
    }

    func showCode(_ raw: String, occurrence: Int = 0) {
        if !mode.isSelected(forSegment: 1) {
            mode.setSelected(true, forSegment: 1)
            modeChanged()
        }
        let source = code.string as NSString
        var offset = 0
        for index in 0...occurrence {
            let at = source.range(of: raw, options: [], range: NSRange(location: offset, length: source.length - offset))
            guard at.location != NSNotFound else { break }
            if index == occurrence { code.reveal(line: code.line(of: at.location) + 1) }
            offset = NSMaxRange(at)
        }
        window.makeFirstResponder(code)
    }

    @objc func fit() { canvas.fit(animated: true) }
    @objc func layout() { autoLayout() }

    func windowShouldClose(_ sender: NSWindow) -> Bool { finishDocument() }

    func windowDidResignKey(_ notification: Notification) {
        BlockTip.shared.hide()
        canvas.cancelWireDrag()
        canvas.cancelNodeDrag()
        canvas.stopAnimation()
        toolbox.cancelQuickAdd()
    }

    func applyTheme() {
        backdrop.apply(Theme.current)
        canvas.needsDisplay = true
    }

    func windowWillClose(_ notification: Notification) {
        BlockTip.shared.hide()
        canvas.cancelWireDrag()
        canvas.cancelNodeDrag()
        canvas.stopAnimation()
        canvas.resetTrace()
        designer.stopPreview()
        toolbox.cancelQuickAdd()
        for pane in [toolsPane, detailsPane] { pane.stopDrag(); pane.setAvailable(false) }
        Core.call("flow.trace", ["on": false])
    }
}

extension FlowEditor: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // Items before the tracking separator only get the sidebar's width, so they overflow once it collapses.
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, .init("new"), .init("layout"), .init("fit"), .init("panes"), .init("mode"), .init("run")]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        func button(_ symbol: String, _ label: String, _ action: Selector) {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            item.label = label
            item.toolTip = label
            item.target = self
            item.action = action
            item.isBordered = true
        }
        switch id.rawValue {
        case "panes":
            let m = NSMenuToolbarItem(itemIdentifier: id)
            m.image = NSImage(systemSymbolName: "rectangle.split.3x1", accessibilityDescription: "Editor Panes")
            m.label = "Editor Panes"
            m.toolTip = "Dock, float or hide editor panes"
            m.menu = NSMenu()
            m.menu.delegate = self
            return m
        case "new":
            let m = NSMenuToolbarItem(itemIdentifier: id)
            m.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New Workflow")
            m.label = "New Workflow"
            m.toolTip = "New Workflow"
            m.target = self
            m.action = #selector(newFlow)
            let menu = NSMenu()
            menu.addItem(withTitle: "New Workflow…", action: #selector(newFlow), keyEquivalent: "").target = self
            menu.addItem(withTitle: "New from Template…", action: #selector(browseTemplates), keyEquivalent: "").target = self
            menu.addItem(withTitle: "New Form Workflow…", action: #selector(newFormWorkflow), keyEquivalent: "").target = self
            menu.items[0].image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
            menu.items[1].image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: nil)
            menu.items[2].image = NSImage(systemSymbolName: "rectangle.and.pencil.and.ellipsis", accessibilityDescription: nil)
            m.menu = menu
            return m
        case "run":
            button("play.fill", "Run", #selector(run))
            item.style = .prominent
        case "fit": button("arrow.up.left.and.arrow.down.right", "Zoom to Fit", #selector(fit))
        case "layout": button("rectangle.3.group", "Tidy Up", #selector(layout))
        case "mode":
            item.view = mode
            item.label = "View"
        default: return nil
        }
        return item
    }
}

extension FlowEditor: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for pane in [toolsPane, detailsPane] {
            let item = menu.addItem(withTitle: pane.title, action: nil, keyEquivalent: "")
            item.submenu = pane.menu
        }
    }
}

final class StageArea: NSView {
    weak var canvas: FlowCanvas?
    let model = StageModel()
    lazy var host = StageHost(model: model)
    let banner = Banner()
    let map = MiniMap()
    let title: NSTextField = {
        let t = NSTextField(labelWithString: "")
        t.lineBreakMode = .byTruncatingMiddle
        t.maximumNumberOfLines = 1
        t.setAccessibilityRole(.staticText)
        return t
    }()

    func setEmpty(_ s: StageModel.State) {
        if model.state != s { model.state = s }
        let none = s == .noFlows || s == .noSelection
        host.isHidden = s == .none
        canvas?.isHidden = none
        map.update()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        host.frame = bounds
        canvas?.frame = bounds
        let pad: CGFloat = 12
        if banner.superview == nil { addSubview(banner) }
        banner.place(in: bounds)
        if map.superview == nil {
            map.canvas = canvas
            addSubview(map, positioned: .above, relativeTo: canvas)
        }
        let m = NSRect(x: bounds.width - MiniMap.size.width - pad, y: pad, width: MiniMap.size.width, height: MiniMap.size.height)
        map.frame = m
        map.update()
        if title.superview == nil { addSubview(title, positioned: .above, relativeTo: canvas) }
        let t = Theme.of(window)
        title.font = t.font(UI.Size.body, .semibold)
        title.textColor = t.text
        title.isHidden = canvas?.isHidden ?? true
        let fit = title.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 100)) ?? .zero
        let h = ceil(fit.height)
        let w = max(0, min(ceil(fit.width), bounds.width - UI.Space.l * 2))
        title.frame = NSRect(x: UI.Space.l, y: (bounds.height - safeAreaInsets.top - UI.Space.s - h).rounded(), width: w, height: h)
    }
}

enum Selection: Equatable {
    case none
    case node(String)
    case wire(Int)
}

enum Hover: Equatable {
    case none
    case out(String, String)
    case input(String)
    case node(String)
    case wire(Int)
}

enum FlowPrefs {
    nonisolated(unsafe) static var grid: CGFloat = 20
    nonisolated(unsafe) static var snap = true
    nonisolated(unsafe) static var wires = "curved"
    nonisolated(unsafe) static var zoom: CGFloat = 1
    nonisolated(unsafe) static var fit = true

    static func reload() {
        zoom = CGFloat(max(0.3, min(2.2, (Core.option("flows.zoom") as? NSNumber)?.doubleValue ?? 1)))
        fit = (Core.option("flows.fit") as? NSNumber)?.boolValue ?? true
        grid = CGFloat(max(4, (Core.option("flows.grid") as? NSNumber)?.doubleValue ?? 20))
        snap = (Core.option("flows.snap") as? NSNumber)?.boolValue ?? true
        wires = Core.option("flows.wires") as? String ?? "curved"
    }
}

final class FlowCanvas: DrawnView {
    weak var editor: FlowEditor?
    var selected: Selection = .none { didSet { if selected != oldValue { refresh() } } }
    /// Every selected node, in selection order; the last is the one the inspector shows.
    var group: [String] = [] { didSet { if group != oldValue { refresh() } } }
    var selection: [String] {
        var out = group
        if case let .node(id) = selected, !out.contains(id) { out.append(id) }
        return out
    }
    var hover: Hover = .none { didSet { if hover != oldValue { refresh() } } }
    var pan = CGPoint(x: 0, y: 0)
    var zoom: CGFloat = 1
    private var nodes: [String: NodeView] = [:]
    private var blocks: [String: FNode] = [:]
    private var outputs: [String: [String]] = [:]
    private var incoming: Set<String> = []
    private var outgoing: [String: Set<String>] = [:]
    private var movedPositions: [String: CGPoint] = [:]
    private var cards: [CodeCard] = []
    private let ports = PortLayer()
    private var drag: Drag?
    private var link: CADisplayLink?
    private var springs: [String: (h: CGFloat, v: CGFloat)] = [:]
    private var pulses: [Int: CFTimeInterval] = [:]
    private var tracking: NSTrackingArea?
    private var wirePreview: (index: Int, original: FWire, wire: FWire)?
    private var menuKinds: [[Int]: Entry] = [:]
    private var menuPick: ((Entry) -> Void)?
    /// Hit-test geometry in view space as last drawn: ports front to back, wire paths, and their stroked outlines once tested.
    private struct Geo {
        var ports: [(CGPoint, Hover)] = []
        var wires: [(index: Int, path: CGPath, bounds: CGRect)] = []
        var strokes: [Int: CGPath] = [:]
    }
    private var geo: Geo?

    enum Drag {
        case node(String, CGPoint, [String: CGPoint], Bool)
        case marquee(CGPoint, CGPoint, [String])
        case connect(String, String, CGPoint?)
        case point(Int, Bool, CGPoint)
        case tension(CGFloat)
        case pan(CGPoint)
    }

    static let size = CGSize(width: 200, height: 56)

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        ports.canvas = self
        addSubview(ports)
        registerForDraggedTypes([flowKind])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Workflow canvas")
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var graph: Graph { editor?.graph ?? Graph() }

    var selectedWire: FWire? {
        if case let .wire(i) = selected { return graph.wires[safe: i] }
        return nil
    }

    func wireSelection(_ wire: FWire) -> Selection {
        graph.wires.firstIndex(where: { Self.key($0) == Self.key(wire) }).map(Selection.wire) ?? .none
    }

    func toView(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * zoom + pan.x, y: p.y * zoom + pan.y) }
    func toWorld(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - pan.x) / zoom, y: (p.y - pan.y) / zoom) }

    fileprivate func refresh() {
        needsDisplay = true
        ports.needsDisplay = true
        let sel = Set(selection)
        for (id, v) in nodes {
            guard v.body.selected != sel.contains(id) || v.body.hovered != (hover == .node(id)) else { continue }
            v.body.selected = sel.contains(id)
            v.body.hovered = hover == .node(id)
            v.body.needsDisplay = true
        }
    }

    fileprivate func refreshGeometry() {
        geo = nil
        springs.removeAll()
        refresh()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        for view in nodes.values { view.body.needsDisplay = true }
        refresh()
    }

    override func layout() {
        super.layout()
        ports.frame = bounds
        place()
    }

    func reload() {
        cancelWireDrag()
        cancelNodeDrag()
        editor?.toolbox.cancelQuickAdd()
        pulses.removeAll(keepingCapacity: true)
        let g = graph
        blocks = Dictionary(g.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        outputs = blocks.mapValues { editor?.ports($0) ?? ["out"] }
        incoming = Set(g.wires.map(\.to))
        outgoing = [:]
        for wire in g.wires {
            outgoing[wire.from, default: []].insert(wire.port)
            if wire.port == "err", outputs[wire.from]?.contains("err") == false { outputs[wire.from]?.append("err") }
        }
        for id in nodes.keys where blocks[id] == nil { nodes.removeValue(forKey: id)?.removeFromSuperview() }
        let selectedIDs = Set(selection)
        for n in g.nodes {
            let id = n.id
            let v = nodes[n.id] ?? {
                let v = NodeView()
                v.press = { [weak self] in
                    guard let self, let node = self.blocks[id] else { return }
                    self.window?.makeFirstResponder(self)
                    self.editor?.select(.node(node.id))
                    self.reveal(node)
                }
                addSubview(v, positioned: .below, relativeTo: ports)
                nodes[n.id] = v
                return v
            }()
            v.body.node = n
            v.body.kind = editor?.kinds[n.kind]
            v.body.selected = selectedIDs.contains(n.id)
            v.alphaValue = 1
            v.body.needsDisplay = true
            v.setAccessibilityLabel((editor?.kinds[n.kind]?.title ?? n.kind) + ", " + n.id)
        }
        let code = g.code.map { $0.str("code").trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        while cards.count > code.count { cards.removeLast().removeFromSuperview() }
        while cards.count < code.count {
            let c = CodeCard()
            addSubview(c, positioned: .below, relativeTo: ports)
            cards.append(c)
        }
        var occurrences: [String: Int] = [:]
        for (c, raw) in zip(cards, code) {
            c.code = raw
            let occurrence = occurrences[raw, default: 0]
            occurrences[raw] = occurrence + 1
            c.onOpen = { [weak self] in self?.editor?.showCode(raw, occurrence: occurrence) }
        }
        place()
        let live = Set(g.wires.map(Self.key))
        springs = springs.filter { live.contains($0.key) }
        animate()
        refresh()
        editor?.placeholder()
    }

    func position(_ node: FNode) -> CGPoint { movedPositions[node.id] ?? node.pos }

    private func place() {
        geo = nil
        for n in graph.nodes {
            guard let v = nodes[n.id] else { continue }
            let o = toView(position(n))
            let s = window?.backingScaleFactor ?? 2
            func px(_ v: CGFloat) -> CGFloat { (v * s).rounded() / s }
            v.frame = NSRect(x: px(o.x), y: px(o.y), width: px(Self.size.width * zoom), height: px(Self.size.height * zoom))
            v.bounds = NSRect(origin: .zero, size: Self.size)
        }
        let s = UI.scale(self)
        for (c, r) in zip(cards, cardRects()) {
            let o = toView(r.origin)
            c.frame = UI.snap(NSRect(x: o.x, y: o.y, width: r.width * zoom, height: r.height * zoom), s)
            c.bounds = NSRect(origin: .zero, size: r.size)
        }
        (superview as? StageArea)?.map.update()
    }

    private func cardRects() -> [CGRect] {
        let ns = graph.nodes
        var x = ns.lazy.map { self.position($0).x }.min() ?? 80
        let y = (ns.lazy.map { self.position($0).y }.max() ?? 0) + Self.size.height + FlowPrefs.grid * 3
        return cards.map { c in
            defer { x += CodeCard.width + FlowPrefs.grid }
            return CGRect(x: x, y: y, width: CodeCard.width, height: c.height)
        }
    }

    private var tween: (pan: CGPoint, zoom: CGFloat, to: CGPoint, toZoom: CGFloat, t0: CFTimeInterval)?

    func go(pan p: CGPoint, zoom z: CGFloat, animated: Bool) {
        guard animated, Motion.on, !Theme.current.reduceMotion, window?.isVisible == true, !isHiddenOrHasHiddenAncestor else {
            tween = nil
            pan = p
            zoom = z
            place()
            refresh()
            return
        }
        tween = (pan, zoom, p, z, CACurrentMediaTime())
        animate()
    }

    func center(on w: CGPoint, animated: Bool = false) {
        go(pan: CGPoint(x: bounds.midX - w.x * zoom, y: bounds.midY - w.y * zoom), zoom: zoom, animated: animated)
    }

    func fit(animated: Bool, automatic: Bool = false) {
        var box = graph.nodes.reduce(CGRect.null) { $0.union(CGRect(origin: position($1), size: Self.size)) }
        for rect in cardRects() { box = box.union(rect) }
        for (_, path, _) in geometry().wires {
            let r = path.boundingBoxOfPath
            if !r.isNull { box = box.union(CGRect(origin: toWorld(r.origin), size: CGSize(width: r.width / zoom, height: r.height / zoom))) }
        }
        guard !box.isNull, bounds.width > 0, bounds.height > 0 else {
            go(pan: CGPoint(x: 260, y: 80), zoom: FlowPrefs.zoom, animated: false)
            return
        }
        let avail = bounds.insetBy(dx: min(140, bounds.width / 5), dy: min(100, bounds.height / 5))
        let z = automatic && !FlowPrefs.fit ? FlowPrefs.zoom
            : max(0.04, min(1.15 * FlowPrefs.zoom, min(avail.width / box.width, avail.height / box.height)))
        go(pan: CGPoint(x: bounds.midX - box.midX * z, y: bounds.midY - box.midY * z), zoom: z, animated: animated)
    }

    func outPort(_ id: String, _ port: String) -> CGPoint? {
        guard let n = blocks[id], let ports = outputs[id] else { return nil }
        let p = position(n)
        let i = CGFloat(ports.firstIndex(of: port) ?? 0)
        return CGPoint(x: p.x + Self.size.width, y: p.y + Self.size.height * (i + 1) / CGFloat(ports.count + 1))
    }

    func inPort(_ id: String) -> CGPoint? {
        guard let n = blocks[id] else { return nil }
        let p = position(n)
        return CGPoint(x: p.x, y: p.y + Self.size.height / 2)
    }

    fileprivate func outputNames(_ id: String) -> [String] { outputs[id] ?? [] }
    fileprivate func connected(_ id: String, port: String? = nil) -> Bool {
        if let port { return outgoing[id]?.contains(port) == true }
        return incoming.contains(id)
    }

    private func reach(_ a: CGPoint, _ b: CGPoint, _ tension: CGFloat) -> CGFloat {
        min(max(abs(b.x - a.x) * 0.5, 50), 260) * tension
    }

    static func key(_ w: FWire) -> String { "\(w.from).\(w.port)>\(w.to)" }

    func wirePath(_ i: Int) -> CGPath? {
        let wires = graph.wires
        guard wires.indices.contains(i) else { return nil }
        if case .connect(_, _, .some) = drag, wirePreview?.index == i { return nil }
        let w = displayedWire(i, wires[i])
        guard let a = outPort(w.from, w.port), let b = inPort(w.to) else { return nil }
        let h = springMotion ? (springs[Self.key(w)]?.h ?? reach(a, b, w.tension)) : reach(a, b, w.tension)
        return Self.curve(toView(a), toView(b), w.points.map(toView), h * zoom, w.tension, block: Self.size.height * zoom)
    }

    private func displayedWire(_ i: Int, _ wire: FWire) -> FWire {
        if let preview = wirePreview, preview.index == i, preview.original == wire { return preview.wire }
        return wire
    }

    static func curve(_ a: CGPoint, _ b: CGPoint, _ mid: [CGPoint], _ h: CGFloat, _ tension: CGFloat, block: CGFloat = 0) -> CGPath {
        let style = FlowPrefs.wires
        let p = CGMutablePath()
        let pts = [a] + mid + [b]
        p.move(to: a)
        if style == "straight" {
            for q in pts.dropFirst() { p.addLine(to: q) }
            return p
        }
        if mid.isEmpty, b.x < a.x { return back(p, a, b, style == "angled" ? 0 : h, block) }
        if style == "angled", mid.isEmpty {
            let x = (a.x + b.x) / 2
            p.addLine(to: CGPoint(x: x, y: a.y))
            p.addLine(to: CGPoint(x: x, y: b.y))
            p.addLine(to: b)
            return p
        }
        var t: [CGPoint] = []
        for i in pts.indices {
            if i == 0 || i == pts.count - 1 {
                t.append(CGPoint(x: h * 3, y: 0))
            } else {
                t.append(CGPoint(x: (pts[i + 1].x - pts[i - 1].x) * 0.5 * tension, y: (pts[i + 1].y - pts[i - 1].y) * 0.5 * tension))
            }
        }
        for i in 0..<pts.count - 1 {
            let c1 = CGPoint(x: pts[i].x + t[i].x / 3, y: pts[i].y + t[i].y / 3)
            let c2 = CGPoint(x: pts[i + 1].x - t[i + 1].x / 3, y: pts[i + 1].y - t[i + 1].y / 3)
            p.addCurve(to: pts[i + 1], control1: c1, control2: c2)
        }
        return p
    }

    /// A wire into a block to the left: out to the right, along the gap between the rows (or under both
    /// blocks on one row), and in from the left, with rounded corners scaled to the distance.
    private static func back(_ p: CGMutablePath, _ a: CGPoint, _ b: CGPoint, _ h: CGFloat, _ block: CGFloat) -> CGPath {
        let gap = max(block, 24)
        let y = abs(b.y - a.y) > gap ? (a.y + b.y) / 2 : max(a.y, b.y) + gap
        let x1 = a.x + max(h * 0.3, 12), x2 = b.x - max(h * 0.3, 12)
        let r = max(0, min(h * 0.3, abs(y - a.y) / 2, abs(b.y - y) / 2))
        let corners = [CGPoint(x: x1, y: a.y), CGPoint(x: x1, y: y), CGPoint(x: x2, y: y), CGPoint(x: x2, y: b.y), b]
        for i in 0..<corners.count - 1 {
            if r > 0 { p.addArc(tangent1End: corners[i], tangent2End: corners[i + 1], radius: r) }
            else { p.addLine(to: corners[i]) }
        }
        p.addLine(to: b)
        return p
    }

    private func geometry() -> Geo {
        if let geo { return geo }
        let g = graph
        var out = Geo()
        for n in g.nodes.reversed() {
            let kind = editor?.kinds[n.kind]
            for port in outputNames(n.id) {
                if let q = outPort(n.id, port) { out.ports.append((toView(q), .out(n.id, port))) }
            }
            if kind?.trigger != true, kind?.passive != true, let q = inPort(n.id) { out.ports.append((toView(q), .input(n.id))) }
        }
        out.wires = g.wires.indices.compactMap { i in wirePath(i).map { (i, $0, $0.boundingBoxOfPath) } }
        geo = out
        return out
    }

    private func hit(_ p: CGPoint) -> Hover {
        let g = geometry()
        let radius = max(5, min(12, 10 * zoom))
        let nearby = g.ports.lazy.map { (hypot($0.0.x - p.x, $0.0.y - p.y), $0.1) }.filter { $0.0 < radius }
        if let h = nearby.min(by: { $0.0 < $1.0 })?.1 { return h }
        let w = toWorld(p)
        if let n = graph.nodes.last(where: { NSRect(origin: position($0), size: Self.size).contains(w) }) { return .node(n.id) }
        for (i, path, bounds) in g.wires.reversed() where bounds.insetBy(dx: -10, dy: -10).contains(p) {
            let stroke = g.strokes[i] ?? path.copy(strokingWithWidth: 14, lineCap: .round, lineJoin: .round, miterLimit: 1)
            geo?.strokes[i] = stroke
            if stroke.contains(p) { return .wire(i) }
        }
        return .none
    }

    private func waypoint(at p: CGPoint) -> (Int, Int)? {
        guard case let .wire(i) = selected, i < graph.wires.count else { return nil }
        for (k, q) in graph.wires[i].points.enumerated() {
            let v = toView(q)
            if hypot(v.x - p.x, v.y - p.y) < 10 { return (i, k) }
        }
        return nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        var step = FlowPrefs.grid * zoom
        while step < 14 { step *= 2 }
        let tile = Self.tile(step: (step * 2).rounded() / 2, dark: effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        ctx.saveGState()
        NSGraphicsContext.current?.patternPhase = NSPoint(x: pan.x.truncatingRemainder(dividingBy: step), y: bounds.height - pan.y.truncatingRemainder(dividingBy: step))
        NSColor(patternImage: tile).setFill()
        dirtyRect.fill()
        ctx.restoreGState()
        let accent = NSColor.controlAccentColor
        let g = graph
        for (i, path, bounds) in geometry().wires where bounds.insetBy(dx: -10, dy: -10).intersects(dirtyRect) || selected == .wire(i) {
            let sel = selected == .wire(i), hov = hover == .wire(i)
            let alt = g.wires[i].port == "no" || g.wires[i].port == "err"
            ctx.addPath(path)
            ctx.setLineCap(.round)
            ctx.setLineWidth((sel ? 3.4 : hov ? 3 : 2.2) * max(0.7, min(zoom, 1.3)))
            let base: NSColor = alt ? .systemOrange : .secondaryLabelColor
            ctx.setStrokeColor((sel ? accent : base.withAlphaComponent(hov ? 0.95 : 0.55)).cgColor)
            ctx.strokePath()
            if let start = pulses[i] {
                let t = min(1, CGFloat((CACurrentMediaTime() - start) / 0.6))
                let pt = Self.point(on: path, at: t)
                ctx.setFillColor(accent.withAlphaComponent(1 - t * 0.5).cgColor)
                ctx.fillEllipse(in: CGRect(x: pt.x - 5, y: pt.y - 5, width: 10, height: 10))
            }
            if sel {
                for q in displayedWire(i, g.wires[i]).points.map(toView) {
                    let r = CGRect(x: q.x - 5.5, y: q.y - 5.5, width: 11, height: 11)
                    ctx.setFillColor((Theme.current.background ?? .windowBackgroundColor).cgColor)
                    ctx.fillEllipse(in: r)
                    ctx.setStrokeColor(accent.cgColor)
                    ctx.setLineWidth(2)
                    ctx.strokeEllipse(in: r)
                }
            }
        }
        if case let .connect(id, port, to?) = drag, let a = outPort(id, port).map(toView) {
            ctx.addPath(Self.curve(a, to, [], reach(a, to, 1), 1))
            ctx.setLineDash(phase: 0, lengths: [7, 6])
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(2.4)
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }
        if case let .marquee(a, b, _) = drag {
            let r = NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            ctx.setFillColor(accent.withAlphaComponent(0.12).cgColor)
            ctx.fill(r)
            ctx.setStrokeColor(accent.withAlphaComponent(0.7).cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(r.insetBy(dx: 0.5, dy: 0.5))
        }
    }

    private static var tiles: [String: NSImage] = [:]

    static func tile(step: CGFloat, dark: Bool) -> NSImage {
        let key = "\(step)|\(dark)"
        if let t = tiles[key] { return t }
        let img = NSImage(size: NSSize(width: step, height: step), flipped: false) { r in
            NSColor(white: dark ? 1 : 0, alpha: 0.13).setFill()
            NSBezierPath(ovalIn: NSRect(x: r.midX - 1, y: r.midY - 1, width: 2, height: 2)).fill()
            return true
        }
        if tiles.count > 16 { tiles.removeAll() }
        tiles[key] = img
        return img
    }

    static func bezier(_ p0: CGPoint, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ s: CGFloat) -> CGPoint {
        let u = 1 - s
        let w0 = u * u * u, w1 = 3 * u * u * s, w2 = 3 * u * s * s, w3 = s * s * s
        return CGPoint(x: w0 * p0.x + w1 * a.x + w2 * b.x + w3 * c.x, y: w0 * p0.y + w1 * a.y + w2 * b.y + w3 * c.y)
    }

    static func point(on path: CGPath, at t: CGFloat) -> CGPoint {
        var pts: [CGPoint] = []
        path.applyWithBlock { (e: UnsafePointer<CGPathElement>) in
            let el = e.pointee
            switch el.type {
            case .moveToPoint, .addLineToPoint: pts.append(el.points[0])
            case .addCurveToPoint:
                let p0: CGPoint = pts.last ?? .zero
                let a = el.points[0], b = el.points[1], c = el.points[2]
                for k in 1...12 { pts.append(bezier(p0, a, b, c, CGFloat(k) / 12)) }
            default: break
            }
        }
        guard pts.count > 1 else { return pts.first ?? .zero }
        var lengths: [CGFloat] = [0]
        for k in 1..<pts.count { lengths.append(lengths[k - 1] + hypot(pts[k].x - pts[k - 1].x, pts[k].y - pts[k - 1].y)) }
        let target = lengths[lengths.count - 1] * min(1, max(0, t))
        for k in 1..<pts.count where lengths[k] >= target {
            let f = (target - lengths[k - 1]) / max(0.001, lengths[k] - lengths[k - 1])
            return CGPoint(x: pts[k - 1].x + (pts[k].x - pts[k - 1].x) * f, y: pts[k - 1].y + (pts[k].y - pts[k - 1].y) * f)
        }
        return pts[pts.count - 1]
    }

    func resetTrace() {
        pulses.removeAll()
        for node in nodes.values { node.flash(state: "", value: "") }
    }

    func pulse(node id: String, state: String, value: String, port: String) {
        guard window?.isVisible == true, !isHiddenOrHasHiddenAncestor else { return }
        nodes[id]?.flash(state: state, value: value)
        guard !port.isEmpty, !Theme.current.reduceMotion else { return }
        let now = CACurrentMediaTime()
        for (i, w) in graph.wires.enumerated() where w.from == id && w.port == port { pulses[i] = now }
        if !pulses.isEmpty { animate() }
    }

    private func animate() {
        guard link == nil, window?.isVisible == true, !isHiddenOrHasHiddenAncestor else { return }
        link = displayLink(target: self, selector: #selector(step))
        link?.add(to: .main, forMode: .common)
    }

    private var springMotion: Bool { Motion.on && !Theme.current.reduceMotion && FlowPrefs.wires != "straight" }

    func stopAnimation() {
        link?.invalidate()
        link = nil
        tween = nil
        pulses.removeAll()
        refreshGeometry()
    }

    @objc private func step(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        if !pulses.isEmpty { pulses = pulses.filter { now - $0.value <= 0.6 } }
        var busy = !pulses.isEmpty
        let dt = CGFloat(min(1 / 30, max(1 / 240, l.targetTimestamp - l.timestamp)))
        if let tw = tween {
            let t = min(1, CGFloat((now - tw.t0) / 0.3))
            let e = 1 - pow(1 - t, 3)
            zoom = tw.zoom + (tw.toZoom - tw.zoom) * e
            pan = CGPoint(x: tw.pan.x + (tw.to.x - tw.pan.x) * e, y: tw.pan.y + (tw.to.y - tw.pan.y) * e)
            place()
            if t < 1 { busy = true } else { tween = nil }
        }
        if springMotion {
            for (i, wire) in graph.wires.enumerated() {
                let w = displayedWire(i, wire)
                guard let a = outPort(w.from, w.port), let b = inPort(w.to) else { continue }
                let target = reach(a, b, w.tension)
                let k = Self.key(w)
                var s = springs[k] ?? (target, 0)
                s.v += (-170 * (s.h - target) - 19 * s.v) * dt
                s.h += s.v * dt
                if abs(s.h - target) < 0.15, abs(s.v) < 0.15 { s = (target, 0) } else { busy = true }
                if s.h != springs[k]?.h { geo = nil }
                springs[k] = s
            }
        }
        needsDisplay = true
        ports.needsDisplay = true
        if !busy || window == nil {
            link?.invalidate()
            link = nil
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with e: NSEvent) {
        let h = hit(convert(e.locationInWindow, from: nil))
        hover = h
        tip(h)
        switch h {
        case .out, .input: NSCursor.crosshair.set()
        case .node: NSCursor.openHand.set()
        case .wire: NSCursor.pointingHand.set()
        case .none: NSCursor.arrow.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        hover = .none
        BlockTip.shared.hide()
        NSCursor.arrow.set()
    }

    func cancelWireDrag() {
        switch drag {
        case .connect?, .point?, .tension?:
            drag = nil
            wirePreview = nil
            geo = nil
            hover = .none
            refresh()
            animate()
        default: break
        }
    }

    func cancelNodeDrag() {
        guard case let .node(_, _, origins, _)? = drag else { return }
        drag = nil
        movedPositions = [:]
        editor?.toolbox.removing = false
        for id in origins.keys { nodes[id]?.alphaValue = 1 }
        place()
        refresh()
    }

    private func tip(_ h: Hover) {
        guard drag == nil, case let .node(id) = h, let n = graph.node(id), let k = editor?.kinds[n.kind], let v = nodes[id], let w = window else {
            return BlockTip.shared.hide()
        }
        BlockTip.shared.show(BlockInfo(k, ports: editor?.ports(n)), beside: w.convertToScreen(v.convert(v.bounds, to: nil)), from: self)
    }

    override func mouseDown(with e: NSEvent) {
        BlockTip.shared.hide()
        cancelWireDrag()
        cancelNodeDrag()
        window?.makeFirstResponder(self)
        guard let editor else { return }
        editor.toolbox.cancelQuickAdd()
        let p = convert(e.locationInWindow, from: nil)
        if let (w, k) = waypoint(at: p) {
            if e.clickCount == 2 {
                editor.change { g in if w < g.wires.count, k < g.wires[w].points.count { g.wires[w].points.remove(at: k) } }
            } else {
                let wire = graph.wires[w]
                wirePreview = (w, wire, wire)
                drag = .point(k, false, p)
            }
            return
        }
        switch hit(p) {
        case let .out(id, port):
            drag = .connect(id, port, nil)
        case let .input(id):
            if let i = graph.wires.lastIndex(where: { $0.to == id }) {
                let w = graph.wires[i]
                wirePreview = (i, w, w)
                drag = .connect(w.from, w.port, nil)
            }
        case let .node(id):
            if !e.modifierFlags.intersection([.shift, .command]).isEmpty {
                var ids = selection
                if let k = ids.firstIndex(of: id) { ids.remove(at: k) } else { ids.append(id) }
                editor.select(ids.last.map { .node($0) } ?? .none, group: ids)
                return
            }
            let ids = selection.contains(id) ? selection : [id]
            guard editor.select(.node(id), group: ids.count > 1 ? ids : []) else { return }
            if e.clickCount == 2 { editor.inspector.focusName = true }
            let origins = Dictionary(ids.compactMap { id in blocks[id].map { (id, $0.pos) } }, uniquingKeysWith: { first, _ in first })
            if origins[id] != nil { drag = .node(id, toWorld(p), origins, false) }
            NSCursor.closedHand.set()
        case let .wire(i):
            guard editor.select(.wire(i)) else { return }
            let w = graph.wires[i]
            wirePreview = (i, w, w)
            if e.modifierFlags.contains(.option) {
                drag = .tension(p.y)
            } else {
                let world = toWorld(p)
                var at = w.points.count
                if let a = outPort(w.from, w.port) {
                    let chain = [a] + w.points
                    if let k = chain.indices.dropFirst().first(where: { world.x < chain[$0].x }) { at = k - 1 }
                }
                drag = .point(at, true, p)
            }
        case .none:
            let adding = e.modifierFlags.contains(.shift)
            if !adding, !editor.select(.none) { return }
            if e.clickCount == 2 {
                quickAdd(at: p, from: nil)
            } else if e.modifierFlags.contains(.option) {
                drag = .pan(p)
                NSCursor.closedHand.set()
            } else {
                drag = .marquee(p, p, adding ? selection : [])
            }
        }
    }

    override func mouseDragged(with e: NSEvent) {
        guard let editor else { return }
        let p = convert(e.locationInWindow, from: nil)
        switch drag {
        case let .node(id, start, origins, _)?:
            guard let origin = origins[id] else { break }
            let w = toWorld(p)
            let grid = CGFloat(Double(FlowPrefs.grid))
            var pos = CGPoint(x: origin.x + w.x - start.x, y: origin.y + w.y - start.y)
            if FlowPrefs.snap, !e.modifierFlags.contains(.command) {
                pos = CGPoint(x: (pos.x / grid).rounded() * grid, y: (pos.y / grid).rounded() * grid)
            }
            let (dx, dy) = (pos.x - origin.x, pos.y - origin.y)
            movedPositions = origins.mapValues { CGPoint(x: $0.x + dx, y: $0.y + dy) }
            drag = .node(id, start, origins, true)
            let over = editor.toolbox.window === window && editor.toolbox.contains(window: e.locationInWindow)
            editor.toolbox.removing = over
            for k in origins.keys { nodes[k]?.alphaValue = over ? 0.4 : 1 }
            place()
            animate()
        case let .marquee(a, _, base)?:
            drag = .marquee(a, p, base)
            let r = NSRect(x: min(a.x, p.x), y: min(a.y, p.y), width: abs(p.x - a.x), height: abs(p.y - a.y))
            let hit = graph.nodes.filter { r.intersects(NSRect(origin: toView($0.pos), size: CGSize(width: Self.size.width * zoom, height: Self.size.height * zoom))) }.map(\.id)
            let ids = base + hit.filter { !base.contains($0) }
            if ids != selection { editor.select(ids.last.map { .node($0) } ?? .none, group: ids.count > 1 ? ids : []) }
        case let .connect(id, port, _)?:
            drag = .connect(id, port, p)
            if wirePreview != nil { geo = nil }
            switch hit(p) {
            case let .node(t) where t != id: hover = .input(t)
            case let .input(t) where t != id: hover = .input(t)
            default: hover = .none
            }
        case let .point(k, insert, start)?:
            if var preview = wirePreview {
                preview.wire = preview.original
                if p != start {
                    if insert { preview.wire.points.insert(toWorld(p), at: k) }
                    else { preview.wire.points[k] = toWorld(p) }
                }
                wirePreview = preview
                geo = nil
            }
        case let .tension(y0)?:
            if var preview = wirePreview {
                let t = preview.original.tension
                preview.wire.tension = p.y == y0 ? t : max(0.2, min(2.5, t + (y0 - p.y) / 120))
                wirePreview = preview
                geo = nil
                animate()
            }
        case let .pan(last)?:
            pan = CGPoint(x: pan.x + p.x - last.x, y: pan.y + p.y - last.y)
            drag = .pan(p)
            place()
        case nil: break
        }
        needsDisplay = true
        ports.needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        guard let editor else { return }
        let p = convert(e.locationInWindow, from: nil)
        let d = drag
        drag = nil
        let preview = wirePreview
        wirePreview = nil
        if preview != nil { geo = nil }
        switch d {
        case let .node(id, _, origins, moved)?:
            let now = movedPositions
            movedPositions = [:]
            place()
            if editor.toolbox.removing {
                editor.toolbox.removing = false
                for k in origins.keys { nodes[k]?.alphaValue = 1 }
                editor.delete(Array(origins.keys))
            } else if moved, now[id] != origins[id] {
                if !editor.change({ g in for i in g.nodes.indices { if let q = now[g.nodes[i].id] { g.nodes[i].pos = q } } }) { reload() }
            } else {
                place()
            }
        case .marquee?:
            needsDisplay = true
        case let .connect(id, port, .some)?:
            hover = .none
            let old = preview?.original
            switch hit(p) {
            case let .node(t), let .input(t): editor.connect(from: id, port: port, to: t, replacing: old)
            case .none: quickAdd(at: p, from: (id, port), replacing: old)
            default: break
            }
        case .point?, .tension?:
            if let preview, preview.wire != preview.original {
                let i = preview.index
                editor.change(when: { $0.wires.indices.contains(i) && $0.wires[i] == preview.original }) {
                    $0.wires[i] = preview.wire
                }
            }
        default: break
        }
        needsDisplay = true
        ports.needsDisplay = true
        mouseMoved(with: e)
    }

    override func scrollWheel(with e: NSEvent) {
        BlockTip.shared.hide()
        let p = convert(e.locationInWindow, from: nil)
        let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 8
        if e.modifierFlags.contains(.command) {
            zoom(by: max(0.5, 1 + e.scrollingDeltaY * k * 0.01), at: p)
            return
        }
        tween = nil
        pan = CGPoint(x: pan.x + e.scrollingDeltaX * k, y: pan.y + e.scrollingDeltaY * k)
        place()
        needsDisplay = true
        ports.needsDisplay = true
    }

    override func magnify(with e: NSEvent) { BlockTip.shared.hide(); zoom(by: 1 + e.magnification, at: convert(e.locationInWindow, from: nil)) }

    func zoom(by f: CGFloat, at p: CGPoint, animated: Bool = false) {
        let world = toWorld(p)
        let z = max(0.04, min(2.2, (tween?.toZoom ?? zoom) * f))
        if animated {
            go(pan: CGPoint(x: p.x - world.x * z, y: p.y - world.y * z), zoom: z, animated: true)
            return
        }
        tween = nil
        zoom = z
        pan = CGPoint(x: p.x - world.x * zoom, y: p.y - world.y * zoom)
        place()
        needsDisplay = true
        ports.needsDisplay = true
    }

    private func hop(_ dx: CGFloat, _ dy: CGFloat) {
        let g = graph
        guard case let .node(id) = selected, let n = g.node(id) else {
            if let first = g.nodes.min(by: { ($0.pos.x, $0.pos.y) < ($1.pos.x, $1.pos.y) }) { editor?.select(.node(first.id)) }
            return
        }
        let best = g.nodes.filter { $0.id != id }.compactMap { m -> (FNode, CGFloat)? in
            let vx = m.pos.x - n.pos.x, vy = m.pos.y - n.pos.y
            let along = vx * dx + vy * dy
            guard along > 1 else { return nil }
            return (m, along + abs(vx * dy) * 2 + abs(vy * dx) * 2)
        }.min { $0.1 < $1.1 }?.0
        guard let best else { return NSSound.beep() }
        editor?.select(.node(best.id))
        reveal(best)
    }

    private func reveal(_ n: FNode) {
        let r = NSRect(origin: toView(n.pos), size: CGSize(width: Self.size.width * zoom, height: Self.size.height * zoom))
        if !bounds.insetBy(dx: 40, dy: 40).contains(r) { center(on: CGPoint(x: n.pos.x + Self.size.width / 2, y: n.pos.y + Self.size.height / 2), animated: true) }
    }

    private func cycle(_ back: Bool) {
        let ns = graph.nodes.sorted { ($0.pos.x, $0.pos.y) < ($1.pos.x, $1.pos.y) }
        guard !ns.isEmpty else { return }
        var i = back ? ns.count - 1 : 0
        if case let .node(id) = selected, let k = ns.firstIndex(where: { $0.id == id }) { i = (k + (back ? ns.count - 1 : 1)) % ns.count }
        editor?.select(.node(ns[i].id))
        reveal(ns[i])
    }

    private func nudge(_ dx: CGFloat, _ dy: CGFloat) {
        let ids = Set(selection)
        let s = FlowPrefs.grid
        editor?.change { g in for i in g.nodes.indices where ids.contains(g.nodes[i].id) { g.nodes[i].pos.x += dx * s; g.nodes[i].pos.y += dy * s } }
    }

    private static let clipType = NSPasteboard.PasteboardType("net.computatorium.zwei.flow-nodes")

    @objc func undo(_ sender: Any?) { editor?.undoLast() }
    @objc func redo(_ sender: Any?) { editor?.redoLast() }

    @objc override func selectAll(_ sender: Any?) {
        let ids = graph.nodes.map(\.id)
        editor?.select(ids.last.map { .node($0) } ?? .none, group: ids)
    }

    @objc func delete(_ sender: Any?) {
        guard let editor else { return }
        if !selection.isEmpty { return editor.delete(selection) }
        if case let .wire(i) = selected, i < graph.wires.count {
            let w = graph.wires[i]
            if editor.change({ g in g.wires.removeAll { $0 == w } }) { editor.select(.none) }
        }
    }

    @objc func copy(_ sender: Any?) { _ = copySelection() }

    private func copySelection() -> Bool {
        guard let d = editor?.clip(selection), let data = try? JSONSerialization.data(withJSONObject: d) else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        guard pb.setData(data, forType: Self.clipType) else { return false }
        if let lua = Core.call("flow.render", ["graph": d]) as? String { pb.setString(lua, forType: .string) }
        return true
    }

    @objc func cut(_ sender: Any?) {
        if copySelection() { editor?.delete(selection) }
    }

    @objc func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        var d = pb.data(forType: Self.clipType).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        if d == nil, let text = pb.string(forType: .string) { d = Core.dict("flow.parse", ["source": text]) }
        guard let d else { return NSSound.beep() }
        let step = CGFloat(Double(FlowPrefs.grid))
        editor?.paste(d, by: CGPoint(x: step * 2, y: step * 2))
    }

    override func keyDown(with e: NSEvent) {
        BlockTip.shared.hide()
        guard let editor else { return }
        switch Keys.chord(e) {
        case "delete", "forwarddelete": delete(nil)
        case "cmd+z": editor.undoLast()
        case "shift+cmd+z": editor.redoLast()
        case "cmd+a": selectAll(nil)
        case "cmd+r": editor.run()
        case "shift+cmd+r": if let path = editor.path { editor.reloadFlow(path) }
        case "cmd+0": fit(animated: true)
        case "cmd+=", "shift+cmd+=": zoom(by: 1.25, at: CGPoint(x: bounds.midX, y: bounds.midY), animated: true)
        case "cmd+-": zoom(by: 1 / 1.25, at: CGPoint(x: bounds.midX, y: bounds.midY), animated: true)
        case "left": hop(-1, 0)
        case "right": hop(1, 0)
        case "up": hop(0, -1)
        case "down": hop(0, 1)
        case "alt+left": nudge(-1, 0)
        case "alt+right": nudge(1, 0)
        case "alt+up": nudge(0, -1)
        case "alt+down": nudge(0, 1)
        case "tab": cycle(false)
        case "shift+tab": cycle(true)
        case "cmd+i": if case .node = selected { editor.inspector.focusName = true }
        case "cmd+k": chooseConnection()
        case "cmd+d": editor.duplicate(selection)
        case "cmd+l": editor.autoLayout()
        case "escape":
            cancelWireDrag()
            cancelNodeDrag()
            editor.toolbox.cancelQuickAdd()
            editor.select(.none)
        case "space", "enter":
            if case let .node(id) = selected, let n = blocks[id], let port = outputs[id]?.first {
                quickAdd(at: toView(CGPoint(x: n.pos.x + 280, y: n.pos.y + Self.size.height / 2)), from: (id, port))
            } else {
                quickAdd(at: CGPoint(x: bounds.midX, y: bounds.midY), from: nil)
            }
        default: super.keyDown(with: e)
        }
    }

    private func chooseConnection() {
        guard let editor, case let .node(id) = selected, let n = blocks[id],
              var ports = outputs[id], !ports.isEmpty else {
            editor?.problem("Select a block with an output first.")
            return
        }
        let kind = editor.kinds[n.kind]
        if kind?.trigger != true, !ports.contains("err") { ports.append("err") }
        let targets = graph.nodes.filter {
            let k = editor.kinds[$0.kind]
            return $0.id != id && k?.passive != true && k?.trigger != true
        }
        let point = toView(CGPoint(x: n.pos.x + Self.size.width, y: n.pos.y + Self.size.height / 2))
        let wired = Set(graph.wires.filter { $0.from == id }.map { $0.port + "\u{1f}" + $0.to })
        let menu: [[String: Any]] = ports.map { port in
            let label = port == "err" ? "Error" : kind?.label(port) ?? port
            var items: [[String: Any]] = [["name": "Add Next Step…", "icon": "symbol:plus"]]
            for target in targets {
                let connected = wired.contains(port + "\u{1f}" + target.id)
                let k = editor.kinds[target.kind]
                items.append(["name": target.id, "detail": k?.title ?? target.kind, "checked": connected, "enabled": !connected])
            }
            return ["name": label, "children": items]
        }
        Menus.popUp(menu, in: self, at: point) { [weak self] path in
            guard let self, path.count == 2, let port = ports[safe: path[0]] else { return }
            if path[1] == 0 {
                self.quickAdd(at: self.toView(CGPoint(x: n.pos.x + 280, y: n.pos.y + Self.size.height / 2)), from: (id, port))
            } else if let target = targets[safe: path[1] - 1] {
                self.editor?.connect(from: id, port: port, to: target.id)
            }
        }
    }

    private func kindMenu(_ pick: @escaping (Entry) -> Void, inputsOnly: Bool) -> [[String: Any]] {
        guard let editor else { return [] }
        var out: [[String: Any]] = []
        var map: [[Int]: Entry] = [:]
        func row(_ e: Entry, _ path: [Int], icon: Bool = true) -> [String: Any] {
            map[path] = e
            var r: [String: Any] = ["name": e.title, "disabled": e.disabled]
            if icon { r["icon"] = e.icon.contains(":") ? e.icon : "symbol:" + e.icon }
            return r
        }
        let entries = editor.entries.filter {
            let kind = editor.kinds[$0.kind]
            return !inputsOnly || (kind?.trigger != true && kind?.passive != true)
        }
        let favorites = entries.filter { editor.toolbox.isFavorite($0) }
        if !favorites.isEmpty {
            out.append(["name": "Favorites", "icon": "symbol:star",
                        "children": favorites.enumerated().map { row($0.element, [0, $0.offset]) }])
        }
        for g in editor.groups {
            let items = entries.filter { $0.group == g.0 }
            guard !items.isEmpty else { continue }
            let gi = out.count
            var children: [[String: Any]] = []
            for e in items where e.sub.isEmpty { children.append(row(e, [gi, children.count])) }
            var subs: [String] = []
            for e in items where !e.sub.isEmpty && !subs.contains(e.sub) { subs.append(e.sub) }
            if !subs.isEmpty { children.append(["separator": true]) }
            for sub in subs {
                let si = children.count
                let acts = items.filter { $0.sub == sub }
                let kids = acts.enumerated().map { ai, e in row(e, [gi, si, ai], icon: false) }
                children.append(["name": sub, "icon": acts.first.map { $0.disabled.isEmpty ? $0.icon : "symbol:app.dashed" } ?? "",
                                 "detail": acts.first?.disabled ?? "", "children": kids])
            }
            out.append(["name": g.0, "icon": "symbol:" + g.1, "children": children])
        }
        menuKinds = map
        menuPick = pick
        return out
    }

    private func picked(_ path: [Int], offset: Int) {
        let rest = Array(path.dropFirst(offset))
        if let k = menuKinds[rest], k.disabled.isEmpty { menuPick?(k) }
    }

    func quickAdd(at p: CGPoint, from: (String, String)?, replacing old: FWire? = nil) {
        let world = toWorld(p)
        let at = CGPoint(x: world.x - (from == nil ? Self.size.width / 2 : 0), y: world.y - Self.size.height / 2)
        if let tb = editor?.toolbox, !tb.isHidden, tb.window != nil {
            tb.quickAdd(at: at, from: from, replacing: old)
            return
        }
        let items = kindMenu({ [weak self] e in self?.editor?.add(e, at: at, from: from, replacing: old) }, inputsOnly: from != nil)
        drag = nil
        needsDisplay = true
        displayIfNeeded()
        Menus.popUp(items, in: self, at: p) { [weak self] path in self?.picked(path, offset: 0) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let editor else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        switch hit(p) {
        case let .node(id):
            guard editor.select(.node(id)) else { return nil }
            let n = graph.node(id)
            let ports = n.map { editor.ports($0) } ?? []
            let port = ports.contains("out") ? "out" : ports.first
            return Menus.build([
                ["name": "Run Workflow", "icon": "symbol:play"],
                ["name": "Rename", "icon": "symbol:pencil"],
                ["name": "Duplicate", "icon": "symbol:plus.square.on.square", "key": "cmd+d"],
                ["separator": true],
                ["name": "Add Next Step", "icon": "symbol:arrow.right.circle", "enabled": port != nil,
                 "children": kindMenu({ [weak self] k in
                    guard let n, let port else { return }
                    self?.editor?.add(k, at: CGPoint(x: n.pos.x + 280, y: n.pos.y), from: (id, port))
                }, inputsOnly: true)],
                ["name": "Disconnect All", "icon": "symbol:scissors",
                 "enabled": graph.wires.contains { $0.from == id || $0.to == id }],
                ["separator": true],
                ["name": "Delete", "icon": "symbol:trash", "key": "delete"],
            ]) { [weak self] path in
                guard let self, let editor = self.editor else { return }
                switch path.first {
                case 0: editor.run()
                case 1: editor.inspector.focusName = true
                case 2: editor.duplicate(self.selection)
                case 4: self.picked(path, offset: 1)
                case 5: editor.change { g in g.wires.removeAll { $0.from == id || $0.to == id } }
                case 7: editor.deleteNode(id)
                default: break
                }
            }
        case let .wire(i):
            guard editor.select(.wire(i)) else { return nil }
            let w = graph.wires[i]
            return Menus.build([
                ["name": "Insert Step", "icon": "symbol:plus.circle", "children": kindMenu({ [weak self] k in
                    guard let self, let editor = self.editor, let a = self.outPort(w.from, w.port), let b = self.inPort(w.to) else { return }
                    let mid = CGPoint(x: (a.x + b.x) / 2 - Self.size.width / 2, y: (a.y + b.y) / 2 - Self.size.height / 2)
                    editor.addNode(kind: k.kind, at: mid, args: k.args,
                                   name: k.args == nil ? nil : (k.sub.isEmpty ? k.title : k.sub + " " + k.title),
                                   replacing: w, inserting: true)
                }, inputsOnly: true)],
                ["separator": true],
                ["name": "Straighten", "icon": "symbol:line.diagonal"],
                ["name": "Reset Shape", "icon": "symbol:point.topleft.down.to.point.bottomright.curvepath"],
                ["separator": true],
                ["name": "Delete", "icon": "symbol:trash", "key": "delete"],
            ]) { [weak self] path in
                guard let self, let editor = self.editor else { return }
                switch path.first {
                case 0: self.picked(path, offset: 1)
                case 2: editor.change { g in if let j = g.wires.firstIndex(of: w) { g.wires[j].points = []; g.wires[j].tension = 0.3 } }
                case 3: editor.change { g in if let j = g.wires.firstIndex(of: w) { g.wires[j].points = []; g.wires[j].tension = 1 } }
                case 5:
                    editor.change { g in g.wires.removeAll { $0 == w } }
                    editor.select(.none)
                default: break
                }
            }
        case let .out(id, port):
            return Menus.build([
                ["name": "Add Next Step", "icon": "symbol:arrow.right.circle", "children": kindMenu({ [weak self] k in
                    guard let n = self?.graph.node(id) else { return }
                    self?.editor?.add(k, at: CGPoint(x: n.pos.x + 280, y: n.pos.y), from: (id, port))
                }, inputsOnly: true)],
                ["name": "Disconnect", "icon": "symbol:scissors",
                 "enabled": graph.wires.contains { $0.from == id && $0.port == port }],
            ]) { [weak self] path in
                if path.first == 0 { self?.picked(path, offset: 1) }
                if path.first == 1 { editor.change { g in g.wires.removeAll { $0.from == id && $0.port == port } } }
            }
        case let .input(id):
            return Menus.build([["name": "Disconnect", "icon": "symbol:scissors",
                                 "enabled": graph.wires.contains { $0.to == id }]]) { _ in
                editor.change { g in g.wires.removeAll { $0.to == id } }
            }
        case .none:
            let world = toWorld(p)
            return Menus.build([
                ["name": "Add Step", "icon": "symbol:plus", "children": kindMenu({ [weak self] k in
                    self?.editor?.add(k, at: CGPoint(x: world.x - Self.size.width / 2, y: world.y - Self.size.height / 2))
                }, inputsOnly: false)],
                ["separator": true],
                ["name": "Tidy Up", "icon": "symbol:rectangle.3.group", "key": "cmd+l"],
                ["name": "Zoom to Fit", "icon": "symbol:arrow.up.left.and.arrow.down.right", "key": "cmd+0"],
                ["separator": true],
                ["name": "Run", "icon": "symbol:play.fill", "key": "cmd+r"],
                ["name": "Show Lua", "icon": "symbol:curlybraces"],
            ]) { [weak self] path in
                guard let self, let editor = self.editor else { return }
                switch path.first {
                case 0: self.picked(path, offset: 1)
                case 2: editor.autoLayout()
                case 3: self.fit(animated: true)
                case 5: editor.run()
                case 6:
                    editor.mode.setSelected(true, forSegment: 1)
                    editor.modeChanged()
                default: break
                }
            }
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let kind = sender.draggingPasteboard.string(forType: flowKind), kind.hasPrefix("block:"),
              let editor, let entry = editor.entries.first(where: { $0.toolboxID == String(kind.dropFirst(6)) }) else { return false }
        let w = toWorld(convert(sender.draggingLocation, from: nil))
        return editor.add(entry, at: CGPoint(x: w.x - Self.size.width / 2, y: w.y - Self.size.height / 2))
    }
}

extension FlowCanvas: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(EditActions.undo(_:)): return editor?.canUndo == true
        case #selector(EditActions.redo(_:)): return editor?.canRedo == true
        case #selector(copy(_:)), #selector(cut(_:)): return !selection.isEmpty
        case #selector(delete(_:)): return !selection.isEmpty || selected != .none
        default: return true
        }
    }
}

final class PortLayer: DrawnView {
    weak var canvas: FlowCanvas?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let c = canvas, let editor = c.editor, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let g = editor.graph
        let accent = NSColor.controlAccentColor
        let z = max(0.75, min(c.zoom, 1.25))
        func port(_ p: CGPoint, filled: Bool, color: NSColor, hot: Bool) {
            let r = (hot ? 7.5 : 5.5) * z
            let rect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor((Theme.current.background ?? .windowBackgroundColor).cgColor)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(2 * z)
            ctx.strokeEllipse(in: rect.insetBy(dx: z, dy: z))
            if filled || hot {
                ctx.setFillColor(color.cgColor)
                ctx.fillEllipse(in: rect.insetBy(dx: r * 0.42, dy: r * 0.42))
            }
        }
        for n in g.nodes {
            let k = editor.kinds[n.kind]
            if k?.trigger != true, k?.passive != true, let p = c.inPort(n.id).map(c.toView) {
                if dirtyRect.insetBy(dx: -12, dy: -12).contains(p) {
                    let hot = c.hover == .input(n.id)
                    port(p, filled: c.connected(n.id), color: hot ? accent : .secondaryLabelColor, hot: hot)
                }
            }
            let names = c.outputNames(n.id)
            for name in names {
                guard let p = c.outPort(n.id, name).map(c.toView), dirtyRect.insetBy(dx: -100, dy: -12).contains(p) else { continue }
                let hot = c.hover == .out(n.id, name)
                port(p, filled: c.connected(n.id, port: name), color: name == "out" ? accent : .systemOrange, hot: hot)
                if names.count > 1 && (hot || (c.zoom >= 0.65 && FlowCanvas.size.height * c.zoom >= CGFloat(names.count + 1) * 14 * z)) {
                    let l = NSAttributedString(string: k?.label(name) ?? name, attributes: [
                        .font: NSFont.systemFont(ofSize: 10 * z, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor,
                    ])
                    let at = CGPoint(x: p.x + 10 * z, y: p.y - l.size().height / 2)
                    let back = CGRect(origin: at, size: l.size()).insetBy(dx: -4 * z, dy: -1 * z)
                    ctx.setFillColor((Theme.current.background ?? .windowBackgroundColor).withAlphaComponent(0.94).cgColor)
                    ctx.addPath(CGPath(roundedRect: back, cornerWidth: back.height / 2, cornerHeight: back.height / 2, transform: nil))
                    ctx.fillPath()
                    l.draw(at: at)
                }
            }
        }
    }
}

final class NodeView: NSView {
    let body = NodeBody()
    var press: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        addSubview(body)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func accessibilityPerformPress() -> Bool { press?(); return press != nil }

    override func layout() {
        super.layout()
        body.frame = bounds
        let r = UI.Radius.block
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    private var flashes = 0

    /// Errors and running nodes keep their ring; other states fade after a moment unless a newer one replaced them.
    func flash(state: String, value: String) {
        body.state = state
        toolTip = value.isEmpty ? nil : value
        body.needsDisplay = true
        flashes += 1
        guard !state.isEmpty, state != "error", state != "run" else { return }
        let n = flashes
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, self.flashes == n else { return }
            self.body.state = ""
            self.body.needsDisplay = true
        }
    }
}

final class NodeBody: DrawnView {
    var node = FNode(id: "", kind: "", args: [], comment: "", pos: .zero)
    var kind: Kind? {
        didSet {
            let spec = kind?.icon ?? ""
            guard artwork == nil || spec != oldValue?.icon else { return }
            Icons.resolve(spec, size: 28, fallback: "questionmark") { [weak self] image in
                guard let self, (self.kind?.icon ?? "") == spec else { return }
                self.artwork = image
                self.needsDisplay = true
            }
        }
    }
    private var artwork: NSImage?
    var selected = false
    var hovered = false
    var state = ""

    override var isFlipped: Bool { true }

    private var summary: String {
        guard let first = node.args.first else { return node.id }
        if let v = first["value"] {
            let s: String
            if let a = v as? [Any] {
                s = a.map { (($0 as? [Any])?.first).map { "\($0)" } ?? "\($0)" }.joined(separator: ", ")
            } else if let d = v as? [String: Any] {
                s = Self.design(d["design"] as? [String: Any] ?? d) ?? d.keys.sorted().joined(separator: ", ")
            } else {
                s = "\(v)".replacingOccurrences(of: "\n", with: " ")
            }
            return s.isEmpty ? node.id : s
        }
        let c = first.str("code")
        if c.hasPrefix("zwei.kit.") { return String(c.dropFirst(9)) }
        return c.split(separator: "\n").first.map(String.init) ?? node.id
    }

    private static func design(_ tree: [String: Any]) -> String? {
        guard tree["kind"] is String, tree["children"] is [Any] else { return nil }
        let title = tree.dict("props").str("title")
        if !title.isEmpty { return title }
        func count(_ n: [String: Any]) -> Int {
            (n.dict("props").str("bind").isEmpty ? 0 : 1) + n.list("children").map(count).reduce(0, +)
        }
        let n = count(tree)
        return n == 1 ? "1 field" : "\(n) fields"
    }

    override func draw(_ dirtyRect: NSRect) {
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: UI.Radius.block, yRadius: UI.Radius.block)
        NSColor.controlBackgroundColor.setFill()
        card.fill()
        (hovered && !selected ? NSColor.tertiaryLabelColor : NSColor.separatorColor).setStroke()
        card.lineWidth = 1
        card.stroke()
        if selected || !state.isEmpty {
            let c: NSColor = state == "error" ? .systemRed : state == "run" ? .systemYellow : .controlAccentColor
            c.setStroke()
            let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.25, dy: 1.25), xRadius: UI.Radius.block - 0.5, yRadius: UI.Radius.block - 0.5)
            p.lineWidth = 2.5
            p.stroke()
        }
        if let artwork {
            Icons.draw(artwork, in: NSRect(x: 14, y: 14, width: 28, height: 28),
                       tint: artwork.isTemplate ? .labelColor : nil, alpha: 1)
        }
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        let w = bounds.width - 70
        NSAttributedString(string: kind?.title ?? node.kind, attributes: [.font: Theme.current.font(UI.Size.body, .semibold),
                                                                          .foregroundColor: NSColor.labelColor, .paragraphStyle: p])
            .draw(with: NSRect(x: 54, y: 11, width: w, height: 17), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        NSAttributedString(string: summary, attributes: [.font: Theme.current.font(UI.Size.caption), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p])
            .draw(with: NSRect(x: 54, y: 29, width: w, height: 15), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

private extension Entry {
    var toolboxID: String {
        args == nil ? kind : [kind, group, sub, title].joined(separator: "\u{1f}")
    }
}

private final class ToolboxTable: NSTableView {
    var context: ((Int) -> NSMenu?)?
    var choose: (() -> Bool)?
    var hover: ((Int) -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with e: NSEvent) { hover?(row(at: convert(e.locationInWindow, from: nil))) }
    override func mouseExited(with e: NSEvent) { BlockTip.shared.hide() }
    override func scrollWheel(with e: NSEvent) { BlockTip.shared.hide(); super.scrollWheel(with: e) }
    override func mouseDown(with e: NSEvent) { BlockTip.shared.hide(); super.mouseDown(with: e) }

    override func menu(for event: NSEvent) -> NSMenu? {
        context?(row(at: convert(event.locationInWindow, from: nil)))
    }

    override func keyDown(with event: NSEvent) {
        if Keys.chord(event) == "enter", choose?() == true { return }
        super.keyDown(with: event)
    }
}

final class Toolbox: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    weak var editor: FlowEditor?
    var entries: [Entry] = [] { didSet { filter() } }
    var groups: [String] = []
    private static let modeKey = "zwei.flows.toolbox.mode"
    private static let categoryKey = "zwei.flows.toolbox.category"
    private static let favoritesKey = "zwei.flows.toolbox.favorites"

    private enum Mode: String { case categories, list }
    private enum Category: Equatable {
        case all, favorites, group(String)

        init(_ saved: String) {
            if saved == "favorites" { self = .favorites }
            else if saved.hasPrefix("group:") { self = .group(String(saved.dropFirst(6))) }
            else { self = .all }
        }

        var value: String {
            switch self {
            case .all: return "all"
            case .favorites: return "favorites"
            case let .group(name): return "group:" + name
            }
        }

        var title: String {
            switch self {
            case .all: return "All Blocks"
            case .favorites: return "Favorites"
            case let .group(name): return name
            }
        }
    }

    private var mode = Mode(rawValue: UserDefaults.standard.string(forKey: Toolbox.modeKey) ?? "") ?? .categories
    private var category = Category(UserDefaults.standard.string(forKey: Toolbox.categoryKey) ?? "")
    private var categories: [Category] = []
    private var favorites = Set(UserDefaults.standard.stringArray(forKey: Toolbox.favoritesKey) ?? [])
    private var open: Set<String> = []
    private var pending: (CGPoint, (String, String)?, FWire?)?
    var removing = false {
        didSet {
            guard removing != oldValue else { return }
            content.layer?.backgroundColor = removing ? NSColor.systemRed.withAlphaComponent(0.4).cgColor : nil
            trash.isHidden = !removing
            scroll.isHidden = removing
            search.isHidden = removing
            options.isHidden = removing
            needsLayout = true
            if removing { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        }
    }
    private let content = NSView()
    private let search = NSSearchField()
    private let options = NSButton(image: UI.symbol("line.3.horizontal.decrease", "View Options") ?? NSImage(),
                                   target: nil, action: nil)
    private let table = ToolboxTable()
    private let scroll = NSScrollView()
    private let empty = NSTextField(labelWithString: "")
    private let trash = NSImageView(image: UI.symbol("trash", "Remove") ?? NSImage())
    private enum Row {
        case group(String)
        case sub(String, String, Int, String)
        case entry(Int, Bool)
    }
    private var rows: [Row] = []
    override init(frame: NSRect) {
        super.init(frame: frame)
        content.wantsLayer = true
        content.layer?.cornerRadius = UI.Radius.card
        content.layer?.cornerCurve = .continuous
        addSubview(content)
        search.placeholderString = "Search Blocks"
        search.controlSize = .large
        search.delegate = self
        options.bezelStyle = .accessoryBarAction
        options.isBordered = false
        options.symbolConfiguration = .init(pointSize: 14, weight: .regular)
        options.contentTintColor = .secondaryLabelColor
        options.target = self
        options.action = #selector(showOptions)
        options.toolTip = "View Options"
        options.setAccessibilityLabel("View Options")
        let col = NSTableColumn(identifier: .init("Workflow Blocks"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Workflow Blocks")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        table.target = self
        table.doubleAction = #selector(add)
        table.action = #selector(clicked)
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        table.choose = { [weak self] in self?.chooseBlock() ?? false }
        table.context = { [weak self] row in self?.contextMenu(for: row) }
        table.hover = { [weak self] row in self?.tip(row) }
        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        empty.lineBreakMode = .byTruncatingTail
        trash.symbolConfiguration = .init(pointSize: 32, weight: .medium)
        trash.contentTintColor = .white
        trash.isHidden = true
        for v in [search, options, scroll, empty, trash] as [NSView] { content.addSubview(v) }
        filter()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        content.frame = bounds
        let b = bounds
        search.frame = NSRect(x: 10, y: b.height - 38, width: max(0, b.width - 48), height: 28)
        options.frame = NSRect(x: b.width - 36, y: b.height - 38, width: 28, height: 28)
        let body = NSRect(x: 0, y: 0, width: b.width, height: max(0, b.height - 46))
        scroll.frame = body
        empty.frame = NSRect(x: scroll.frame.minX + 5, y: body.midY - 10, width: max(0, scroll.frame.width - 10), height: 20)
        empty.isHidden = removing || !rows.isEmpty
        trash.frame = NSRect(x: b.midX - 28, y: b.midY - 28, width: 56, height: 56)
    }

    func contains(window p: NSPoint) -> Bool {
        guard let sv = superview else { return false }
        return frame.contains(sv.convert(p, from: nil))
    }

    private var activeCategory: Category {
        categories.contains(category) ? category : .all
    }

    func isFavorite(_ entry: Entry) -> Bool { favorites.contains(entry.toolboxID) }

    private func toggleFavorite(_ entry: Entry) {
        if favorites.contains(entry.toolboxID) { favorites.remove(entry.toolboxID) }
        else { favorites.insert(entry.toolboxID) }
        UserDefaults.standard.set(favorites.sorted(), forKey: Self.favoritesKey)
        filter()
    }

    private func setCategory(_ category: Category) {
        self.category = category
        UserDefaults.standard.set(category.value, forKey: Self.categoryKey)
        filter()
    }

    private func filter() {
        let q = search.stringValue.lowercased().split(whereSeparator: \.isWhitespace)
        let previous = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil
        let selected = previous.flatMap { row -> String? in
            if case let .entry(i, _) = row, entries.indices.contains(i) { return entries[i].toolboxID }
            return nil
        }
        let available = entries.indices.filter {
            let kind = editor?.kinds[entries[$0].kind]
            return pending?.1 == nil || (kind?.trigger != true && kind?.passive != true)
        }
        let availableGroups = Set(available.map { entries[$0].group })
        categories = [.all, .favorites] + groups.filter { availableGroups.contains($0) }.map(Category.group)
        let shown = activeCategory
        let scoped = available.filter {
            switch shown {
            case .all: return true
            case .favorites: return isFavorite(entries[$0])
            case let .group(name): return entries[$0].group == name
            }
        }
        let flat = mode == .list || !q.isEmpty || shown == .favorites
        var out: [Row] = []
        if flat {
            if let first = q.first {
                let prefix = String(first)
                var groups = Array(repeating: [Row](), count: 8)
                for i in scoped where entries[i].matches(q) {
                    let entry = entries[i]
                    var rank = entry.disabled.isEmpty ? 0 : 4
                    if !entry.title.lowercased().hasPrefix(prefix) { rank += 2 }
                    if !entry.sub.isEmpty { rank += 1 }
                    if groups[rank].count < 300 { groups[rank].append(.entry(i, true)) }
                    if groups[0].count == 300 { break }
                }
                for group in groups where out.count < 300 { out.append(contentsOf: group.prefix(300 - out.count)) }
            } else {
                out = scoped.map { .entry($0, true) }
            }
        } else {
            for g in groups {
                let idx = scoped.filter { entries[$0].group == g }
                if idx.isEmpty { continue }
                if shown == .all { out.append(.group(g)) }
                for i in idx where entries[i].sub.isEmpty { out.append(.entry(i, false)) }
                var subs: [String] = []
                for i in idx where !entries[i].sub.isEmpty && !subs.contains(entries[i].sub) { subs.append(entries[i].sub) }
                for sub in subs {
                    let acts = idx.filter { entries[$0].sub == sub }
                    let key = [g, sub].joined(separator: "\u{1f}")
                    out.append(.sub(key, sub, acts.count, entries[acts[0]].disabled))
                    if open.contains(key) { out.append(contentsOf: acts.map { .entry($0, false) }) }
                }
            }
        }
        rows = out
        table.reloadData()
        if let selected, let row = rows.firstIndex(where: {
            if case let .entry(i, _) = $0 { return entries[i].toolboxID == selected }
            return false
        }) {
            table.selectRowIndexes([row], byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
        options.contentTintColor = shown == .all ? .secondaryLabelColor : .controlAccentColor
        search.placeholderString = shown == .all ? "Search Blocks" : "Search " + shown.title
        empty.stringValue = shown == .favorites && q.isEmpty ? "No Favorite Blocks" : "No Matching Blocks"
        needsLayout = true
    }

    private func optionItems() -> [[String: Any]] {
        let filter = categories.map { category in
            ["name": category.title, "checked": activeCategory == category] as [String: Any]
        }
        return [
            ["name": "Categories", "checked": mode == .categories],
            ["name": "List", "checked": mode == .list],
            ["separator": true],
            ["name": "Filter by Category", "icon": "symbol:line.3.horizontal.decrease.circle", "children": filter],
        ]
    }

    private func chooseOption(_ path: [Int]) {
        switch path.first {
        case 0, 1:
            mode = path.first == 0 ? .categories : .list
            UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey)
            filter()
        case 3:
            if path.count == 2, categories.indices.contains(path[1]) { setCategory(categories[path[1]]) }
        default: break
        }
    }

    @objc private func showOptions() {
        Menus.popUp(optionItems(), in: options, at: NSPoint(x: 0, y: 0)) { [weak self] in self?.chooseOption($0) }
    }

    private func contextMenu(for row: Int) -> NSMenu? {
        guard rows.indices.contains(row) else {
            return Menus.build(optionItems()) { [weak self] in self?.chooseOption($0) }
        }
        switch rows[row] {
        case let .group(group):
            return Menus.build([["name": "Show " + group, "icon": "symbol:line.3.horizontal.decrease.circle"]]) { [weak self] _ in
                self?.setCategory(.group(group))
            }
        case let .sub(key, name, _, _):
            let title = (open.contains(key) ? "Collapse " : "Expand ") + name
            return Menus.build([["name": title]]) { [weak self] _ in self?.toggle(key) }
        case let .entry(index, _):
            return contextMenu(for: entries[index])
        }
    }

    private func contextMenu(for entry: Entry) -> NSMenu? {
        let favorite = isFavorite(entry)
        return Menus.build([
            ["name": "Add Step", "icon": "symbol:plus", "disabled": entry.disabled],
            ["name": favorite ? "Remove from Favorites" : "Add to Favorites", "icon": favorite ? "symbol:star.slash" : "symbol:star"],
            ["name": "Copy Block Name", "icon": "symbol:doc.on.doc"],
        ]) { [weak self] path in
            guard let self else { return }
            switch path.first {
            case 0:
                if let live = self.entries.first(where: { $0.toolboxID == entry.toolboxID }) { self.place(live) }
            case 1: self.toggleFavorite(entry)
            case 2:
                NSPasteboard.copy(entry.title)
            default: break
            }
        }
    }

    func controlTextDidChange(_ obj: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(cancelOperation(_:)) {
            pending = nil
            search.stringValue = ""
            filter()
            editor?.window.makeFirstResponder(editor?.canvas)
            return true
        }
        if sel == #selector(moveDown(_:)) || sel == #selector(moveUp(_:)) {
            let down = sel == #selector(moveDown(_:))
            var r = table.selectedRow >= 0 ? table.selectedRow + (down ? 1 : -1) : (down ? 0 : rows.count - 1)
            while rows.indices.contains(r), !selectable(r) { r += down ? 1 : -1 }
            if rows.indices.contains(r) {
                table.selectRowIndexes([r], byExtendingSelection: false)
                table.scrollRowToVisible(r)
            }
            return true
        }
        guard sel == #selector(insertNewline(_:)) else { return false }
        let r = table.selectedRow >= 0 && selectable(table.selectedRow) ? table.selectedRow : rows.indices.first(where: selectable)
        if let r, case let .entry(i, _) = rows[r] { place(entries[i]) }
        return true
    }

    func cancelQuickAdd() {
        guard pending != nil else { return }
        pending = nil
        filter()
    }

    func quickAdd(at: CGPoint, from: (String, String)?, replacing old: FWire?) {
        window?.makeKey()
        pending = (at, from, old)
        search.stringValue = ""
        filter()
        window?.makeFirstResponder(search)
    }

    @objc private func add() {
        let r = table.clickedRow
        guard rows.indices.contains(r) else { return }
        switch rows[r] {
        case let .entry(i, _): place(entries[i])
        case .sub: break
        default: break
        }
    }

    @objc private func clicked() {
        let r = table.clickedRow
        guard rows.indices.contains(r), case let .sub(key, _, _, _) = rows[r] else { return }
        toggle(key)
    }

    private func toggle(_ sub: String) {
        if open.contains(sub) { open.remove(sub) } else { open.insert(sub) }
        filter()
    }

    private func place(_ e: Entry) {
        guard let editor else { return }
        guard e.disabled.isEmpty else {
            NSSound.beep()
            return
        }
        let c = editor.canvas
        let added: Bool
        if let (at, from, old) = pending {
            added = editor.add(e, at: at, from: from, replacing: old)
        } else {
            let w = c.toWorld(CGPoint(x: c.bounds.midX, y: c.bounds.midY))
            var from: (String, String)?
            if case let .node(id) = c.selected, let n = editor.graph.node(id), let port = editor.ports(n).first { from = (id, port) }
            let at = from.flatMap { editor.graph.node($0.0) }.map { CGPoint(x: $0.pos.x + 280, y: $0.pos.y) }
                ?? CGPoint(x: w.x - FlowCanvas.size.width / 2, y: w.y - FlowCanvas.size.height / 2)
            added = editor.add(e, at: at, from: from)
        }
        guard added else { return }
        pending = nil
        search.stringValue = ""
        filter()
    }

    private func tip(_ r: Int) {
        guard rows.indices.contains(r), case let .entry(i, _) = rows[r], let k = editor?.kinds[entries[i].kind], let w = window else {
            return BlockTip.shared.hide()
        }
        let e = entries[i]
        let row = table.convert(table.rect(ofRow: r), to: nil)
        BlockTip.shared.show(BlockInfo(k, title: e.title, icon: e.icon, group: e.sub.isEmpty ? e.group : e.sub),
                             beside: w.convertToScreen(row), from: table)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if window?.firstResponder === table || window?.firstResponder === search.currentEditor() { tip(table.selectedRow) }
    }

    private func selectable(_ r: Int) -> Bool {
        guard rows.indices.contains(r), case let .entry(i, _) = rows[r] else { return false }
        return entries[i].disabled.isEmpty
    }

    private func chooseBlock() -> Bool {
        let row = table.selectedRow
        guard selectable(row), case let .entry(i, _) = rows[row] else { return false }
        place(entries[i])
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .group = rows[row] { return true }
        return false
    }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .group = rows[row] { return 26 }
        return 28
    }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if selectable(row) { return true }
        if rows.indices.contains(row), case .sub = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let t = NSTextField(labelWithString: "")
        t.lineBreakMode = .byTruncatingTail
        t.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(t)
        var spec = ""
        var detail = ""
        var dim = false
        switch rows[row] {
        case let .group(g):
            t.stringValue = g
            t.font = .systemFont(ofSize: UI.Size.caption, weight: .semibold)
            t.textColor = .secondaryLabelColor
            NSLayoutConstraint.activate([
                t.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: UI.Space.s),
                t.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -UI.Space.xs),
            ])
            return cell
        case let .sub(key, name, count, reason):
            t.stringValue = name
            t.font = .systemFont(ofSize: UI.Size.body, weight: .medium)
            spec = open.contains(key) ? "chevron.down" : "chevron.right"
            detail = "\(count)"
            dim = !reason.isEmpty
            cell.toolTip = reason.isEmpty ? nil : reason
        case let .entry(i, searching):
            let e = entries[i]
            t.stringValue = e.title
            t.font = .systemFont(ofSize: UI.Size.body)
            spec = e.icon
            if isFavorite(e) { detail = "★" }
            else if searching { detail = e.sub.isEmpty ? e.group : e.sub }
            dim = !e.disabled.isEmpty
            cell.toolTip = e.disabled.isEmpty ? nil : e.disabled
        }
        if dim { t.textColor = .tertiaryLabelColor }
        let img = NSImageView()
        Icons.resolve(spec, size: 18, fallback: "puzzlepiece") { [weak img] image in
            img?.image = image
            img?.contentTintColor = image?.isTemplate == true ? .secondaryLabelColor : nil
        }
        img.alphaValue = dim ? 0.45 : 1
        img.imageScaling = .scaleProportionallyDown
        img.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(img)
        let d = NSTextField(labelWithString: detail)
        d.font = .systemFont(ofSize: UI.Size.caption)
        d.textColor = .secondaryLabelColor
        d.lineBreakMode = .byTruncatingTail
        d.translatesAutoresizingMaskIntoConstraints = false
        d.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.addSubview(d)
        NSLayoutConstraint.activate([
            img.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: UI.Space.s),
            img.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            img.widthAnchor.constraint(equalToConstant: 18),
            img.heightAnchor.constraint(equalToConstant: 18),
            t.leadingAnchor.constraint(equalTo: img.trailingAnchor, constant: UI.Space.s),
            t.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            d.leadingAnchor.constraint(greaterThanOrEqualTo: t.trailingAnchor, constant: 6),
            d.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -UI.Space.s),
            d.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard selectable(row), case let .entry(i, _) = rows[row] else { return nil }
        let item = NSPasteboardItem()
        item.setString("block:" + entries[i].toolboxID, forType: flowKind)
        return item
    }
}
