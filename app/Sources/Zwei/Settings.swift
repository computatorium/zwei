import AppKit
import Combine
import SwiftUI

struct Opt: Identifiable {
    var id: String { key }
    let key: String
    let type: String
    let title: String
    var value: Any
    let def: Any
    let choices: [String]
    let choiceTitles: [String: String]
    let provider: String
    let min: Double?
    let max: Double?
    let step: Double?
    let unit: String
    let group: String
    let tab: String
    let subgroup: String
    let origin: String
    let source: String
    let line: Int
    let editable: Bool
    let managed: Bool
    let resettable: Bool
    let computed: Bool
    let swatches: [String: [String]]
    var locked: Bool { !editable }

    init(_ d: [String: Any]) {
        tab = d.str("tab")
        subgroup = d.str("subgroup")
        swatches = d["swatches"] as? [String: [String]] ?? [:]
        key = d.str("key")
        type = d.str("type")
        title = d.str("title")
        value = d["value"] ?? NSNull()
        def = d["default"] ?? NSNull()
        choices = d["choices"] as? [String] ?? []
        choiceTitles = d["choice_titles"] as? [String: String] ?? [:]
        provider = d.str("provider")
        min = (d["min"] as? NSNumber)?.doubleValue
        max = (d["max"] as? NSNumber)?.doubleValue
        step = (d["step"] as? NSNumber)?.doubleValue
        unit = d.str("unit")
        group = d.str("group")
        origin = d.str("origin")
        source = d.str("source")
        line = d.int("line")
        managed = d.bool("managed")
        resettable = d.bool("resettable")
        computed = d.bool("computed")
        editable = d.bool("editable", origin != "code")
    }
}

struct Page: Identifiable {
    let id: String
    let title: String
    let icon: String
    let group: String
    let options: [Opt]
    var line = 0

    var tabs: [String] {
        var out: [String] = []
        for o in options where !out.contains(o.tab) { out.append(o.tab) }
        return out
    }

    func tabTitle(_ tab: String) -> String? {
        let name = tab.isEmpty ? "General" : tab
        return tabs.count > 1 && name != title ? name : nil
    }

    func groupTitle(_ group: String, tab: String) -> String? {
        let name = group.isEmpty ? "General" : group
        return name != title && name != tabTitle(tab) ? name : nil
    }

    func subgroupTitle(_ subgroup: String, group: String, tab: String) -> String? {
        guard !subgroup.isEmpty, subgroup != title, subgroup != tabTitle(tab),
              subgroup != groupTitle(group, tab: tab) else { return nil }
        return subgroup
    }

    typealias Section = (group: String, subs: [(sub: String, opts: [Opt])])

    func sections(tab: String?, keep: (Opt) -> Bool = { _ in true }) -> [Section] {
        var out: [Section] = []
        for o in options where (tab == nil || o.tab == tab) && keep(o) {
            if out.last?.group != o.group || out.isEmpty { out.append((o.group, [])) }
            if out[out.count - 1].subs.last?.sub != o.subgroup || out[out.count - 1].subs.isEmpty {
                out[out.count - 1].subs.append((o.subgroup, []))
            }
            let s = out.count - 1, b = out[s].subs.count - 1
            out[s].subs[b].opts.append(o)
        }
        return out
    }
}

private enum SettingsAnchor {
    static func package(_ id: String) -> String { "package|" + id }
    static func section(_ id: String, _ name: String) -> String { "tab|" + id + "|" + name }
    static func group(_ key: String) -> String { "group|" + key }
    static func subgroup(_ key: String) -> String { "subgroup|" + key }
    static func option(_ key: String) -> String { "option|" + key }

    static func drawsOption(_ key: String) -> Bool {
        key != "appearance.opacity" && key != "appearance.search_icon_custom"
    }

    static func visibleOption(_ key: String) -> String {
        switch key {
        case "appearance.opacity": option("appearance.material")
        case "appearance.search_icon_custom": option("appearance.search_icon")
        default: option(key)
        }
    }
}

final class SettingsModel: ObservableObject {
    @Published var pages: [Page] = []
    @Published var tab = "launcher"
    @Published var focus: String?
    @Published private(set) var focusRequest = 0
    private(set) var focusGroup = false
    private(set) var focusPage: String?
    private(set) var scrollTarget: String?
    private var appliedScrollRequest = 0
    var positions: [String: String] = [:]
    var offsets: [String: CGFloat] = [:]
    var navigationChanged: (() -> Void)?
    var textDrafts: [String: String] = [:]
    var mapDrafts: [String: MapTable.Draft] = [:]
    private var sources: (loaded: Date, values: [SourceChoice])?
    @Published private(set) var outlineSelection: String?
    @Published var showsOutline = true
    @Published var expandedOutline = Set<String>()
    @Published var packages: [[String: Any]] = [] { didSet { families = Self.group(packages) } }
    private(set) var families: [(name: String, packages: [[String: Any]])] = []
    @Published var search = "" {
        didSet { terms = search.lowercased().split(whereSeparator: \.isWhitespace).map(String.init) }
    }
    private var terms: [String] = []
    private var searchIndex: [String: String] = [:]
    @Published var searchRequest = 0
    @Published var writeError: String?
    @Published var showsCode = false
    private(set) var source: InitSource?
    @Published private(set) var aliasConflicts: [AliasConflict] = []
    @Published private(set) var aliasRevision = 0
    private(set) var failedOption: Opt?
    @Published private var rejected: [String: Int] = [:]
    private var queuedOptions = Set<String>()
    private var confirmedValues: [String: Any] = [:]
    private var checkedAliases: Int?
    private var pendingMaps: [String: (work: DispatchWorkItem, save: () -> Bool)] = [:]

    func cancelMap(_ key: String) {
        pendingMaps.removeValue(forKey: key)?.work.cancel()
    }

