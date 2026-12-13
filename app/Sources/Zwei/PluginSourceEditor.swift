import AppKit

final class PluginSourceEditor: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate {
    private static var editors: [URL: PluginSourceEditor] = [:]
    static var keyEditor: PluginSourceEditor? { editors.values.first { $0.window.isKeyWindow } }

    private struct SourceError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    private final class Module {
        let url: URL
        let code = CodeView()
        let undo = UndoManager()
        let scroll = NSScrollView()
        var saved: Data
        let bom: Data
        var dirty = false

        init(_ url: URL, data: Data, types: URL?, editable: Bool) throws {
            self.url = url
            saved = data
            bom = data.starts(with: [0xef, 0xbb, 0xbf]) ? Data([0xef, 0xbb, 0xbf]) : Data()
            guard let source = String(data: data.dropFirst(bom.count), encoding: .utf8) else {
                throw SourceError("Convert this Lua module to UTF-8 in an external editor.")
            }
            code.luaTypes = types
            code.isEditable = editable
            code.setSource(source)
            code.setSelectedRange(NSRange(location: 0, length: 0))
            code.install(in: scroll)
        }

        var data: Data { bom + Data(code.string.utf8) }
        var matchesSaved: Bool { code.string.utf8.elementsEqual(saved.dropFirst(bom.count)) }
    }

    private let root: URL
    private let types: URL?
    private let readOnly: Bool
    private let window: NSWindow
    private let table = NSTableView()
    private let content = NSView()
    private let saveButton = NSButton(title: "Save and Reload", target: nil, action: nil)
    private var paths: [URL] = []
    private var modules: [URL: Module] = [:]
    private var current: Module?
    private var selecting = false

    var canSave: Bool { current?.dirty == true }