    func queueMap(_ key: String, base: [String: String], value: [String: String]) {
        cancelMap(key)
        let work = DispatchWorkItem { [weak self] in _ = self?.flushMap(key) }
        pendingMaps[key] = (work, { [weak self] in
            guard let self else { return false }
            let current = (Core.option(key) as? [String: Any])?.mapValues { "\($0)" }
            if current == value { return true }
            guard current == base else {
                self.reject(key, "This table changed while you were editing. Review the latest values before trying again.")
                return false
            }
            return self.set(key, value)
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    @discardableResult
    func flushMap(_ key: String) -> Bool {
        guard let pending = pendingMaps.removeValue(forKey: key) else { return true }
        pending.work.cancel()
        return pending.save()
    }

    func flushMaps() -> Bool { Array(pendingMaps.keys).allSatisfy(flushMap) }

    var tabs: [Page] { pages.filter { $0.group == "Zwei" && $0.id != "packages" && !$0.options.isEmpty } }
    static let familyOrder = ["Search", "System", "Time & Tasks", "App Integrations", "Develop & Automate"]

    private static func group(_ packages: [[String: Any]]) -> [(name: String, packages: [[String: Any]])] {
        let groups = Dictionary(grouping: packages) { $0.str("group").nilIfEmpty ?? "Installed" }
        let names = familyOrder.filter { groups[$0] != nil }
            + groups.keys.filter { !familyOrder.contains($0) && $0 != "Installed" }.sorted()
            + (groups["Installed"] == nil ? [] : ["Installed"])
        return names.map { name in
            (name, groups[name, default: []].sorted { a, b in
                let x = (a["order"] as? NSNumber)?.doubleValue ?? .infinity
                let y = (b["order"] as? NSNumber)?.doubleValue ?? .infinity
                return x != y ? x < y : a.str("title").localizedStandardCompare(b.str("title")) == .orderedAscending
            })
        }
    }

    func page(_ id: String) -> Page? { pages.first { $0.id == id } }
    func packagePage(_ id: String) -> Page? { pages.first { $0.id == id && $0.group != "Zwei" } }
    func option(_ key: String) -> Opt? { pages.lazy.flatMap(\.options).first { $0.key == key } }
    func optionValue(_ key: String) -> Any? { confirmedValues[key] ?? option(key)?.value }
    func rowID(_ key: String) -> String { "\(key)|\(rejected[key, default: 0])" }

    func refreshAliasConflicts(allSources: Bool = false) {
        guard allSources || checkedAliases != aliasRevision else { return }
        checkedAliases = aliasRevision
        let rows = Core.call("alias.conflicts", ["cached_only": !allSources]) as? [[String: Any]] ?? []
        let conflicts = rows.compactMap(AliasConflict.init)
        if aliasConflicts != conflicts { aliasConflicts = conflicts }
    }

    func open(_ id: String, package: Bool = false, sub: String? = nil, focus key: String? = nil, group: Bool = false, subgroup: Bool = false) {
        let primary = !package && tabs.contains { $0.id == id }
        let owner = primary ? id : "packages"
        let namedPackage = !primary && (package || id != "packages")
        let section = package ? packagePage(id) : page(id)
        if !primary, !expandedOutline.contains("packages") { expandedOutline.insert("packages") }
        focusGroup = group || subgroup
        focusPage = owner
        var selection = namedPackage ? SettingsAnchor.package(id) : nil
        var target: String?
        if (primary || namedPackage), let section {
            let branch = primary ? "page|" + id : SettingsAnchor.package(id)
            let option = key.flatMap { key in section.options.first { $0.key == key } }
            if (primary && tab != id && section.tabs.count > 1) || sub != nil || key != nil {
                expandedOutline.insert(branch)
            }
            if let targetTab = option?.tab ?? sub {
                if section.tabTitle(targetTab) != nil {
                    let anchor = SettingsAnchor.section(id, targetTab)
                    selection = anchor
                    if key != nil { expandedOutline.insert(anchor) }
                }
                if let key, let containing = section.sections(tab: targetTab).first(where: { $0.subs.contains { $0.opts.contains { $0.key == key } } }),
                   let first = containing.subs.first?.opts.first {
                    if section.groupTitle(containing.group, tab: targetTab) != nil {
                        selection = SettingsAnchor.group(first.key)
                        if !group { expandedOutline.insert("group:" + first.key) }
                    }
                    if !group, let child = containing.subs.first(where: { $0.opts.contains { $0.key == key } }),
                       section.subgroupTitle(child.sub, group: containing.group, tab: targetTab) != nil,
                       let first = child.opts.first(where: { SettingsAnchor.drawsOption($0.key) }) {
                        let anchor = SettingsAnchor.subgroup(first.key)
                        selection = anchor
                        if !subgroup { expandedOutline.insert(anchor) }
                    }
                    if focusGroup { target = selection ?? SettingsAnchor.visibleOption(first.key) }
                }
                if key == nil, selection == nil, let first = section.options.first(where: { $0.tab == targetTab }) {
                    target = SettingsAnchor.visibleOption(first.key)
                }
            }
        }
        if let key, !focusGroup {
            selection = SettingsAnchor.option(key)
            target = SettingsAnchor.visibleOption(key)
        }
        scrollTarget = target ?? selection
        if focus != key { focus = key }
        if outlineSelection != selection { outlineSelection = selection }
        if tab != owner { tab = owner }
        if showsCode { source?.reveal(codeLine()) }
        if let scrollTarget {
            positions[owner] = scrollTarget
            focusRequest += 1
        }
        navigationChanged?()
    }

    func codeLine() -> Int {
        let parts = (outlineSelection ?? "").split(separator: "|", maxSplits: 1).map(String.init)
        var line = 0
        if parts.count == 2 {
            switch parts[0] {
            case "option", "group", "subgroup":
                if let o = option(parts[1]), source?.owns(o.source) != false { line = o.line }
            case "package": line = packagePage(parts[1])?.line ?? 0
            case "tab": line = page(parts[1].components(separatedBy: "|")[0])?.line ?? 0
            default: break
            }
        }
        return line > 0 ? line : (tab == "packages" ? 0 : page(tab)?.line ?? 0)
    }

    func toggleCode() {
        if showsCode {
            guard source?.save() != false else { return }
            showsCode = false
        } else {
            guard flushMaps() else { return }
            let s = source ?? InitSource()
            source = s
            s.load()
            if !search.isEmpty { search = "" }
            showsCode = true
            s.reveal(codeLine())
        }
    }

    func pendingScroll(in category: String) -> String? {
        focusPage == category && appliedScrollRequest != focusRequest ? scrollTarget : nil
    }

    func didScroll(_ request: Int, to target: String, in category: String) {
        guard focusRequest == request else { return }
        appliedScrollRequest = request
        positions[category] = target
    }

    func toggleOutline(_ key: String) {
        if expandedOutline.contains(key) { expandedOutline.remove(key) }
        else { expandedOutline.insert(key) }
    }

    func sourceChoices() -> [SourceChoice] {
        if let sources, Date().timeIntervalSince(sources.loaded) < 1 { return sources.values }
        let values = SourceChoice.load()
        sources = (Date(), values)
        return values
    }

    func reload() {
        source?.refresh()
        sources = nil
        Commands.invalidate()
        OpenIn.cached = nil
        Looks.invalidate()
        Trace.span("Settings schema") { reloadOptions() }
        packages = Trace.span("Settings packages") {
            (Core.call("packages") as? [[String: Any]] ?? []).filter { $0.str("name") != "user" && $0.str("name") != "zwei" }
        }
    }

    private func reloadOptions() {
        let schema = Core.dict("config.schema")
        guard schema["pages"] != nil else { return }
        let rows = schema.list("pages")
        if let appearance = rows.first(where: { $0.str("id") == "appearance" }),
           let theme = appearance.list("options").first(where: { $0.str("key") == "appearance.theme" }) {
            Looks.load(theme)
        }
        pages = rows.map { p in
            Page(id: p.str("id"), title: p.str("title"), icon: p.str("icon"), group: p.str("group"),
                 options: p.list("options").map(Opt.init).filter { $0.key != "packages.disabled" }, line: p.int("line"))
        }
        searchIndex.removeAll(keepingCapacity: true)
        for page in pages {
            for option in page.options {
                var words = [page.title, option.title, option.key, option.group, option.subgroup, option.tab]
                words += option.choices + option.choiceTitles.values
                if option.type == "hotkey" || option.key == "launcher.shortcuts" { words.append("keyboard shortcut shortcuts hotkeys") }
                if option.key == "windows.switcher.enabled" { words.append("permissions accessibility privacy window access screen recording cmd tab") }
                if option.key == "windows.switcher.layout" { words.append("permissions screen recording previews") }
                if option.key == "launcher.history" { words.append("recent queries clear forget privacy") }
                if option.key == "launcher.searches" { words.append("bookmarks saved queries") }
                if option.key == "launcher.favorites" { words.append("favourites pins pin starred") }
                if option.key == "appearance.motion_style" { words.append("reduce movement transitions fade only") }
                if option.key == "appearance.shortcut_style" { words.append("keyboard keycaps symbols") }
                if option.key == "launcher.login" { words.append("start launch automatically startup") }
                if option.key == "launcher.editor" { words.append("backup config folder init.lua") }
                if option.key == "appearance.theme" { words += option.choices.map(Looks.title) }
                searchIndex[option.key] = words.joined(separator: " ").lowercased()
            }
        }
        aliasRevision += 1
    }

    @discardableResult
    func set(_ key: String, _ value: Any) -> Bool {
        if key == "appearance.search_icon_custom", let text = value as? String {
            guard Looks.validIcon(text) else {
                reject(key, "Enter an SF Symbol name or choose a valid image.")
                return false
            }
            return commit("config.set", key, ["key": key, "value": text.trimmingCharacters(in: .whitespacesAndNewlines)])
        }
        return commit("config.set", key, ["key": key, "value": value])
    }

    func reset(_ key: String) {
        cancelMap(key)
        _ = commit("config.unset", key, ["key": key])
    }

    func reset(_ keys: [String]) {
        do {
            try Core.checked("config.reset_managed", ["keys": keys])
            reloadOptions()
        } catch {
            failedOption = nil
            writeError = error.localizedDescription
        }
    }

    private func commit(_ method: String, _ key: String, _ args: [String: Any]) -> Bool {
        do {
            let saved = try Core.checked(method, args) as? [String: Any]
            guard saved?.str("key") == key else {
                reject(key, "Zwei could not confirm that this setting was saved.")
                return false
            }
            confirmedValues[key] = saved?["value"]
            scheduleUpdate(key)
            return true
        } catch {
            reject(key, error.localizedDescription)
            return false
        }
    }

    func scheduleUpdate(_ key: String) {
        let needsFlush = queuedOptions.isEmpty
        queuedOptions.insert(key)
        guard needsFlush else { return }
        DispatchQueue.main.async {
            let keys = self.queuedOptions
            self.queuedOptions.removeAll()
            if keys.contains("appearance.theme") {
                self.reloadOptions()
            } else {
                for key in keys { self.update(key) }
            }
            for key in keys { self.confirmedValues[key] = nil }
        }
    }

    func setPackage(_ name: String, enabled: Bool) {
        do {
            _ = try Core.checked(enabled ? "packages.enable" : "packages.disable", ["name": name])
            if let i = packages.firstIndex(where: { ($0.str("install_name").nilIfEmpty ?? $0.str("name")) == name }) {
                packages[i]["enabled"] = enabled
            }
        } catch {
            failedOption = nil
            writeError = error.localizedDescription
        }
    }

    func reject(_ key: String, _ message: String) {
        DispatchQueue.main.async {
            self.update(key)
            self.rejected[key, default: 0] += 1
            self.failedOption = self.option(key)
            self.writeError = message
        }
    }

    func update(_ key: String) {
        if key == "appearance.theme" {
            reloadOptions()
            return
        }
        let d = Core.dict("config.get", ["key": key])
        guard d.str("key") == key else { return }
        if key == "launcher.aliases" { aliasRevision += 1 }
        if key == "search.disabled" || key == "search.hidden" { aliasRevision += 1 }
        for (pi, p) in pages.enumerated() {
            if let oi = p.options.firstIndex(where: { $0.key == key }) {
                var opts = p.options
                opts[oi] = Opt(d)
                pages[pi] = Page(id: p.id, title: p.title, icon: p.icon, group: p.group, options: opts, line: p.line)
            }
        }
    }

    func matches(_ o: Opt) -> Bool {
        guard let text = searchIndex[o.key] else { return false }
        return terms.allSatisfy { text.contains($0) }
    }
}

struct AliasConflict: Identifiable, Equatable {
    let id: String
    let owners: [String]

    init?(_ row: [String: Any]) {
        id = row.str("alias")
        owners = row["owners"] as? [String] ?? []
        guard !id.isEmpty, owners.count > 1 else { return nil }
    }
}

private final class SettingsHostingController: NSHostingController<SettingsView> {
    override func viewDidLayout() {
        super.viewDidLayout()
        clipScrollViews(in: view)
    }

    private func clipScrollViews(in view: NSView) {
        if let scroll = view as? NSScrollView {
            if !scroll.clipsToBounds { scroll.clipsToBounds = true }
            if !scroll.contentView.clipsToBounds { scroll.contentView.clipsToBounds = true }
            return
        }
        for child in view.subviews { clipScrollViews(in: child) }
    }
}

final class Settings: NSObject, NSWindowDelegate {
    static let shared = Settings()
    let model = SettingsModel()
    private var window: NSWindow?
    private var pending = false
    private var watch: AnyCancellable?

    static func openConfig(_ option: Opt? = nil, line: Int = 0) {
        let path = option.map(\.source).flatMap { $0.isEmpty ? nil : $0 }
        let target = path.map { Lua.literal($0) } ?? "zwei.paths.init"
        let line = option?.line ?? line
        Core.call("eval", ["code": "zwei.edit(\(target), \(max(line, 1)))"])
    }

    func show(page: String?, focus: String? = nil) {
        if window?.isVisible != true { model.reload() }
        if page != nil || focus != nil { clearSearch() }
        if let page { model.open(page, focus: focus) } else if !model.tabs.contains(where: { $0.id == model.tab }) && model.tab != "packages" {
            model.tab = model.tabs.first?.id ?? "packages"
        }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 620),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.toolbarStyle = .unified
            w.isReleasedWhenClosed = false
            w.contentViewController = SettingsHostingController(rootView: SettingsView(model: model))
            w.minSize = NSSize(width: 680, height: 460)
            w.setContentSize(NSSize(width: 820, height: 620))
            w.center()
            w.setFrameAutosaveName("zwei.settings")
            w.delegate = self
            window = w
            model.navigationChanged = { [weak self] in
                guard let self else { return }
                self.updateTitle(self.model.tab, query: self.model.search)
            }
            watch = model.$search.removeDuplicates().sink { [weak self] query in
                DispatchQueue.main.async {
                    guard let self, self.model.search == query else { return }
                    self.updateTitle(self.model.tab, query: query)
                }
            }
        }
        updateTitle(model.tab, query: model.search)
        if let window { Windows.present(window, dismissLauncher: !Launcher.shared.staysOpenForSettings) }
    }

    private func updateTitle(_ id: String, query: String) {
        let title = id == "packages" ? "Packages" : model.page(id)?.title ?? "Settings"
        let shown = query.trimmingCharacters(in: .whitespaces).isEmpty ? title : "Search"
        if window?.title != shown { window?.title = shown }
    }

    func clearSearch() {
        if !model.search.isEmpty { model.search = "" }
    }

    func changed(_ key: String) {
        guard window?.isVisible == true else { return }
        if key.isEmpty || key == "packages.disabled" { scheduleReload() } else { model.scheduleUpdate(key) }
    }

    func scheduleReload() {
        guard window?.isVisible == true, !pending else { return }
        pending = true
        DispatchQueue.main.async {
            self.pending = false
            self.model.reload()
            self.updateTitle(self.model.tab, query: self.model.search)
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if let window { Launcher.shared.yieldToSettings(window) }
    }

    func confirmQuit() -> Bool {
        if window?.isKeyWindow == true { window?.makeFirstResponder(nil) }
        guard !model.flushMaps() || model.source?.save() == false else { return true }
        clearSearch()
        show(page: nil)
        return false
    }

    var sourceIsKey: Bool { window?.isKeyWindow == true && model.showsCode }
    var isKey: Bool { window?.isKeyWindow == true }

    func markSourceEdited(_ edited: Bool) { window?.isDocumentEdited = edited }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.makeFirstResponder(nil)
        guard !model.flushMaps() || model.source?.save() == false else { return true }
        clearSearch()
        return false
    }

    func windowWillClose(_ notification: Notification) {
        Launcher.shared.restoreWindowLevel()
    }
}

final class InitSource: ObservableObject {
    let code = CodeView()
    let scroll = NSScrollView()
    @Published private(set) var dirty = false
    @Published private(set) var errors: [String] = []
    @Published var failure: String?
    private(set) var path = ""
    private var saved: Data?
    private var savedText = ""
    private var savedTarget: URL?
    private var bom = Data()
    private var line = 0

    init() {
        let types = Config.paths.str("types")
        code.luaTypes = types.isEmpty ? nil : URL(fileURLWithPath: types, isDirectory: true)
        code.install(in: scroll)
        scroll.drawsBackground = false
        code.onSave = { [weak self] in self?.save() }
        NotificationCenter.default.addObserver(forName: NSText.didChangeNotification, object: code, queue: .main) { [weak self] _ in
            guard let self else { return }
            let d = !self.code.string.utf16.elementsEqual(self.savedText.utf16)
            if d != self.dirty { self.setDirty(d) }
        }
    }

    private func setDirty(_ value: Bool) {
        dirty = value
        Settings.shared.markSourceEdited(value)
    }

    /// The file written: init.lua, or what a symlinked init.lua points at.
    private var target: URL { URL(fileURLWithPath: path).resolvingSymlinksInPath() }

    func owns(_ file: String) -> Bool {
        file.isEmpty || file == path || URL(fileURLWithPath: file).resolvingSymlinksInPath() == target
    }

    func load(discarding: Bool = false) {
        guard !dirty || discarding else { return refreshErrors() }
        let name = Config.paths.str("init")
        if !dirty { path = name }
        do {
            guard !name.isEmpty else { throw CocoaError(.fileNoSuchFile) }
            let url = URL(fileURLWithPath: name).resolvingSymlinksInPath()
            let data = try read(url)
            let bytes = data ?? Data()
            let prefix = bytes.starts(with: [0xef, 0xbb, 0xbf]) ? Data([0xef, 0xbb, 0xbf]) : Data()
            guard let text = String(data: bytes.dropFirst(prefix.count), encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            path = name
            saved = data
            savedText = text
            savedTarget = url
            bom = prefix
            code.setSource(text)
            code.isEditable = true
            setDirty(false)
            failure = nil
        } catch {
            if !dirty {
                savedTarget = nil
                code.isEditable = false
            }
            failure = "Couldn’t read init.lua. \(error.localizedDescription)"
        }
        refreshErrors()
    }

    private func read(_ url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil { throw error }
            return nil
        }
    }