    static func open(path: String, root: String) {
        do {
            guard path.hasPrefix("/"), root.hasPrefix("/") else {
                throw SourceError("Choose an absolute Lua file path and package folder.")
            }
            let folder = URL(fileURLWithPath: root, isDirectory: true).standardizedFileURL
            let url = URL(fileURLWithPath: path).standardizedFileURL
            let resolved = folder.resolvingSymlinksInPath().standardizedFileURL
            guard try resolved.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw SourceError("Choose an existing package folder.")
            }
            var file = url
            if url.pathComponents.starts(with: folder.pathComponents) {
                let suffix = url.pathComponents.dropFirst(folder.pathComponents.count)
                file = suffix.reduce(resolved) { $0.appendingPathComponent($1) }
            }

            let paths = Core.dict("status").dict("paths")
            let editor = editors[resolved] ?? PluginSourceEditor(root: resolved, paths: paths)
            try editor.load(URL(fileURLWithPath: file.path, isDirectory: false))
            editors[resolved] = editor
            editor.refreshPaths()
            Windows.present(editor.window)
            editor.window.makeFirstResponder(editor.current?.code)
        } catch {
            alert("Couldn’t open Lua source", error.localizedDescription).runModal()
        }
    }

    private init(root: URL, paths: [String: Any]) {
        self.root = root
        let typesPath = paths.str("types")
        types = typesPath.isEmpty ? nil : URL(fileURLWithPath: typesPath, isDirectory: true)
        let source = URL(fileURLWithPath: paths.str("data"), isDirectory: true)
            .appendingPathComponent("source", isDirectory: true).resolvingSymlinksInPath()
        readOnly = !paths.str("data").isEmpty && root.pathComponents.starts(with: source.pathComponents)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 630),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 590, height: 360)
        window.toolbarStyle = .unified

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("module"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .sourceList
        table.rowHeight = 26
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Lua Modules")
        let sidebar = NSScrollView()
        sidebar.documentView = table
        sidebar.hasVerticalScroller = true
        sidebar.drawsBackground = false

        let split = NSSplitViewController()
        let list = NSSplitViewItem(sidebarWithViewController: NSViewController())
        list.viewController.view = sidebar
        list.minimumThickness = 190
        list.maximumThickness = 390
        let body = NSSplitViewItem(viewController: NSViewController())
        body.viewController.view = content
        body.minimumThickness = 360
        split.splitViewItems = [list, body]
        window.contentViewController = split
        window.setContentSize(NSSize(width: 900, height: 630))
        window.center()

        saveButton.target = self
        saveButton.action = #selector(saveFromToolbar)
        let bar = NSToolbar(identifier: "zwei.pluginSource")
        bar.delegate = self
        window.toolbar = bar
    }

    private func relative(_ url: URL) -> String {
        url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
    }

    private func validate(_ url: URL) throws {
        guard url.pathExtension == "lua", !relative(url).isEmpty,
              url.pathComponents.starts(with: root.pathComponents),
              url.resolvingSymlinksInPath().path == url.path else {
            throw SourceError("Choose a Lua module inside the package folder.")
        }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw SourceError("Choose a regular Lua file.")
        }
    }

    private func load(_ url: URL) throws {
        let module: Module
        if let old = modules[url], old.dirty {
            module = old
        } else {
            try validate(url)
            let data = try Data(contentsOf: url)
            if let old = modules[url], old.saved == data {
                module = old
            } else {
                let editable = !readOnly && FileManager.default.isWritableFile(atPath: url.path)
                module = try Module(url, data: data, types: types, editable: editable)
                modules[url] = module
                module.code.delegate = self
            }
        }
        guard module !== current else { return }
        current?.scroll.removeFromSuperview()
        current = module
        module.scroll.frame = content.bounds
        module.scroll.autoresizingMask = [.width, .height]
        content.addSubview(module.scroll)
        updateState()
    }

    private func refreshPaths() {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                   options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var found = Set(modules.values.filter(\.dirty).map(\.url))
        while let url = files?.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isSymbolicLink == true {
                files?.skipDescendants()
                continue
            }
            if values.isRegularFile == true, url.pathExtension == "lua" {
                found.insert(URL(fileURLWithPath: url.resolvingSymlinksInPath().path, isDirectory: false))
            }
        }
        if let current { found.insert(current.url) }
        paths = found.sorted {
            let a = relative($0), b = relative($1)
            if a == "init.lua" || b == "init.lua" { return a == "init.lua" && a != b }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
        selecting = true
        table.reloadData()
        selectCurrent()
        selecting = false
    }

    private func selectCurrent() {
        guard let url = current?.url, let row = paths.firstIndex(of: url) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { paths.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let url = paths[row]
        let name = relative(url)
        let dirty = modules[url]?.dirty == true
        let label = NSTextField(labelWithString: name + (dirty ? "  •" : ""))
        label.lineBreakMode = .byTruncatingHead
        label.toolTip = url.path
        label.setAccessibilityLabel(dirty ? "\(name), unsaved" : name)
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !selecting, paths.indices.contains(table.selectedRow) else { return }
        do {
            try load(paths[table.selectedRow])
        } catch {
            selectCurrent()
            Self.alert("Couldn’t open Lua source", error.localizedDescription).runModal()
        }
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        modules.values.first { $0.code === view }?.undo
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { current?.undo }

    func textDidChange(_ notification: Notification) {
        guard let current, notification.object as? CodeView === current.code else { return }
        let dirty = !current.matchesSaved
        if current.dirty != dirty {
            current.dirty = dirty
            updateState()
        }
    }

    private func updateState(changed: Module? = nil) {
        guard let current else { return }
        let mode = current.code.isEditable ? "" : " — Read Only"
        window.title = "\(relative(current.url)) — \(root.lastPathComponent)\(mode)"
        window.representedURL = current.url
        window.isDocumentEdited = modules.values.contains(where: \.dirty)
        saveButton.isEnabled = canSave
        if let row = paths.firstIndex(of: (changed ?? current).url) {
            table.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
        }
    }

    func save() {
        guard let current, current.dirty else { return }
        _ = Self.save([(self, current)])
    }

    @objc private func saveFromToolbar() { save() }

    private func write(_ module: Module) throws {
        let url = module.url
        try validate(url)
        guard module.code.isEditable, FileManager.default.isWritableFile(atPath: url.path) else {
            throw SourceError("Make the Lua module writable before saving.")
        }
        guard try Data(contentsOf: url) == module.saved else {
            throw SourceError("The file changed on disk. Copy your edits before reopening the module.")
        }
        let data = module.data
        try data.write(to: url, options: .atomic)
        module.saved = data
        module.dirty = false
        updateState(changed: module)
    }

    private static func save(_ pending: [(PluginSourceEditor, Module)]) -> Bool {
        var saved = false
        var success = true
        for (editor, module) in pending {
            do {
                try editor.write(module)
                saved = true
            } catch {
                alert("Couldn’t save \(editor.relative(module.url))", error.localizedDescription).runModal()
                success = false
                break
            }
        }
        if saved {
            do {
                try Core.checked("reload")
                let errors = Core.dict("status")["errors"] as? [String] ?? []
                if !errors.isEmpty {
                    let alert = alert("Saved Lua source", "Zwei reported these problems during reload.")
                    let text = NSTextView.scrollableTextView()
                    text.frame.size = NSSize(width: 440, height: 140)
                    if let view = text.documentView as? NSTextView {
                        view.isEditable = false
                        view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                        view.string = errors.joined(separator: "\n\n")
                    }
                    alert.accessoryView = text
                    alert.runModal()
                }
            } catch {
                alert("Saved Lua source", "Reload failed. \(error.localizedDescription)").runModal()
            }
        }
        return success
    }

    private static func alert(_ title: String, _ detail: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.alertStyle = .warning
        return alert
    }

    private static func confirmClosing(_ editors: [PluginSourceEditor]) -> Bool {
        let pending = editors.flatMap { editor in
            editor.paths.compactMap { path -> (PluginSourceEditor, Module)? in
                guard let module = editor.modules[path], module.dirty else { return nil }
                return (editor, module)
            }
        }
        guard !pending.isEmpty else { return true }
        let names = pending.map { "\($0.0.root.lastPathComponent)/\($0.0.relative($0.1.url))" }
        let alert = alert("Save changes to Lua modules?", names.joined(separator: "\n"))
        alert.addButton(withTitle: "Save All and Reload")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard Changes").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save(pending)
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    static func confirmQuit() -> Bool { confirmClosing(Array(editors.values)) }

    func windowShouldClose(_ sender: NSWindow) -> Bool { Self.confirmClosing([self]) }

    func windowWillClose(_ notification: Notification) { Self.editors.removeValue(forKey: root) }
}

extension PluginSourceEditor: NSToolbarDelegate {
    private static let saveItem = NSToolbarItem.Identifier("saveSource")

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.saveItem] }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.saveItem] }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard identifier == Self.saveItem else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = saveButton.title
        item.view = saveButton
        return item
    }
}