    /// After a reload: pick up the file unless there are unsaved edits.
    func refresh() {
        load()
    }

    func revert() {
        load(discarding: true)
    }

    private func refreshErrors() {
        let name = (path as NSString).lastPathComponent
        let e = (Core.dict("status")["errors"] as? [String] ?? []).filter {
            $0.hasPrefix(name + ":") || (!path.isEmpty && ($0.contains(path) || $0.contains(target.path)))
        }
        if e != errors { errors = e }
    }

    func reveal(_ n: Int) {
        line = n
        DispatchQueue.main.async { [weak self] in
            guard let self, self.line > 0, self.scroll.window != nil else { return }
            self.code.reveal(line: self.line)
        }
    }

    func revealPending() { reveal(line) }

    func line(of error: String) -> Int? {
        for p in [path, target.path, (path as NSString).lastPathComponent] where !p.isEmpty {
            guard let r = error.range(of: p + ":") else { continue }
            let n = error[r.upperBound...].prefix { $0.isNumber }
            if let i = Int(n) { return i }
        }
        return nil
    }

    @discardableResult
    func save() -> Bool {
        guard dirty else { return true }
        let url = target
        do {
            guard url == savedTarget else {
                throw NSError(domain: "zwei", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    "The init.lua link changed. Copy your edits, choose Revert, then paste them back."])
            }
            let text = code.string
            let data = bom + Data(text.utf8)
            var args: [String: Any] = ["target": url.path, "text": String(decoding: data, as: UTF8.self)]
            if let saved { args["expected"] = String(decoding: saved, as: UTF8.self) }
            try Core.checked("config.source", args)
            saved = data
            savedText = text
            setDirty(false)
            failure = nil
        } catch {
            failure = error.localizedDescription
            return false
        }
        refreshErrors()
        return errors.isEmpty
    }
}

private struct InitCodeEditor: View {
    @ObservedObject var source: InitSource

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("init.lua", systemImage: "doc.text").font(.headline)
                    .help(source.path)
                Spacer()
                Button("Save and Reload") { source.save() }.disabled(!source.dirty)
            }
            .padding(.horizontal, UI.Space.m)
            .padding(.vertical, UI.Space.s)
            Divider()
            ForEach(Array(source.errors.enumerated()), id: \.offset) { _, e in
                bar(e, systemImage: "exclamationmark.triangle.fill", line: source.line(of: e))
            }
            if let f = source.failure { bar(f, systemImage: "xmark.octagon.fill", line: nil, dismiss: true) }
            EditorHost(source: source)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { source.revealPending() }
    }

    private func bar(_ text: String, systemImage: String, line: Int?, dismiss: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: UI.Space.s) {
            Image(systemName: systemImage).foregroundStyle(.orange)
            Text(text).font(.callout).textSelection(.enabled).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
            if let line { Button("Line \(line)") { source.reveal(line) }.buttonStyle(.link).font(.callout) }
            if dismiss {
                Button("Revert") { source.revert() }.buttonStyle(.link).font(.callout).disabled(!source.dirty)
                Button { source.failure = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, UI.Space.m).padding(.vertical, UI.Space.s)
        .background(Color.orange.opacity(0.12))
        .overlay(alignment: .bottom) { Divider() }
    }

    private struct EditorHost: NSViewRepresentable {
        let source: InitSource

        func makeNSView(context: Context) -> NSView {
            let box = NSView()
            source.scroll.removeFromSuperview()
            source.scroll.frame = box.bounds
            source.scroll.autoresizingMask = [.width, .height]
            box.addSubview(source.scroll)
            return box
        }

        func updateNSView(_ box: NSView, context: Context) {}
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @FocusState private var searching: Bool

    var body: some View {
        NavigationSplitView(columnVisibility: Binding(get: { model.showsOutline ? .all : .detailOnly },
                                                      set: { model.showsOutline = $0 != .detailOnly })) {
            SettingsSidebar(model: model)
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(min: 190, ideal: 224, max: 280)
                .clipped()
        } detail: {
            Group {
                if !model.search.trimmingCharacters(in: .whitespaces).isEmpty {
                    SearchResults(model: model)
                } else if model.showsCode, let source = model.source {
                    InitCodeEditor(source: source)
                } else if model.tab == "packages" {
                    PackagesView(model: model)
                } else {
                    PageView(model: model, id: model.tab)
                        .id(model.tab)
                }
            }
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button("Toggle Sidebar", systemImage: "sidebar.leading") { withAnimation { model.showsOutline.toggle() } }
                        .help(model.showsOutline ? "Hide Sidebar" : "Show Sidebar")
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if model.showsCode {
                        Button("Open in Editor", systemImage: "arrow.up.forward.app") {
                            guard model.source?.save() != false else { return }
                            Settings.openConfig(nil, line: model.codeLine())
                        }
                        .help("Open init.lua in Your Editor")
                    }
                    Button(model.showsCode ? "Show Settings" : "Edit init.lua",
                           systemImage: model.showsCode ? "slider.horizontal.3" : "curlybraces") { model.toggleCode() }
                        .help(model.showsCode ? "Show Settings (saves init.lua)" : "Edit init.lua")
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .searchable(text: Binding(get: { model.search }, set: { text in
            if model.showsCode, !text.isEmpty {
                model.toggleCode()
                guard !model.showsCode else { searching = false; return }
            }
            model.search = text
        }), placement: .toolbar, prompt: "Search Settings")
        .searchFocused($searching)
        .onChange(of: model.searchRequest) { searching = true }
        .frame(minWidth: 680, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity, alignment: .topLeading)
        .alert("Couldn’t Save Setting", isPresented: Binding(get: { model.writeError != nil }, set: { if !$0 { model.writeError = nil } })) {
            Button(model.failedOption?.source.isEmpty == false ? "Open Source" : "Open init.lua") {
                Settings.openConfig(model.failedOption)
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.writeError ?? "")
        }
    }

}

struct PageView: View {
    @ObservedObject var model: SettingsModel
    let id: String

    var body: some View {
        let page = model.page(id) ?? Page(id: id, title: "", icon: "", group: "", options: [])
        Group {
            if page.options.isEmpty {
                Label("No Options", systemImage: "slider.horizontal.3")
                    .foregroundStyle(.secondary)
                    .padding(.top, UI.Space.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .settingsColumn()
            } else {
                CategoryForm(model: model, id: id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { Trace.log("Settings page \(id) appeared") }
    }
}

private struct CategoryForm: View {
    @ObservedObject var model: SettingsModel
    let id: String
    @State private var position: ScrollPosition
    @State private var titlebarInset: CGFloat = 0
    @State private var measuring: String?
    @State private var targetFrame: CGRect?
    @State private var visibleRows: [String] = []

    init(model: SettingsModel, id: String) {
        self.model = model
        self.id = id
        var initial = ScrollPosition(idType: String.self)
        if model.pendingScroll(in: id) == nil, let saved = model.positions[id] {
            initial.scrollTo(id: saved, anchor: Self.anchor(saved))
        } else if let offset = model.offsets[id] {
            initial.scrollTo(y: offset)
        }
        _position = State(initialValue: initial)
    }

    private struct Row: Identifiable {
        enum Content {
            case preview, emptyPackages, family(String), package([String: Any]), tab(String), group(String), subgroup(String), option(Opt)
        }
        let id: String
        let content: Content
        var top = false
        var bottom = false
    }

    private func rows() -> [Row] {
        var rows: [Row] = []
        if id == "packages" {
            if model.packages.isEmpty {
                return [Row(id: "empty-packages", content: .emptyPackages)]
            }
            let pages = Dictionary(model.pages.filter { $0.group != "Zwei" }.map { ($0.id, $0) },
                                   uniquingKeysWith: { first, _ in first })
            for family in model.families {
                rows.append(Row(id: "family|" + family.name, content: .family(family.name)))
                for package in family.packages {
                    let name = package.str("name")
                    rows.append(Row(id: SettingsAnchor.package(name), content: .package(package)))
                    if let page = pages[name] { appendPage(page, to: &rows) }
                }
            }
        } else if let page = model.page(id) {
            if id == "appearance" { rows.append(Row(id: "preview", content: .preview)) }
            appendPage(page, to: &rows)
        }
        return rows
    }

    private func appendPage(_ page: Page, to rows: inout [Row]) {
        for tab in page.tabs {
            if let title = page.tabTitle(tab) {
                rows.append(Row(id: SettingsAnchor.section(page.id, tab), content: .tab(title)))
            }
            for group in page.sections(tab: tab) {
                guard let first = group.subs.first?.opts.first else { continue }
                if let title = page.groupTitle(group.group, tab: tab) {
                    rows.append(Row(id: SettingsAnchor.group(first.key), content: .group(title)))
                }
                let start = rows.count
                for sub in group.subs {
                    let options = sub.opts.filter { SettingsAnchor.drawsOption($0.key) }
                    if let title = page.subgroupTitle(sub.sub, group: group.group, tab: tab), let key = options.first?.key {
                        rows.append(Row(id: SettingsAnchor.subgroup(key), content: .subgroup(title)))
                    }
                    for option in options {
                        rows.append(Row(id: SettingsAnchor.option(option.key), content: .option(option)))
                    }
                }
                if rows.count > start {
                    rows[start].top = true
                    rows[rows.count - 1].bottom = true
                }
            }
        }
    }

    var body: some View {
        let content = rows()
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(content) { row in
                        VStack(alignment: .leading, spacing: 0) { item(row) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .onGeometryChange(for: CGRect?.self) { geometry in
                                measuring == row.id ? geometry.frame(in: .named("settings-detail")) : nil
                            } action: { frame in
                                if measuring == row.id { targetFrame = frame }
                            }
                            .id(row.id)
                    }
                }
                .scrollTargetLayout()
                .padding(.vertical, UI.Space.l)
                .settingsColumn()
            }
            .scrollEdgeEffectStyle(.hard, for: .top)
            .scrollClipDisabled(false)
            .clipped()
            .coordinateSpace(name: "settings-detail")
            .background {
                TitlebarInset(inset: $titlebarInset).allowsHitTesting(false).accessibilityHidden(true)
            }
            .scrollPosition($position, anchor: .top)
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.05) { visibleRows = $0 }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                model.offsets[id] = max(0, offset)
                if measuring == nil, position.isPositionedByUser {
                    model.positions[id] = position.viewID(type: String.self)
                }
            }
            .task(id: model.focusRequest) {
                guard let target = model.pendingScroll(in: id), let index = content.firstIndex(where: { $0.id == target }) else { return }
                let indices = Dictionary(content.enumerated().map { ($0.element.id, $0.offset) },
                                         uniquingKeysWith: { first, _ in first })
                let request = model.focusRequest
                targetFrame = nil
                measuring = target
                defer {
                    if model.focusRequest == request { measuring = nil }
                }
                await Task.yield()
                guard !Task.isCancelled, model.focusRequest == request, model.focusPage == id else { return }
                if index == 0 { position.scrollTo(edge: .top) }
                else { reader.scrollTo(target, anchor: Self.anchor(target)) }
                for _ in 0..<5 {
                    try? await Task.sleep(for: .milliseconds(38))
                    guard !Task.isCancelled, model.focusRequest == request, model.focusPage == id else { return }
                    guard index != 0 else { break }
                    let offset = model.offsets[id, default: 0]
                    let nearby = visibleRows.compactMap { indices[$0] }
                    if let first = nearby.min(), index < first {
                        position.scrollTo(y: max(0, offset - min(675, CGFloat(first - index) * 42)))
                    } else if let last = nearby.max(), index > last {
                        position.scrollTo(y: offset + min(675, CGFloat(index - last) * 42))
                    } else if let frame = targetFrame {
                        if target.hasPrefix("option|"), visibleRows.contains(target) { break }
                        let adjustment = frame.minY - (titlebarInset + 12)
                        guard abs(adjustment) > 1 else { break }
                        position.scrollTo(y: max(0, offset + adjustment))
                    } else {
                        reader.scrollTo(target, anchor: Self.anchor(target))
                    }
                }
                model.didScroll(request, to: target, in: id)
                measuring = nil
                try? await Task.sleep(for: .seconds(1.6))
                guard !Task.isCancelled, model.focusRequest == request, model.focusPage == id else { return }
                if model.focus != nil { model.focus = nil }
            }
        }
    }

    @ViewBuilder private func item(_ row: Row) -> some View {
        switch row.content {
        case .preview:
            AppearancePreview(model: model).padding(.bottom, UI.Space.m)
        case .emptyPackages:
            Label("No Packages", systemImage: "shippingbox").foregroundStyle(.secondary).padding(.vertical, UI.Space.l)
        case .family(let title):
            Text(title).font(.title3.weight(.semibold))
                .padding(.top, UI.Space.xl).padding(.bottom, UI.Space.xxs)
                .accessibilityAddTraits(.isHeader)
        case .package(let package):
            PackageRow(model: model, p: package)
                .padding(UI.Space.m)
                .background(Color.primary.opacity(0.045), in: .rect(cornerRadius: UI.Radius.tile))
                .padding(.top, UI.Space.m)
                .padding(.bottom, UI.Space.xs)
        case .tab(let title):
            Text(title).font(.title2.weight(.semibold))
                .padding(.top, UI.Space.m).padding(.bottom, UI.Space.xs)
                .accessibilityAddTraits(.isHeader)
        case .group(let title):
            if !title.isEmpty {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, UI.Space.xs).padding(.top, UI.Space.m).padding(.bottom, UI.Space.s)
                    .accessibilityAddTraits(.isHeader)
            } else {
                Color.clear.frame(height: 8).accessibilityHidden(true)
            }
        case .subgroup(let title):
            card(row) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
            }
        case .option(let option):
            card(row) {
                if Looks.replaced.contains(option.key) {
                    Looks.picker(model, key: option.key).padding(.vertical, UI.Space.xs)
                        .settingMenu(option, reset: { model.reset(option.key) })
                } else {
                    OptionRow(opt: option, set: { [weak model] in _ = model?.set(option.key, $0) },
                              reset: { [weak model] in model?.reset(option.key) }, drafts: model)
                }
                if option.key == "launcher.aliases" { AliasConflicts(model: model).padding(.top, 6) }
            }
            .id(model.rowID(option.key))
            .task(id: option.key == "launcher.aliases" ? model.aliasRevision : nil) {
                if option.key == "launcher.aliases" { model.refreshAliasConflicts() }
            }
        }
    }

    private func card(_ row: Row, @ViewBuilder content: () -> some View) -> some View {
        let upper = row.top ? UI.Radius.tile : 0
        let lower = row.bottom ? UI.Radius.tile : 0
        let selected = model.focus.map { !model.focusGroup && SettingsAnchor.visibleOption($0) == row.id } ?? false
        return VStack(alignment: .leading, spacing: 0) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, UI.Space.m).padding(.vertical, UI.Space.s)
            .background(selected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.045),
                        in: UnevenRoundedRectangle(topLeadingRadius: upper, bottomLeadingRadius: lower,
                                                   bottomTrailingRadius: lower, topTrailingRadius: upper))
            .overlay(alignment: .bottom) {
                if !row.bottom { Divider().padding(.horizontal, UI.Space.m) }
            }
    }

    private static func anchor(_ target: String) -> UnitPoint {
        target.hasPrefix("option|") ? .center : .top
    }
}

struct OptionsForm: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let sections: [Page.Section]
    var header: (Page.Section) -> AnyView
    var showsSubgroup: ((Page.Section, String) -> Bool)?

    var reveal: ((Opt) -> Void)?

    private var showsAliases: Bool {
        sections.contains { $0.subs.contains { $0.opts.contains { $0.key == "launcher.aliases" } } }
    }

    var body: some View {
        ScrollViewReader { proxy in
            List { rows }
                .listStyle(.plain)
                .contentMargins(.horizontal, 0, for: .scrollContent)
                .settingsColumn()
            .onAppear {
                if showsAliases { model.refreshAliasConflicts() }
                scroll(proxy)
            }
            .onChange(of: model.focusRequest) { _, _ in scroll(proxy) }
            .onChange(of: model.aliasRevision) { _, _ in
                if showsAliases { model.refreshAliasConflicts() }
            }
        }
    }

    @ViewBuilder private var rows: some View {
        let insets = EdgeInsets(top: UI.Space.s, leading: 0, bottom: UI.Space.s, trailing: 0)
        ForEach(sections, id: \.group) { s in
            Section {
                ForEach(s.subs, id: \.sub) { sub in
                    if !sub.sub.isEmpty, showsSubgroup?(s, sub.sub) != false {
                        Text(sub.sub)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(sub.opts) { o in
                        OptionRow(opt: o, set: { [weak model] v in _ = model?.set(o.key, v) },
                                  reset: { [weak model] in model?.reset(o.key) }, drafts: model,
                                  reveal: reveal.map { show in { show(o) } })
                            .id(model.rowID(o.key))
                            .listRowInsets(insets)
                            .listRowBackground(model.focus == o.key ? Color.accentColor.opacity(0.12) : nil)
                        if o.key == "launcher.aliases" { AliasConflicts(model: model) }
                    }
                }
            } header: {
                header(s)
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let key = model.focus,
              let section = sections.first(where: { $0.subs.contains { $0.opts.contains { $0.key == key } } }) else { return }
        let heading = model.focusGroup && !section.group.isEmpty
        let target = heading ? "group|" + key : model.rowID(key)
        let request = model.focusRequest
        let motion: Animation? = reduceMotion ? nil : .easeOut(duration: 0.16)
        DispatchQueue.main.async {
            guard model.focusRequest == request else { return }
            withAnimation(motion) { proxy.scrollTo(target, anchor: heading ? .top : .center) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if model.focusRequest == request, model.focus == key { withAnimation(motion) { model.focus = nil } }
        }
    }
}

struct SearchResults: View {
    @ObservedObject var model: SettingsModel

    private func show(_ option: Opt, in page: Page) {
        model.search = ""
        model.open(page.id, package: page.group != "Zwei", sub: option.tab, focus: option.key)
    }

    var body: some View {
        let hits = model.pages.flatMap { page in
            page.tabs.flatMap { tab in
                page.sections(tab: tab, keep: model.matches).compactMap { section in
                    section.subs.first?.opts.first.map { (page: page, key: $0.key, section: section) }
                }
            }
        }
        if hits.isEmpty {
            Form {
                Label("No Matching Settings", systemImage: "magnifyingglass")
                    .foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
        } else {
            let headers = Dictionary(hits.map { ($0.key, ($0.page, $0.section.group)) },
                                     uniquingKeysWith: { first, _ in first })
            let owners = Dictionary(hits.flatMap { entry in
                entry.section.subs.flatMap(\.opts).map { ($0.key, entry.page) }
            }, uniquingKeysWith: { first, _ in first })
            OptionsForm(model: model, sections: hits.map { (group: $0.key, subs: $0.section.subs) }, header: { row in
                guard let (page, group) = headers[row.group], let first = row.subs.first?.opts.first else {
                    return AnyView(EmptyView())
                }
                var parts = [page.title]
                for label in [first.tab, group] where !label.isEmpty && !parts.contains(label) {
                    parts.append(label)
                }
                let title = parts.joined(separator: " › ")
                return AnyView(HStack {
                    Text(title)
                    Spacer()
                    Button("Show") { show(first, in: page) }
                        .buttonStyle(.link)
                        .font(.callout)
                })
            }, showsSubgroup: { row, subgroup in
                guard let (page, group) = headers[row.group], let first = row.subs.first?.opts.first else { return true }
                return ![page.title, first.tab, group].contains(subgroup)
            }, reveal: { option in
                if let page = owners[option.key] { show(option, in: page) }
            })
        }
    }
}

private struct AliasConflicts: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        if !model.aliasConflicts.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Label("Shared Aliases", systemImage: "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                ForEach(model.aliasConflicts) { conflict in
                    LabeledContent(conflict.id) { Text(conflict.owners.joined(separator: ", ")).foregroundStyle(.secondary) }
                }
            }
        }
    }
}

extension View {
    @ViewBuilder func settingMenu(_ opt: Opt?, reset: @escaping () -> Void, reveal: (() -> Void)? = nil) -> some View {
        if let opt {
            contextMenu {
                if let reveal { Button("Show in Settings", action: reveal); Divider() }
                Button("Reset to Inherited Value", action: reset).disabled(!opt.resettable)
                Button("Copy as Lua") {
                    NSPasteboard.copy("\(Lua.option(opt.key)) = \(Lua.literal(opt.value))")
                }
                Button("Copy Key") { NSPasteboard.copy(opt.key) }
            }
        } else { self }
    }
}

struct OptionRow: View {
    let opt: Opt
    let set: (Any) -> Void
    let reset: () -> Void
    var drafts: SettingsModel? = nil

    var reveal: (() -> Void)? = nil

    private var previewNeedsScreenRecording: Bool {
        let value = drafts?.optionValue("windows.switcher.preview_style") as? String ?? ""
        return (PreviewStyle(rawValue: value) ?? .clear).needsScreenRecording
    }

    @ViewBuilder var body: some View {
        if opt.type == "credential" {
            LabeledContent(opt.title) {
                Button("Set in Keychain…") { Core.call("run", ["name": opt.provider]) }
            }
        } else { editable }
    }

    private var editable: some View {
        VStack(alignment: .leading, spacing: 6) {
            control.disabled((opt.locked && opt.key != "launcher.hotkey")
                || (opt.key == "appearance.opacity" && drafts?.optionValue("appearance.material") as? String == "solid"))
            if opt.key == "launcher.editor" {
                HStack {
                    Button("Open Config Folder") { Config.openFolder() }
                    Button("Reveal Backup") { Config.revealBackup() }
                        .help("Show the copy made before the first edit of this session.")
                }
                .controlSize(.small)
            }
            if opt.key == "windows.switcher.enabled" { SwitcherSetup() }
            if opt.key == "windows.switcher.layout", opt.value as? String == "previews", previewNeedsScreenRecording {
                SwitcherPreviewSetup()
            }
            if opt.key == "appearance.layout", Theme.topModes.contains(opt.value as? String ?? "") {
                Text("Menu Bar, Island and Wings sit above menu bar managers. If Ice or Bartender opens its bar under Zwei, turn off its show-on-hover setting.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if opt.key == "launcher.aliases", let drafts {
                Button("Check All Sources for Shared Aliases") { drafts.refreshAliasConflicts(allSources: true) }
                    .controlSize(.small)
            }
            if opt.origin == "code" || opt.computed {
                CodeSettingNotice(title: opt.locked ? "Edit in Lua" : "Saved in init.lua", option: opt)
            } else if opt.origin == "settings" && !opt.managed {
                CodeSettingNotice(title: "Inherited from zwei.settings", option: opt)
            }
        }
        .settingMenu(opt, reset: reset, reveal: reveal)
    }

    private func label(_ s: String) -> String {
        if let t = opt.choiceTitles[s] { return t }
        if s.isEmpty { return "None" }
        guard s.allSatisfy({ ("a"..."z").contains($0) || $0 == "_" || $0 == " " }) else { return s }
        return s.split(whereSeparator: { $0 == "_" || $0 == " " }).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    private var structured: Bool {
        let values = (opt.value as? [Any]) ?? (opt.value as? [String: Any]).map { Array($0.values) } ?? []
        return values.contains { !($0 is String) }
    }

    @ViewBuilder private var control: some View {
        switch opt.type {
        case "bool":
            Toggle(opt.title, isOn: Binding(get: {
                ((drafts?.optionValue(opt.key) ?? opt.value) as? NSNumber)?.boolValue ?? false
            }, set: { set($0) }))
        case "enum" where !opt.swatches.isEmpty:
            Picker(opt.title, selection: Binding(get: { opt.value as? String ?? "" }, set: { set($0) })) {
                ForEach(opt.choices, id: \.self) { c in
                    Label { Text(label(c)) } icon: { Image(nsImage: Swatch.image(opt.swatches[c] ?? [])) }.tag(c)
                }
            }
        case "enum":
            Picker(opt.title, selection: Binding(get: { opt.value as? String ?? "" }, set: { set($0) })) {
                ForEach(opt.choices, id: \.self) { Text(label($0)).tag($0) }
            }
        case "multiselect":
            let selected = opt.value as? [String] ?? []
            VStack(alignment: .leading, spacing: 8) {
                Text(opt.title)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), alignment: .leading)], alignment: .leading) {
                    ForEach(opt.choices, id: \.self) { choice in
                        Toggle(label(choice), isOn: Binding(get: { selected.contains(choice) }, set: { checked in
                            let saved = Core.dict("config.get", ["key": opt.key])["value"] as? [String] ?? selected
                            var updated = saved.filter { $0 != choice }
                            if checked { updated.append(choice) }
                            set(updated)
                        }))
                        .toggleStyle(.checkbox)
                    }
                }
            }
        case "int":
            NumberRow(title: opt.title, value: (opt.value as? NSNumber)?.doubleValue ?? 0, min: opt.min, max: opt.max,
                      step: opt.step ?? 1, unit: opt.unit, integer: true, commit: { if let i = Int(exactly: $0.rounded()) { set(i) } })
        case "number":
            if let lo = opt.min, let hi = opt.max, hi > lo, hi - lo <= 2 {
                SliderRow(title: opt.title, value: (opt.value as? NSNumber)?.doubleValue ?? 0, range: lo...hi,
                          step: (opt.step ?? 0) > 0 ? opt.step! : (hi - lo) / 100, unit: opt.unit, commit: { set($0) })
            } else {
                NumberRow(title: opt.title, value: (opt.value as? NSNumber)?.doubleValue ?? 0, min: opt.min, max: opt.max,
                          step: opt.step ?? 1, unit: opt.unit, integer: false, commit: { set($0) })
            }
        case "duration":
            DurationRow(title: opt.title, seconds: (opt.value as? NSNumber)?.doubleValue ?? 0, min: opt.min, max: opt.max, commit: { set($0) })
        case "color":
            if opt.key.hasPrefix("appearance.token_") {
                let kind = String(opt.key.dropFirst("appearance.token_".count))
                ColorRow(title: opt.title, hex: opt.value as? String ?? "", automatic: Theme.current.spanColor(kind),
                         empty: Theme.current.tokens[kind] == nil ? "From Accent" : "From Theme", commit: { set($0) })
            } else {
                ColorRow(title: opt.title, hex: opt.value as? String ?? "", alpha: ColorRow.translucent.contains(opt.key), commit: { set($0) })
            }
        case "hotkey" where opt.key == "launcher.hotkey":
            LauncherShortcutControl(opt: opt, set: set)
        case "hotkey":
            LabeledContent(opt.title) {
                HotkeyField(chord: opt.value as? String ?? "", commit: { set($0) }).frame(width: 160)
            }
        case "list" where ["search.order", "search.hidden", "search.disabled"].contains(opt.key):
            SourceRuleField(key: opt.key, title: opt.title, values: opt.value as? [String] ?? [], commit: { set($0) })
        case "map" where opt.key == "launcher.searches" && !structured:
            SavedSearchTable(opt: opt, model: drafts)
        case "map" where opt.key == "launcher.shortcuts" && !structured:
            ShortcutTable(opt: opt, commit: set)
        case "map" where ["search.weights", "search.reserve", "search.min_query"].contains(opt.key):
            SourceNumberRules(key: opt.key, title: opt.title, values: opt.value as? [String: Any] ?? [:],
                              commit: { set($0) }, choices: { drafts?.sourceChoices() ?? SourceChoice.load() })
        case "list" where structured, "map" where structured:
            StructuredOptionField(key: opt.key, title: opt.title, value: opt.value, isList: opt.type == "list",
                                  model: drafts, commit: set)
        case "list" where opt.key == "launcher.favorites":
            ProviderListField(title: opt.title, items: opt.value as? [String] ?? [], provider: "launcher", commit: { set($0) })
        case "list" where !opt.provider.isEmpty:
            ProviderListField(title: opt.title, items: opt.value as? [String] ?? [], provider: opt.provider, commit: { set($0) })
        case "list":
            ListField(title: opt.title, items: (opt.value as? [Any] ?? []).map { "\($0)" }, commit: { set($0) })
        case "map":
            MapTable(key: opt.key, title: opt.title, map: (opt.value as? [String: Any] ?? [:]).mapValues { "\($0)" },
                     defaults: (opt.def as? [String: Any] ?? [:]).mapValues { "\($0)" },
                     commit: { set($0) }, model: drafts)
        case "sound":
            Picker(opt.title, selection: Binding(get: { opt.value as? String ?? "" }, set: {
                Sounds.cached($0)?.play()
                set($0)
            })) {
                Text("None").tag("")
                ForEach(Sounds.all, id: \.self) { Text($0).tag($0) }
            }
        case "app":
            LabeledContent(opt.title) {
                LazyPopUp(value: opt.value as? String ?? "", empty: "Default", items: { Apps.names }, commit: { set($0) })
                    .frame(width: 200)
            }
        case "font":
            LabeledContent(opt.title) {
                LazyPopUp(value: opt.value as? String ?? "", empty: "System", items: { Fonts.families }, commit: { set($0) })
                    .frame(width: 200)
            }
        default:
            TextRow(title: opt.title, text: opt.value as? String ?? "", commit: { set($0) })
        }
    }
}

struct CodeSettingNotice: View {
    let title: String
    let option: Opt?

    var body: some View {
        HStack {
            Label(title, systemImage: option?.locked == true ? "lock" : "doc.text")
                .foregroundStyle(.secondary)
            Spacer()
            Button(option?.source.isEmpty == false ? "Open Source" : "Open init.lua") { Settings.openConfig(option) }
                .buttonStyle(.link)
        }
        .font(.callout)
    }
}

enum Lua {
    static func option(_ key: String) -> String {
        key.split(separator: ".").reduce("zwei.opt") { path, part in
            let name = String(part)
            if name.range(of: #"^[A-Za-z_][A-Za-z_0-9]*$"#, options: .regularExpression) != nil,
               !LuaLexer.keywords.contains(name) {
                return path + "." + name
            }
            return path + "[" + literal(name) + "]"
        }
    }

    static func literal(_ v: Any) -> String {
        switch v {
        case let s as String:
            var text = "\""
            for scalar in s.unicodeScalars {
                switch scalar {
                case "\\": text += "\\\\"
                case "\"": text += "\\\""
                case _ where scalar.value < 32 || scalar.value == 127:
                    text += String(format: "\\x%02x", scalar.value)
                default: text.unicodeScalars.append(scalar)
                }
            }
            return text + "\""
        case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): return n.boolValue ? "true" : "false"
        case let n as NSNumber: return n.stringValue
        case let a as [Any]: return "{ " + a.map(literal).joined(separator: ", ") + " }"
        case let d as [String: Any]: return "{ " + d.keys.sorted().map { "[\(literal($0))] = \(literal(d[$0]!))" }.joined(separator: ", ") + " }"
        default: return "nil"
        }
    }
}

enum Swatch {
    private static var cache: [String: NSImage] = [:]

    static func image(_ colors: [String]) -> NSImage {
        let key = colors.joined(separator: ",")
        if let hit = cache[key] { return hit }
        let d: CGFloat = 11, gap: CGFloat = -3
        let w = CGFloat(colors.count) * d + CGFloat(max(0, colors.count - 1)) * gap + 2
        let img = NSImage(size: NSSize(width: max(w, d + 2), height: d + 2), flipped: false) { _ in
            for (i, c) in colors.enumerated() {
                let r = NSRect(x: 1 + CGFloat(i) * (d + gap), y: 1, width: d, height: d)
                Theme.current.color(c).setFill()
                NSBezierPath(ovalIn: r).fill()
                NSColor.separatorColor.setStroke()
                let ring = NSBezierPath(ovalIn: r.insetBy(dx: 0.25, dy: 0.25))
                ring.lineWidth = 0.5
                ring.stroke()
            }
            return true
        }
        img.isTemplate = false
        cache[key] = img
        return img
    }
}

enum Fonts {
    static var families: [String] { NSFontManager.shared.availableFontFamilies.sorted() }
}

struct LazyPopUp: NSViewRepresentable {
    let value: String
    let empty: String
    let items: () -> [String]
    let commit: (String) -> Void

    func makeNSView(context: Context) -> LazyPopUpButton {
        let b = LazyPopUpButton()
        b.controlSize = .regular
        return b
    }

    func updateNSView(_ b: LazyPopUpButton, context: Context) {
        b.source = items
        b.empty = empty
        b.onPick = commit
        b.show(value)
    }
}

final class LazyPopUpButton: NSPopUpButton, NSMenuDelegate {
    var source: () -> [String] = { [] }
    var empty = "None"
    var onPick: (String) -> Void = { _ in }
    private var filled = false
    private var updating = false
    private var current = ""

    init() {
        super.init(frame: .zero, pullsDown: false)
        menu?.delegate = self
        target = self
        action = #selector(picked)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ value: String) {
        current = value
        if !filled || !itemArray.contains(where: { ($0.representedObject as? String) == value }) {
            removeAllItems()
            addItem(withTitle: value.isEmpty ? empty : value)
            lastItem?.representedObject = value
        }
        selectItem(at: max(0, itemArray.firstIndex { ($0.representedObject as? String) == value } ?? 0))
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        filled = true
        menu.removeAllItems()
        let none = NSMenuItem(title: empty, action: nil, keyEquivalent: "")
        none.representedObject = ""
        menu.addItem(none)
        menu.addItem(.separator())
        let available = source()
        let missing = current.isEmpty || available.contains(current) ? [] : [current]
        for name in missing + available {
            let i = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            i.representedObject = name
            menu.addItem(i)
        }
        selectItem(at: max(0, itemArray.firstIndex { ($0.representedObject as? String) == current } ?? 0))
    }

    @objc private func picked() { onPick(selectedItem?.representedObject as? String ?? "") }
}

struct NumberRow: View {
    let title: String
    let value: Double
    let min: Double?
    let max: Double?
    let step: Double
    let unit: String
    let integer: Bool
    let commit: (Double) -> Void
    var body: some View {
        var properties: [String: Any] = ["value": value, "step": step, "unit": unit, "integer": integer,
                                         "accessibilityLabel": title]
        if let min { properties["min"] = min }
        if let max { properties["max"] = max }
        return LabeledContent(title) {
            StepControl(duration: false, properties: properties, commit: commit).fixedSize()
        }
    }
}

private struct StepControl: NSViewRepresentable {
    let duration: Bool
    let properties: [String: Any]
    let commit: (Double) -> Void

    func makeNSView(context: Context) -> StepperNode { StepperNode(duration: duration) }
    func updateNSView(_ node: StepperNode, context: Context) {
        node.changed = commit
        node.configure(properties)
    }
}

struct SliderRow: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let unit: String
    let commit: (Double) -> Void
    @State private var local: Double = 0

    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: $local, in: range, step: step > 0 ? step : 0.01) { editing in if !editing { commit(local) } }
                    .frame(maxWidth: 200)
                Text(String(format: step >= 1 ? "%.0f" : "%.2f", local) + unit)
                    .monospacedDigit().foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
            }
        }
        .onAppear { local = value }
        .onChange(of: value) { _, v in local = v }
    }
}

struct DurationRow: View {
    let title: String
    let seconds: Double
    var min: Double? = nil
    var max: Double? = nil
    let commit: (Double) -> Void

    var body: some View {
        var properties: [String: Any] = ["value": seconds, "accessibilityLabel": title]
        if let min { properties["min"] = min }
        if let max { properties["max"] = max }
        return LabeledContent(title) {
            StepControl(duration: true, properties: properties, commit: commit).fixedSize()
        }
    }
}

enum Sounds {
    private static var cache: [String: NSSound] = [:]

    static func cached(_ name: String) -> NSSound? {
        if let s = cache[name] { return s }
        let s = NSSound(named: name) ?? NSSound(contentsOfFile: (name as NSString).expandingTildeInPath, byReference: true)
        cache[name] = s
        return s
    }

    static let all: [String] = {
        let files = ["/System/Library/Sounds", "/Library/Sounds", NSHomeDirectory() + "/Library/Sounds"].flatMap {
            (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? []
        }
        return Set(files.filter {
            !$0.hasPrefix(".") && ["aiff", "aif", "caf", "wav", "m4a", "mp3"].contains(($0 as NSString).pathExtension.lowercased())
        }.map { ($0 as NSString).deletingPathExtension }).sorted()
    }()
}

enum Apps {
    static var names: [String] {
        let rows = Core.call("config.choices", ["provider": "apps"]) as? [[String: Any]] ?? []
        return Set(rows.map { $0.str("value") }.filter { !$0.isEmpty }).sorted()
    }
}

struct TextRow: View {
    let title: String
    @State var text: String
    let commit: (String) -> Void

    init(title: String, text: String, commit: @escaping (String) -> Void) {
        self.title = title
        _text = State(initialValue: text)
        source = text
        self.commit = commit
    }

    let source: String
    @FocusState private var focused: Bool
    @State private var submitted: String?

    private func save() {
        guard text != source, text != submitted else { return }
        submitted = text
        commit(text)
    }

    var body: some View {
        LabeledContent(title) {
            TextField(title, text: $text).labelsHidden().textFieldStyle(.roundedBorder)
                .onSubmit(save)
                .focused($focused)
                .onChange(of: focused) { _, f in if !f { save() } }
                .onChange(of: source) { _, v in text = v; submitted = nil }
                .onDisappear(perform: save)
        }
    }
}

struct ColorRow: View {
    let title: String
    let hex: String
    var alpha = false
    var automatic: NSColor = .controlAccentColor
    var empty = "Automatic"
    let commit: (String) -> Void

    /// Colours that may be see-through, written as #rrggbbaa.
    static let translucent: Set<String> = ["appearance.tint", "appearance.background", "appearance.accent",
                                           "appearance.separator", "appearance.selection_color"]

    private var shown: NSColor { NSColor(hex: hex) ?? automatic }

    static func hex(_ c: NSColor, alpha: Bool = false) -> String? {
        guard let n = c.usingColorSpace(.sRGB) else { return nil }
        func b(_ v: CGFloat) -> Int { Int((v * 255).rounded()) }
        let rgb = String(format: "#%02x%02x%02x", b(n.redComponent), b(n.greenComponent), b(n.blueComponent))
        return alpha && n.alphaComponent < 1 ? rgb + String(format: "%02x", b(n.alphaComponent)) : rgb
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                if hex.isEmpty {
                    Text(empty).foregroundStyle(.secondary)
                } else {
                    Button { commit("") } label: { Image(systemName: "arrow.uturn.backward.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).help("Use \(empty)").accessibilityLabel("Use \(empty)")
                }
                ColorPicker(title, selection: Binding(get: { Color(nsColor: shown) }, set: { c in
                    let h = Self.hex(NSColor(c), alpha: alpha)
                    guard let h, h != Self.hex(shown, alpha: alpha) else { return }
                    commit(h)
                }), supportsOpacity: alpha).labelsHidden().opacity(hex.isEmpty ? 0.45 : 1)
            }
        }
    }
}

struct ListField: View {
    private struct Row: Identifiable {
        let id = UUID()
        var text: String
    }

    let title: String
    let items: [String]
    let commit: ([String]) -> Void
    @State private var rows: [Row] = []
    @FocusState private var focused: UUID?

    private var values: [String] {
        rows.map { $0.text.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func load() { rows = items.map { Row(text: $0) } }

    private func save() {
        let v = values
        if v != items { commit(v) }
    }

    private func edit(_ change: (inout [Row]) -> Void) {
        change(&rows)
        save()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: UI.Space.xs + 2) {
            HStack {
                Text(title)
                Spacer()
                Button {
                    let r = Row(text: "")
                    rows.append(r)
                    focused = r.id
                } label: { Label("Add", systemImage: "plus") }
            }
            ForEach($rows) { $row in
                let i = rows.firstIndex { $0.id == row.id } ?? 0
                HStack {
                    TextField("Item", text: $row.text).labelsHidden().textFieldStyle(.roundedBorder)
                        .focused($focused, equals: row.id)
                        .onSubmit(save)
                    Button { edit { $0.swapAt(i, i - 1) } } label: { Image(systemName: "chevron.up") }
                        .disabled(i == 0).accessibilityLabel("Move Up")
                    Button { edit { $0.swapAt(i, i + 1) } } label: { Image(systemName: "chevron.down") }
                        .disabled(i == rows.count - 1).accessibilityLabel("Move Down")
                    Button { edit { $0.remove(at: i) } } label: { Image(systemName: "minus.circle") }
                        .accessibilityLabel("Remove")
                }
                .buttonStyle(.borderless)
            }
        }
        .onAppear(perform: load)
        .onChange(of: items) { if $1 != values { load() } }
        .onChange(of: focused) { save() }
        .onDisappear(perform: save)
    }
}

struct ProviderListField: View {
    let title: String
    let items: [String]
    let provider: String
    let commit: ([String]) -> Void
    @State private var picking = false
    @State private var choices: [SourceChoice] = []
    @State private var loading = true

    @MainActor private func load() async {
        loading = true
        if provider == "launcher" { loading = false; return }
        let source = provider == "app_names" ? "apps" : provider
        let rows = (Core.call("config.choices", ["provider": source]) as? [[String: Any]] ?? [])
            .map { ($0.str("value"), $0.str("title"), $0.str("path")) }
        let identifyApps = provider == "apps"
        let result = await Task.detached(priority: .userInitiated) { () -> [SourceChoice] in
            var seen: Set<String> = []
            return rows.compactMap { value, title, path in
                let bundle = path.isEmpty ? nil : Bundle(url: URL(fileURLWithPath: path))
                let id = identifyApps ? bundle?.bundleIdentifier ?? "" : value
                guard !id.isEmpty, seen.insert(id).inserted else { return nil }
                let label = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? title
                return SourceChoice(id: id, title: label.isEmpty ? id : label)
            }.sorted {
                if $0.title == $1.title { return $0.id < $1.id }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        }.value
        if !Task.isCancelled { choices = result; loading = false }
    }

    private func display(_ id: String) -> String {
        if provider != "launcher" { return choices.first(where: { $0.id == id })?.title ?? id }
        return Commands.title(id) ?? (id.hasPrefix("/") ? URL(fileURLWithPath: id).lastPathComponent : id)
    }

    private func chooseFiles() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.prompt = "Add to Favorites"
        panel.message = "Favorite files and folders appear in the launcher when file search is enabled."
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, var latest = Core.option("launcher.favorites") as? [String] else { return }
            var used = Set(latest)
            let count = latest.count
            for url in panel.urls where used.insert(url.path).inserted { latest.append(url.path) }
            if latest.count > count { commit(latest) }
        }
    }

    private func add(_ id: String) {
        guard !id.isEmpty, !items.contains(id) else { return }
        commit(items + [id])
        picking = false
    }

    private func move(_ index: Int, by step: Int) {
        var updated = items
        updated.swapAt(index, index + step)
        commit(updated)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                if provider == "launcher" {
                    Button("Files…", action: chooseFiles).help("Add files and folders to Favorites")
                }
                Button { picking = true } label: {
                    Label("Add", systemImage: "plus")
                }
                .popover(isPresented: $picking, arrowEdge: .bottom) {
                    ChoicePicker(title: title, items: items, choices: provider == "launcher" ? Commands.choices : choices,
                                 provider: provider, loading: loading, add: add)
                }
            }
            ForEach(Array(items.enumerated()), id: \.offset) { index, id in
                HStack {
                    if provider == "launcher" { Commands.symbol(id) }
                    Text(display(id)).lineLimit(1).truncationMode(.middle).help(id)
                    Spacer()
                    Button { move(index, by: -1) } label: { Image(systemName: "chevron.up") }
                        .disabled(index == 0).accessibilityLabel("Move \(display(id)) up")
                    Button { move(index, by: 1) } label: { Image(systemName: "chevron.down") }
                        .disabled(index == items.count - 1).accessibilityLabel("Move \(display(id)) down")
                    Button {
                        var updated = items
                        updated.remove(at: index)
                        commit(updated)
                    } label: { Image(systemName: "minus.circle") }
                        .accessibilityLabel("Remove \(display(id))")
                }
                .buttonStyle(.borderless)
            }
        }
        .task(id: provider) { await load() }
    }

}

struct ChoicePicker: View {
    let title: String
    let items: [String]
    let choices: [SourceChoice]
    let provider: String
    var loading = false
    var allowCustom = true
    let add: (String) -> Void
    @State private var search = ""
    @FocusState private var searching: Bool

    var body: some View {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let used = Set(items)
        let matches = choices.filter {
            !used.contains($0.id) && (term.isEmpty || $0.title.localizedCaseInsensitiveContains(term) ||
                                      $0.id.localizedCaseInsensitiveContains(term))
        }
        return VStack(alignment: .leading, spacing: 8) {
            TextField("Search \(title)", text: $search)
                .focused($searching)
                .onAppear { searching = true }
                .onSubmit {
                    if !loading, let choice = matches.preferred(term) { add(choice.id) }
                }
            List(matches) { choice in
                Button { add(choice.id) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(choice.title)
                        if choice.id != choice.title {
                            Text(choice.id).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(height: 220)
            .overlay {
                if loading { ProgressView().controlSize(.small) }
                else if matches.isEmpty { Text("No Matches").foregroundStyle(.secondary) }
            }
            if allowCustom, !loading, !term.isEmpty, !choices.contains(where: { $0.id.caseInsensitiveCompare(term) == .orderedSame }), !items.contains(term) {
                Button("Add Custom \(provider == "apps" ? "Bundle ID" : "Value") “\(term)”") { add(term) }
                    .disabled(provider == "apps" && (!term.contains(".") || term.contains(where: \.isWhitespace)))
            }
        }
        .padding(12)
        .frame(width: 310)
    }
}

struct StructuredOptionField: View {
    let key: String
    let title: String
    let value: Any
    let isList: Bool
    let model: SettingsModel?
    let commit: (Any) -> Void
    @State private var draft = ""
    @State private var error: String?

    private var encoded: String {
        let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? (isList ? "[]" : "{}")
    }

    private func save() {
        guard let data = draft.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data),
              isList ? value is [Any] : value is [String: Any] else {
            error = isList ? "Enter a JSON array." : "Enter a JSON object."
            return
        }
        error = nil
        commit(value)
    }

    var body: some View {
        DisclosureGroup(title) {
            TextEditor(text: $draft)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 100, maxHeight: 200)
                .accessibilityLabel(title)
            HStack {
                if let error { Text(error).foregroundStyle(.red).font(.caption) }
                Spacer()
                Button("Apply", action: save).disabled(draft == encoded)
            }
        }
        .onAppear { draft = model?.textDrafts[key] ?? encoded }
        .onChange(of: draft) { _, value in
            model?.textDrafts[key] = value == encoded ? nil : value
        }
        .onChange(of: encoded) { old, value in
            if draft == old || (try? JSONSerialization.jsonObject(with: Data(draft.utf8)) as? NSObject)?.isEqual(self.value) == true {
                draft = value
                error = nil
                model?.textDrafts[key] = nil
            }
        }
    }
}

struct MapTable: View {
    struct Row: Identifiable, Equatable {
        let id = UUID()
        var key: String
        var value: String
    }
    struct Draft {
        let rows: [Row]
        let base: [String: String]
    }

    let key: String
    let title: String
    let map: [String: String]
    let defaults: [String: String]
    let commit: ([String: String]) -> Void
    var model: SettingsModel? = nil
    @State private var rows: [Row] = []
    @State private var order = [KeyPathComparator(\Row.key, comparator: .localizedStandard)]
    @State private var picked = Set<Row.ID>()
    @FocusState private var aliasTarget: Row.ID?

    private var columns: (String, String) {
        switch key {
        case "launcher.aliases": ("Alias", "Target")
        case "launcher.keywords": ("Keyword", "Prefix")
        case "search.weights": ("Source", "Weight")
        case "search.reserve": ("Source", "Results")
        case "search.min_query": ("Source", "Characters")
        case "web.engines": ("Keyword", "URL")
        case "web.links": ("Name", "URL")
        default: ("Name", "Value")
        }
    }

    private var current: [String: String] {
        var out: [String: String] = [:]
        for r in rows where !r.key.trimmingCharacters(in: .whitespaces).isEmpty { out[r.key.trimmingCharacters(in: .whitespaces)] = r.value }
        return out
    }

    private func norm(_ k: String) -> String {
        key == "launcher.aliases" ? k.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
            : k.trimmingCharacters(in: .whitespaces)
    }

    /// Keys used by more than one row; nothing saves until they are unique.
    private var duplicates: [String] {
        var seen = Set<String>(), out: [String] = []
        for r in rows {
            let k = norm(r.key)
            if !k.isEmpty, !seen.insert(k).inserted, !out.contains(k) { out.append(k) }
        }
        return out
    }

    private func load(_ m: [String: String]) {
        rows = m.map { Row(key: $0.key, value: $0.value) }.sorted(using: order)
    }

    private func save(now: Bool = false) {
        model?.cancelMap(key)
        guard duplicates.isEmpty else { return }
        let out = current
        guard out != map else { return }
        guard let model else { return commit(out) }
        model.queueMap(key, base: map, value: out)
        if now { model.flushMap(key) }
    }

    private func bind(_ id: Row.ID, _ kp: WritableKeyPath<Row, String>) -> Binding<String> {
        Binding(get: { rows.first { $0.id == id }?[keyPath: kp] ?? "" }, set: { v in
            guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
            rows[i][keyPath: kp] = v
            save()
        })
    }

    @ViewBuilder private func valueCell(_ row: Row) -> some View {
        let field = TextField(columns.1, text: bind(row.id, \.value)).labelsHidden().onSubmit { save(now: true) }
        if key == "launcher.aliases" {
            let q = row.value
            field.focused($aliasTarget, equals: row.id).textInputSuggestions {
                if aliasTarget == row.id {
                    ForEach(Commands.matching(q)) { choice in
                        Text("\(choice.title) · \(choice.id)").textInputCompletion(choice.id)
                    }
                }
            }
        } else {
            field.font(.body.monospaced())
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
            if !duplicates.isEmpty {
                Label("\(duplicates.map { "“\($0)”" }.joined(separator: ", ")) \(duplicates.count == 1 ? "is" : "are") used more than once. Rename or remove the extra rows; changes save once each \(columns.0.lowercased()) is unique.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            Table(rows, selection: $picked, sortOrder: $order) {
                TableColumn(columns.0, value: \.key, comparator: .localizedStandard) { row in
                    TextField(columns.0, text: bind(row.id, \.key)).labelsHidden().onSubmit { save(now: true) }
                }
                .width(min: 80, ideal: 120, max: 200)
                TableColumn(columns.1, value: \.value, comparator: .localizedStandard) { row in valueCell(row) }
            }
            .tableStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(height: 240)
            .onChange(of: order) { _, o in rows.sort(using: o) }
            .onDeleteCommand {
                rows.removeAll { picked.contains($0.id) }
                save(now: true)
            }
            HStack(spacing: 0) {
                Button {
                    let r = Row(key: "", value: "")
                    rows.append(r)
                    picked = [r.id]
                } label: { Image(systemName: "plus").frame(width: 24, height: 20) }
                    .help("Add")
                    .accessibilityLabel("Add")
                Divider().frame(height: 14)
                Button {
                    rows.removeAll { picked.contains($0.id) }
                    picked = []
                    save(now: true)
                } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                    .disabled(picked.isEmpty)
                    .help("Remove")
                    .accessibilityLabel("Remove")
                Spacer()
                Button("Restore Defaults") {
                    load(defaults)
                    picked = []
                    save(now: true)
                }
                .disabled(map == defaults)
            }
            .buttonStyle(.borderless)
        }
        .onAppear {
            if let draft = model?.mapDrafts[key], draft.base == map { rows = draft.rows }
            else {
                model?.mapDrafts[key] = nil
                load(map)
            }
        }
        .onChange(of: map) { _, m in
            if m != current {
                model?.flushMap(key)
                load(m)
            }
        }
        .onDisappear {
            model?.flushMap(key)
            let value = (model?.optionValue(key) as? [String: Any])?.mapValues { "\($0)" } ?? map
            let hasDraft = current != value || rows.contains(where: { $0.key.isEmpty })
            model?.mapDrafts[key] = hasDraft ? Draft(rows: rows, base: value) : nil
        }
    }
}

private struct LauncherShortcutControl: View {
    @ObservedObject private var shortcut = LauncherShortcut.shared
    let opt: Opt
    let set: (Any) -> Void

    private var chord: String { opt.value as? String ?? "" }
    private var commandSpace: String { LauncherShortcut.commandSpace }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(opt.title) {
                HotkeyField(chord: chord, commit: { set($0) }, label: "Show Zwei shortcut").frame(width: 160)
            }
            .disabled(opt.locked)
            if let conflict = shortcut.status.conflict {
                let active = shortcut.status.active.map { "Zwei still opens with \(label($0))." } ?? "Choose another shortcut or open Zwei from Applications."
                Text("\(label(shortcut.status.requested)) \(conflict == .system ? "is in use by macOS." : "could not be registered.") \(active)")
                    .font(.callout)
                if conflict == .system {
                    Text(chord == commandSpace
                         ? "In Keyboard Shortcuts › Spotlight, turn off or change “Show Spotlight search.” Then try again here."
                         : "Change the conflicting shortcut in Keyboard Shortcuts, then try again here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                if chord != commandSpace {
                    Button("Use Command-Space") { set(commandSpace) }
                        .disabled(opt.locked)
                }
                if shortcut.status.conflict == .system {
                    Button("Open Keyboard Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                if shortcut.status.conflict != nil {
                    Button("Try Again") { AppDelegate.shared?.refreshLauncherShortcut() }
                }
            }
        }
    }

    private func label(_ chord: String) -> String {
        Keys.display(chord).replacingOccurrences(of: "␣", with: "Space")
    }
}

struct HotkeyField: NSViewRepresentable {
    let chord: String
    let commit: (String) -> Void
    var label: String? = nil

    func makeNSView(context: Context) -> HotkeyButton {
        let b = HotkeyButton()
        b.onChange = commit
        if let label { b.setAccessibilityLabel(label) }
        return b
    }

    func updateNSView(_ v: HotkeyButton, context: Context) {
        v.chord = chord
        v.onChange = commit
        if let label { v.setAccessibilityLabel(label) }
    }
}

final class HotkeyButton: NSButton {
    var chord = "" { didSet { if !recording { refresh() } } }
    var onChange: ((String) -> Void)?
    private static weak var owner: HotkeyButton?
    private var recording = false
    private var monitor: Any?
    private var resign: NSObjectProtocol?

    init() {
        super.init(frame: .zero)
        bezelStyle = .glass
        controlSize = .regular
        target = self
        action = #selector(toggle)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func refresh() {
        title = recording ? "Type Shortcut" : (chord.isEmpty ? "Record Shortcut" : Keys.display(chord))
        setAccessibilityValue(title.replacingOccurrences(of: "␣", with: "Space"))
    }

    @objc private func toggle() {
        if recording { return stop() }
        Self.owner?.stop()
        Self.owner = self
        recording = true
        refresh()
        Hotkeys.suspended = true
        if let window {
            resign = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                self?.stop()
            }
        }
        Switcher.shared.suspendCapture(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, Self.owner === self, e.window === self.window else { return e }
            let c = Keys.chord(e)
            if !["escape", "delete"].contains(c), !Self.valid(c) {
                NSSound.beep()
                self.title = "Add ⌘, ⌥, ⌃ or ⇧"
                return nil
            }
            self.stop()
            if c == "escape" { return nil }
            self.onChange?(c == "delete" ? "" : c)
            return nil
        }
    }

    static func valid(_ chord: String) -> Bool {
        let (mods, key) = Keys.split(chord)
        guard Keys.code(key) != nil else { return false }
        return !mods.isEmpty || (key.count > 1 && key.first == "f" && key.dropFirst().allSatisfy(\.isNumber))
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow !== window, recording { stop() }
    }

    private func stop() {
        guard Self.owner === self else { return }
        Self.owner = nil
        recording = false
        Hotkeys.suspended = false
        Switcher.shared.suspendCapture(false)
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
        resign.map(NotificationCenter.default.removeObserver)
        resign = nil
        refresh()
    }
}

private struct TitlebarInset: NSViewRepresentable {
    @Binding var inset: CGFloat

    final class Probe: NSView {
        var report: (CGFloat) -> Void = { _ in }
        private var observation: NSKeyValueObservation?
        private var latest: CGFloat?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observation = window?.observe(\.contentLayoutRect, options: [.new]) { [weak self] _, _ in self?.measure() }
            measure()
        }

        override func layout() {
            super.layout()
            measure()
        }

        func measure() {
            guard let window else { return }
            let top = convert(bounds, to: nil).maxY
            let inset = max(0, ceil(top - window.contentLayoutRect.maxY))
            guard inset != latest else { return }
            latest = inset
            DispatchQueue.main.async { [weak self] in
                guard let self, self.latest == inset else { return }
                self.report(inset)
            }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.report = { if inset != $0 { inset = $0 } }
        view.measure()
    }
}

private struct PackageControlStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: UI.Radius.control)
        let glass = enabled && !reduceTransparency
        let tint: Color? = prominent ? .accentColor : nil
        return configuration.label
            .frame(width: prominent ? nil : 28, height: 28)
            .padding(.horizontal, prominent ? 10 : 0)
            .contentShape(Rectangle())
            .background {
                if !glass { shape.fill(Color.primary.opacity(configuration.isPressed ? 0.15 : 0.07)) }
            }
            .glassEffect(glass ? .regular.tint(tint).interactive(!reduceMotion) : .identity, in: shape)
            .opacity(enabled ? 1 : 0.56)
    }
}

private struct SettingsSidebar: View {
    @ObservedObject var model: SettingsModel
    @State private var source = ""

    private struct Row: Identifiable {
        let id: String
        let page: String
        let title: String
        var icon = ""
        var depth = 0
        var disclosure: String?
        var sub: String?
        var key: String?
        var group = false
        var subgroup = false
        var package: [String: Any]?
        var packageDestination = false
    }

    private func icon(_ title: String, option: Opt? = nil) -> String {
        switch title.lowercased() {
        case "logs": return "doc.text"
        case "developer": return "hammer"
        case "theme", "colors", "appearance": return "paintpalette"
        case "window", "windows", "switcher": return "macwindow"
        case "ranking": return "chart.bar"
        case "sources", "source": return "square.stack"
        case "preview": return "rectangle.inset.filled"
        case "text", "typography": return "textformat"
        case "aliases": return "tag"
        case "keyboard", "shortcuts": return "keyboard"
        case "results": return "list.bullet.rectangle"
        case "general": return "gearshape"
        case "updates": return "arrow.down.circle"
        case "sound", "sounds": return "speaker.wave.2"
        case "privacy": return "lock.shield"
        default:
            switch option?.type {
            case "bool": return "switch.2"
            case "color": return "paintpalette"
            case "font": return "textformat"
            case "hotkey": return "keyboard"
            case "sound": return "speaker.wave.2"
            case "list", "map", "multiselect": return "list.bullet"
            case "duration": return "clock"
            case "app": return "app"
            default: return option == nil ? "list.bullet" : "slider.horizontal.3"
            }
        }
    }

    private func outline(_ page: Page, depth: Int, package: Bool = false) -> [Row] {
        page.tabs.flatMap { tab -> [Row] in
            let key = SettingsAnchor.section(page.id, tab)
            let tabTitle = page.tabTitle(tab)
            var rows: [Row] = []
            if let title = tabTitle {
                rows.append(Row(id: key, page: page.id, title: title, icon: icon(title), depth: depth,
                                disclosure: key, sub: tab, packageDestination: package))
                guard model.expandedOutline.contains(key) else { return rows }
            }
            let showCustomIcon = model.option("appearance.search_icon")?.value as? String == "custom"
            func visible(_ option: Opt) -> Bool { option.key != "appearance.search_icon_custom" || showCustomIcon }
            for section in page.sections(tab: tab) {
                guard let first = section.subs.first?.opts.first else { continue }
                let options = section.subs.flatMap(\.opts).filter(visible)
                guard !options.isEmpty else { continue }
                let level = depth + (tabTitle == nil ? 0 : 1)
                let groupTitle = page.groupTitle(section.group, tab: tab)
                if let title = groupTitle {
                    let disclosure = "group:" + first.key
                    let hasSubgroups = section.subs.contains { page.subgroupTitle($0.sub, group: section.group, tab: tab) != nil }
                    rows.append(Row(id: SettingsAnchor.group(first.key), page: page.id, title: title, icon: icon(title), depth: level,
                                    disclosure: options.count > 1 || hasSubgroups ? disclosure : nil, key: first.key, group: true,
                                    packageDestination: package))
                    guard model.expandedOutline.contains(disclosure) else { continue }
                }
                for sub in section.subs {
                    let options = sub.opts.filter(visible)
                    var optionDepth = level + (groupTitle == nil ? 0 : 1)
                    if let title = page.subgroupTitle(sub.sub, group: section.group, tab: tab),
                       let key = options.first(where: { SettingsAnchor.drawsOption($0.key) })?.key {
                        let anchor = SettingsAnchor.subgroup(key)
                        rows.append(Row(id: anchor, page: page.id, title: title, icon: icon(title), depth: optionDepth,
                                        disclosure: anchor, key: key, subgroup: true, packageDestination: package))
                        guard model.expandedOutline.contains(anchor) else { continue }
                        optionDepth += 1
                    }
                    rows += options.map { option in
                        Row(id: SettingsAnchor.option(option.key), page: page.id, title: option.title, icon: icon(option.title, option: option),
                            depth: optionDepth, key: option.key, packageDestination: package)
                    }
                }
            }
            return rows
        }
    }

    private var rows: [Row] {
        var rows: [Row] = []
        for page in model.tabs {
            let key = "page|" + page.id
            rows.append(Row(id: key, page: page.id, title: page.title, icon: page.icon.nilIfEmpty ?? icon(page.title), disclosure: key))
            if model.expandedOutline.contains(key) { rows += outline(page, depth: 1) }
        }
        rows.append(Row(id: "packages", page: "packages", title: "Packages", icon: "shippingbox", disclosure: "packages"))
        if model.expandedOutline.contains("packages") {
            for package in model.families.flatMap(\.packages) {
                let name = package.str("name")
                let key = SettingsAnchor.package(name)
                let page = model.packagePage(name)
                rows.append(Row(id: key, page: name, title: package.str("title"), icon: package.str("icon").nilIfEmpty ?? "shippingbox",
                                depth: 1, disclosure: page?.options.isEmpty == false ? key : nil, package: package,
                                packageDestination: true))
                if model.expandedOutline.contains(key), let page { rows += outline(page, depth: 2, package: true) }
            }
        }
        return rows
    }

    private var major: String {
        model.tab == "packages" ? "packages" : "page|" + model.tab
    }

    private func select(_ row: Row) {
        Settings.shared.clearSearch()
        Trace.span("Settings select \(row.id)") {
            model.open(row.page, package: row.packageDestination, sub: row.sub, focus: row.key, group: row.group, subgroup: row.subgroup)
        }
    }

    var body: some View {
        let rows = rows
        let selected = model.outlineSelection ?? major
        List(selection: Binding<String?>(get: {
            if rows.contains(where: { $0.id == selected }) { return selected }
            return model.tab == "packages" && !model.expandedOutline.contains("packages") ? "packages" : major
        }, set: { id in
            guard let id, id != (model.outlineSelection ?? major) || !model.search.isEmpty,
                  let row = rows.first(where: { $0.id == id }) else { return }
            select(row)
        })) {
            ForEach(rows) { row in
                rowView(row)
                    .tag(row.id)
            }
        }
        .listStyle(.sidebar)
        .scrollEdgeEffectStyle(.hard, for: .top)
        .scrollClipDisabled(false)
        .clipped()
        .contentShape(Rectangle())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.tab == "packages" { packageActions }
        }
    }

    private func rowView(_ row: Row) -> some View {
        HStack(spacing: 6) {
            if let key = row.disclosure {
                OutlineDisclosure(icon: row.icon, title: row.title, expanded: model.expandedOutline.contains(key)) {
                    model.toggleOutline(key)
                }
            } else if !row.icon.isEmpty {
                ArtworkIcon(spec: row.icon, size: 20, fallback: "slider.horizontal.3")
                    .frame(width: 23, height: 23).accessibilityHidden(true)
            }
            if row.sub != nil || row.key != nil || row.packageDestination {
                Button { select(row) } label: {
                    Text(row.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(row.package?.bool("enabled") == false ? .secondary : .primary)
                        .contentShape(.rect)
                }
                .font(row.package == nil ? .callout : .body)
                .buttonStyle(.plain)
            } else {
                Text(row.title)
                    .foregroundStyle(row.package?.bool("enabled") == false ? .secondary : .primary)
                    .lineLimit(1)
            }
        }
        .padding(.leading, CGFloat(row.depth) * 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .help(row.depth > 0 ? row.title : "")
        .contextMenu {
            if let package = row.package { PackageRow(model: model, p: package).actions }
        }
    }

    private var packageActions: some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Button { Config.newPackage(in: NSApp.keyWindow) } label: { packageActionIcon("plus") }
                        .help("New Package…")
                        .accessibilityLabel("New Package")
                    Button { Settings.openConfig() } label: { packageActionIcon("doc.text") }
                        .help("Open init.lua")
                        .accessibilityLabel("Open init.lua")
                    Button { Config.openFolder() } label: {
                        packageActionIcon("folder")
                    }
                    .help("Open Config Folder")
                    .accessibilityLabel("Open Config Folder")
                }
                .buttonStyle(PackageControlStyle())
            }
            HStack(spacing: 6) {
                TextField("Git URL or Folder", text: $source)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, UI.Space.s)
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .frame(height: 28)
                    .background(.quaternary, in: .rect(cornerRadius: UI.Radius.control))
                    .accessibilityLabel("Git URL or Folder")
                    .onSubmit(install)
                Button("Install", action: install)
                    .buttonStyle(PackageControlStyle(prominent: true))
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(source.isEmpty)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, UI.Space.m)
        .padding(.vertical, UI.Space.s)
    }

    private func packageActionIcon(_ name: String) -> some View {
        Image(systemName: name)
            .resizable()
            .scaledToFit()
            .fontWeight(.medium)
            .frame(width: 14, height: 14)
    }

    private func install() {
        guard !source.isEmpty else { return }
        Core.call("pkg.install", ["source": source])
        source = ""
    }
}

struct PackagesView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        CategoryForm(model: model, id: "packages")
            .onAppear { Trace.log("Settings packages appeared") }
    }
}

private extension View {
    func settingsColumn() -> some View {
        frame(maxWidth: 684)
            .padding(.horizontal, UI.Space.xl)
            .frame(maxWidth: .infinity)
    }
}

struct PackageRow: View {
    let model: SettingsModel
    let p: [String: Any]

    private var name: String { p.str("name") }
    private var installName: String { p.str("install_name").nilIfEmpty ?? name }
    private var builtin: Bool { p.bool("builtin") }
    private var hasOptions: Bool { model.packagePage(name)?.options.isEmpty == false }

    private var detail: String {
        var parts = [p.str("version").isEmpty ? (builtin ? "Built In" : "Plugin") : "Version " + p.str("version")]
        if !p.str("summary").isEmpty {
            parts.append(p.str("summary"))
        } else {
            let n = p.int("commands")
            if n > 0 { parts.append(n == 1 ? "1 command" : "\(n) commands") }
        }
        return parts.joined(separator: " · ")
    }

    private func edit(_ path: String) { Core.call("eval", ["code": "zwei.edit(\(Lua.literal(path)))"]) }

    private func source() -> String? {
        if builtin { return Core.dict("pkg.source", ["name": name]).str("main").nilIfEmpty }
        return p.str("path").nilIfEmpty.map { ($0 as NSString).appendingPathComponent("init.lua") }
    }

    private func setEnabled(_ on: Bool) {
        model.setPackage(installName, enabled: on)
    }

    @ViewBuilder var actions: some View {
        Button(p.bool("enabled") ? "Disable" : "Enable") { setEnabled(!p.bool("enabled")) }
        if hasOptions {
            Button("Options") { model.search = ""; model.open(name, package: true) }
        } else if let category = model.tabs.first(where: { $0.id == name }) {
            Button(category.title + " Settings") { model.search = ""; model.open(category.id) }
        }
        Divider()
        if !builtin { Button("Open in Editor") { if let s = source() { edit(s) } } }
        Button("View Source") { if let s = source() { edit(s) } }
        Button("Reveal in Finder") {
            if let s = source() { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: s)]) }
        }
        Menu {
            ForEach(OpenIn.targets, id: \.name) { t in
                Button {
                    if let s = source() { OpenIn.open(t.name, (s as NSString).deletingLastPathComponent) }
                } label: {
                    Label { Text(t.name) } icon: { ArtworkIcon(spec: t.icon, size: 18, fallback: "app") }
                }
                .disabled(!t.ok)
            }
        } label: { Label("Open In", systemImage: "arrow.up.forward.app") }
        if !builtin {
            Divider()
            Button("Uninstall…", role: .destructive) {
                let a = NSAlert()
                a.messageText = "Uninstall \(installName)?"
                a.informativeText = "Zwei deletes the package's folder, including any changes you made in it. A linked folder is only unlinked."
                a.addButton(withTitle: "Uninstall").hasDestructiveAction = true
                a.addButton(withTitle: "Cancel")
                if a.runModal() == .alertFirstButtonReturn { Core.call("pkg.remove", ["name": installName]) }
            }
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            ArtworkIcon(spec: p.str("icon"), size: 28, fallback: "shippingbox")
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(p.str("title")).font(.headline)
                    if let r = p["reason"] as? String {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(r).accessibilityLabel(r)
                    }
                }
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                if p.bool("load_error"), let reason = p.str("reason").nilIfEmpty {
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Menu { actions } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button)
                .buttonStyle(.glass)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Actions")
                .accessibilityLabel("Actions for \(p.str("title"))")
            Toggle("Enabled", isOn: Binding(get: { p.bool("enabled") }, set: setEnabled))
                .labelsHidden()
                .accessibilityLabel(p.str("title") + " Enabled")
                .toggleStyle(.switch)
        }
        .contextMenu { actions }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

enum OpenIn {
    struct Target { let name: String; let icon: String; let ok: Bool }

    nonisolated(unsafe) static var cached: [Target]?

    static var targets: [Target] {
        if let cached { return cached }
        let code = """
        (function()
          local out = {}
          for _, it in ipairs(require("zwei.builtin.develop").menu(zwei.paths.config)) do
            if it[1] then out[#out + 1] = { name = it[1], icon = it.icon, enabled = not it.disabled } end
          end
          return zwei.json.encode(out) end)()
        """
        let raw = (Core.call("eval", ["code": code]) as? [Any])?.first as? String ?? "[]"
        let t = (JSON.parse(raw) as? [[String: Any]] ?? []).map { a in
            Target(name: a.str("name"), icon: a.str("icon"), ok: a.bool("enabled"))
        }
        Icons.prefetch(t.map(\.icon), size: 18)
        cached = t
        return t
    }

    static func open(_ name: String, _ dir: String) {
        let n = Lua.literal(name), d = Lua.literal(dir)
        Core.call("eval", ["code": "require('zwei.builtin.develop').open(\(n), \(d))"])
    }
}

enum Config {
    static var paths: [String: Any] { Core.dict("status").dict("paths") }

    static func openFolder() {
        NSWorkspace.shared.open(URL(fileURLWithPath: paths.str("config")))
    }

    static func revealBackup() {
        let file = URL(fileURLWithPath: paths.str("init")).resolvingSymlinksInPath()
        let backup = file.deletingPathExtension().appendingPathExtension("lua.bak")
        guard FileManager.default.fileExists(atPath: backup.path) else {
            Toast.show("No backup yet. Zwei makes one before the first edit.", kind: "info")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([backup])
    }

    static func newPackage(in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = "New Package"
        alert.informativeText = "Creates a package folder with an init.lua to start from."
        let field = NSTextField(string: "")
        field.placeholderString = "Name, e.g. weather"
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 22)
        alert.accessoryView = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        let done: (NSApplication.ModalResponse) -> Void = { r in
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            guard r == .alertFirstButtonReturn, !name.isEmpty else { return }
            let res = Core.dict("pkg.new", ["name": name])
            guard let dir = res["path"] as? String else { return Toast.show("Couldn’t create \(name)", kind: "error") }
            Core.call("eval", ["code": "zwei.edit(\(Lua.literal((dir as NSString).appendingPathComponent("init.lua"))))"])
            Core.call("reload")
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: done) } else { done(alert.runModal()) }
    }
}
