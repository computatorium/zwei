import AppKit
import SwiftUI

struct Kind {
    let kind: String
    let title: String
    let icon: String
    let group: String
    let trigger: Bool
    let ports: [String]
    let fields: [[String: Any]]
    let keywords: String
    let summary: String
    let passive: Bool
    let labels: [String: String]
    let dynamic: String
    let disabled: String
    let presets: [[String: Any]]
    let kits: [[String: Any]]

    init(_ d: [String: Any]) {
        kind = d.str("kind")
        title = d.str("title")
        icon = d.str("icon")
        group = d.str("group")
        trigger = d.bool("trigger")
        ports = d["ports"] as? [String] ?? ["out"]
        fields = d.list("fields")
        keywords = d.str("keywords")
        summary = d.str("summary")
        passive = d.bool("passive")
        labels = d["labels"] as? [String: String] ?? [:]
        dynamic = d.str("dynamic")
        disabled = d.str("disabled")
        presets = d.list("presets")
        kits = d.list("kits")
    }

    private static let caseName = try! NSRegularExpression(pattern: "\\{\\s*\"([^\"]+)\"")

    /// Outputs of one node: static ports plus any named by the node's own arguments (cases, actions).
    func ports(_ n: FNode) -> [String] {
        if passive { return [] }
        guard !dynamic.isEmpty, dynamic != "action" else { return ports }
        var out = ports.filter { $0 == "out" }
        if let a = n.args.first(where: { $0.str("key") == dynamic }) {
            var names: [String] = []
            if let list = a["value"] as? [Any] {
                names = list.map { (($0 as? [Any])?.first).map { "\($0)" } ?? "\($0)" }
            } else if let code = a["code"] as? String {
                let ns = code as NSString
                names = Self.caseName.matches(in: code, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
            }
            for p in names where !p.isEmpty && !out.contains(p) { out.append(p) }
        }
        for p in ports where !out.contains(p) { out.append(p) }
        return out
    }

    func label(_ p: String) -> String { labels[p] ?? (p == "no" ? "else" : p) }
}

/// A toolbox row: a block kind, or a preset of one with arguments filled in.
struct Entry {
    let kind: String
    let title: String
    let icon: String
    let group: String
    let sub: String
    let summary: String
    let disabled: String
    let args: [[String: Any]]?
    private let haystack: String

    init(_ k: Kind) {
        kind = k.kind; title = k.title; icon = k.icon; group = k.group; sub = ""; summary = k.summary
        disabled = k.disabled; args = nil
        haystack = [k.title, k.kind, k.keywords, k.group].joined(separator: " ").lowercased()
    }

    init(_ k: Kind, preset p: [String: Any]) {
        kind = k.kind; title = p.str("title"); icon = p.str("icon").isEmpty ? k.icon : p.str("icon")
        group = p.str("group").isEmpty ? k.group : p.str("group"); sub = p.str("sub"); summary = p.str("summary")
        disabled = p.str("disabled").isEmpty ? k.disabled : p.str("disabled"); args = p.list("args")
        haystack = [title, k.kind, p.str("keywords"), sub, k.title, group].joined(separator: " ").lowercased()
    }

    func matches(_ words: [Substring]) -> Bool { words.allSatisfy { haystack.contains($0) } }
}

struct FNode {
    var id: String
    var kind: String
    var args: [[String: Any]]
    var comment: String
    var pos: CGPoint
}

struct FWire: Equatable {
    var from: String
    var port: String
    var to: String
    var tension: CGFloat = 1
    var points: [CGPoint] = []
}

struct Graph {
    var meta: [String: Any] = [:]
    var computedMeta = false
    var module = "flow"
    var v = "f"
    var nodes: [FNode] = []
    var wires: [FWire] = []
    var code: [[String: Any]] = []

    init() {}

    init(_ d: [String: Any]) {
        meta = d.dict("meta")
        computedMeta = d.bool("computedMeta")
        module = d.str("module").isEmpty ? "flow" : d.str("module")
        v = d.str("var").isEmpty ? "f" : d.str("var")
        code = d.list("code")
        nodes = d.list("nodes").enumerated().map { i, n in
            let p = n["pos"] as? [NSNumber]
            let pos = p.map { CGPoint(x: $0[0].doubleValue, y: $0[1].doubleValue) } ?? CGPoint(x: 80 + Double(i % 4) * 260, y: 100 + Double(i / 4) * 140)
            return FNode(id: n.str("id"), kind: n.str("kind"), args: n.list("args"), comment: n.str("comment"), pos: pos)
        }
        wires = d.list("wires").map { w in
            FWire(from: w.str("from"), port: w.str("port"), to: w.str("to"), tension: CGFloat(w.num("tension", 1)),
                  points: (w["points"] as? [[NSNumber]] ?? []).map { CGPoint(x: $0[0].doubleValue, y: $0[1].doubleValue) })
        }
    }

    func json() -> [String: Any] {
        ["meta": meta, "computedMeta": computedMeta, "module": module, "var": v, "code": code,
         "nodes": nodes.map { ["id": $0.id, "kind": $0.kind, "args": $0.args, "comment": $0.comment, "pos": [$0.pos.x, $0.pos.y]] },
         "wires": wires.map { ["from": $0.from, "port": $0.port, "to": $0.to, "tension": $0.tension, "points": $0.points.map { [$0.x, $0.y] }] }]
    }

    func node(_ id: String) -> FNode? { nodes.first { $0.id == id } }
}

final class CodeView: LuaSemanticTextView {
    private static let rules: [(NSRegularExpression, NSColor)] = [
        ("\\b[0-9]+(\\.[0-9]+)?\\b", NSColor.systemOrange),
        ("\\b[a-z_]+(?=\\s*[{(])", NSColor.systemTeal),
        ("\"(\\\\.|[^\"\\\\])*\"|'(\\\\.|[^'\\\\])*'|\\[(=*)\\[[\\s\\S]*?\\]\\3\\]", NSColor.systemGreen),
        ("--\\[(=*)\\[[\\s\\S]*?\\]\\1\\]|--[^\\n]*", NSColor.tertiaryLabelColor),
    ].compactMap { p, c in (try? NSRegularExpression(pattern: p)).map { ($0, c) } }
    private static let words = try! NSRegularExpression(pattern: "\\b[a-z]+\\b")

    private static let keywords: Set<String> = ["and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto", "if", "in",
                                                "local", "nil", "not", "or", "repeat", "return", "then", "true", "until", "while"]

    convenience init() {
        self.init(frame: .zero)
        isRichText = false
        font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        allowsUndo = true
        textContainerInset = NSSize(width: 14, height: 14)
        isVerticallyResizable = true
        autoresizingMask = [.width]
        drawsBackground = false
    }

    func setSource(_ s: String) {
        guard !s.utf16.elementsEqual(string.utf16) else { return }
        let sel = selectedRanges
        string = s
        let len = (s as NSString).length
        let kept: [NSValue] = sel.compactMap {
            let r = $0.rangeValue
            guard r.location <= len else { return nil }
            return NSValue(range: NSRange(location: r.location, length: min(r.length, len - r.location)))
        }
        selectedRanges = kept.isEmpty ? [NSValue(range: NSRange(location: len, length: 0))] : kept
        highlight()
        updateLuaAnalysis()
    }

    func highlight() {
        guard let ts = textStorage else { return }
        let s = string as NSString
        guard s.length <= LuaSemantic.maxSourceLength else { return }
        let full = NSRange(location: 0, length: s.length)
        ts.beginEditing()
        ts.setAttributes([.font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular), .foregroundColor: NSColor.labelColor], range: full)
        for (re, color) in Self.rules {
            for m in re.matches(in: string, range: full) { ts.addAttribute(.foregroundColor, value: color, range: m.range) }
        }
        do {
            let re = Self.words
            for m in re.matches(in: string, range: full) where Self.keywords.contains(s.substring(with: m.range)) {
                if ts.attribute(.foregroundColor, at: m.range.location, effectiveRange: nil) as? NSColor == NSColor.labelColor {
                    ts.addAttributes([.foregroundColor: NSColor.systemPink, .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .semibold)], range: m.range)
                }
            }
        }
        ts.endEditing()
    }
}

final class InspectorModel: ObservableObject {
    weak var editor: FlowEditor?
    @Published var id: String?
    @Published var focusName = false
    @Published var tick = 0

    var flush: [() -> Void] = []

    func select(_ id: String?) {
        let pending = flush
        flush = []
        pending.forEach { $0() }
        self.id = id
        tick += 1
    }

    func refresh() { tick += 1 }

    var node: FNode? { id.flatMap { editor?.graph.node($0) } }
    var kind: Kind? { node.flatMap { editor?.kinds[$0.kind] } }

    /// `zwei.kit.<kit>.<action>` from an App Action node.
    static func action(_ n: FNode) -> (String, String)? {
        guard let c = n.args.first(where: { $0["key"] == nil })?["code"] as? String else { return nil }
        let p = c.split(separator: ".").map(String.init)
        guard p.count == 4, p[0] == "zwei", p[1] == "kit" else { return nil }
        return (p[2], p[3])
    }

    /// Fields of the selected node: the kind's, plus an App Action's typed parameters.
    var fields: [[String: Any]] {
        guard let k = kind else { return [] }
        guard k.dynamic == "action", let n = node, let (kit, act) = Self.action(n),
              let a = k.kits.first(where: { $0.str("name") == kit })?.list("actions").first(where: { $0.str("name") == act })
        else { return k.fields }
        var out = k.fields
        for p in a.list("params") {
            var f: [String: Any] = ["name": p.str("name"), "title": p.str("title"), "key": p.str("name"), "hint": p.str("hint")]
            switch p.str("type") {
            case "bool": f["default"] = p["default"] ?? false
            case "enum":
                let cs = p["choices"] as? [String] ?? []
                f["choices"] = p.bool("optional") ? [""] + cs : cs
                f["default"] = p["default"] ?? (p.bool("optional") ? "" : cs.first ?? "")
            case "number": f["default"] = p["default"] ?? 0; f["type"] = "number"
            case "file": f["default"] = p["default"] ?? ""; f["type"] = "path"
            default: f["default"] = p["default"].map { "\($0)" } ?? ""
            }
            out.append(f)
        }
        return out
    }

    func arg(_ i: Int) -> [String: Any]? {
        let fs = fields
        guard let n = node, let f = fs[safe: i] else { return nil }
        if let key = f["key"] as? String { return n.args.first { $0.str("key") == key } }
        var pos = -1
        for a in n.args where a["key"] == nil {
            pos += 1
            if pos == fs.prefix(i + 1).filter({ $0["key"] == nil }).count - 1 { return a }
        }
        return nil
    }

    /// Switch an App Action node to another action, keeping only that action's preset arguments.
    func setAction(kit: String, action: String) {
        guard let id, let k = kind else { return }
        let code = "zwei.kit.\(kit).\(action)"
        let args = k.presets.first { ($0.list("args").first?["code"] as? String) == code }?.list("args") ?? [["code": code]]
        editor?.change { g in
            guard let ni = g.nodes.firstIndex(where: { $0.id == id }) else { return }
            g.nodes[ni].args = args
        }
    }

    func set(_ i: Int, value: Any?, code: String? = nil) {
        let fs = fields
        guard let id, let f = fs[safe: i] else { return }
        if let a = arg(i) {
            if let code, a.str("code") == code { return }
            if code == nil, let value, "\(a["value"] ?? "")" == "\(value)", a["code"] == nil { return }
        }
        let positional = fs.prefix(i + 1).filter { $0["key"] == nil }.count
        editor?.change { g in
            guard let ni = g.nodes.firstIndex(where: { $0.id == id }) else { return }
            var args = g.nodes[ni].args
            var entry: [String: Any] = [:]
            if let key = f["key"] as? String { entry["key"] = key }
            if let code { entry["code"] = code } else { entry["value"] = value ?? NSNull() }
            if let key = f["key"] as? String {
                let empty = code == nil && ((value as? String) == "" || (value as? [Any])?.isEmpty == true || (value as? [String: Any])?.isEmpty == true)
                if empty {
                    args.removeAll { $0.str("key") == key }
                } else if let at = args.firstIndex(where: { $0.str("key") == key }) { args[at] = entry } else { args.append(entry) }
            } else {
                var seen = 0
                var placed = false
                for (k, a) in args.enumerated() where a["key"] == nil {
                    seen += 1
                    if seen == positional { args[k] = entry; placed = true; break }
                }
                if !placed {
                    let insertAt = args.firstIndex { $0["key"] != nil } ?? args.count
                    args.insert(entry, at: insertAt)
                }
            }
            g.nodes[ni].args = args
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

struct InspectorView: View {
    @ObservedObject var model: InspectorModel

    var body: some View {
        let _ = model.tick
        Form {
            if let node = model.node, let kind = model.kind {
                let fields = model.fields
                Section {
                    NameField(model: model, id: node.id)
                    ForEach(fields.indices, id: \.self) { i in
                        if fields[i].str("type") == "action" {
                            ActionRow(model: model, kind: kind, node: node)
                        } else {
                            FieldRow(model: model, index: i, field: fields[i], arg: model.arg(i))
                                .id("\(node.id).\(fields[i].str("key"))\(i)")
                        }
                    }
                } header: {
                    Text(kind.title)
                } footer: {
                    if !kind.summary.isEmpty { Text(kind.summary).font(.caption).foregroundStyle(.secondary) }
                }
            } else if let g = model.editor?.graph {
                Section("Workflow") {
                    MetaField(model: model, title: "Name", key: "name", value: g.meta.str("name"))
                    MetaField(model: model, title: "Icon", key: "icon", value: g.meta.str("icon"))
                }
                Section("Nodes") {
                    LabeledContent("Count") { Text("\(g.nodes.count)") }
                    LabeledContent("Wires") { Text("\(g.wires.count)") }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

struct NameField: View {
    @ObservedObject var model: InspectorModel
    let id: String
    @State private var text = ""

    var body: some View {
        TextField("Name", text: $text)
            .onAppear { text = id }
            .onChange(of: id) { _, v in text = v }
            .onSubmit { model.editor?.rename(id, text) }
    }
}

struct MetaField: View {
    @ObservedObject var model: InspectorModel
    let title: String
    let key: String
    let value: String
    @State private var text = ""

    var body: some View {
        TextField(title, text: $text)
            .onAppear { text = value }
            .onSubmit { model.editor?.editMetadata(key, text) }
    }
}

struct ActionRow: View {
    @ObservedObject var model: InspectorModel
    let kind: Kind
    let node: FNode

    var body: some View {
        let cur = InspectorModel.action(node)
        let kit = kind.kits.first { $0.str("name") == cur?.0 }
        VStack(alignment: .leading, spacing: 6) {
            Picker("App", selection: Binding(get: { cur?.0 ?? "" }, set: { k in
                if let a = kind.kits.first(where: { $0.str("name") == k })?.list("actions").first { model.setAction(kit: k, action: a.str("name")) }
            })) {
                if cur == nil { Text("Choose…").tag("") }
                ForEach(kind.kits.indices, id: \.self) { i in
                    let k = kind.kits[i]
                    Text(k.bool("available") ? k.str("title") : "\(k.str("title")) — \(k.str("reason"))").tag(k.str("name"))
                }
            }
            if let kit {
                Picker("Action", selection: Binding(get: { cur?.1 ?? "" }, set: { model.setAction(kit: kit.str("name"), action: $0) })) {
                    ForEach(kit.list("actions").indices, id: \.self) { i in
                        let a = kit.list("actions")[i]
                        Text(a.str("title")).tag(a.str("name"))
                    }
                }
                if !kit.bool("available") {
                    Label(kit.str("reason"), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                if let a = kit.list("actions").first(where: { $0.str("name") == cur?.1 }), !a.str("summary").isEmpty {
                    Text(a.str("summary")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

enum Suggestions {
    nonisolated(unsafe) static var cache: [String: [String]] = [:]

    static func list(_ name: String) -> [String] {
        if let hit = cache[name] { return hit }
        let out = Core.call("flow.suggest", ["name": name]) as? [String] ?? []
        cache[name] = out
        return out
    }
}

struct FieldRow: View {
    @ObservedObject var model: InspectorModel
    let index: Int
    let field: [String: Any]
    let arg: [String: Any]?
    @State private var text = ""
    @State private var code = false
    @State private var suggestions: [String] = []

    private var type: String { field.str("type") }
    private var title: String {
        let t = field.str("title")
        return t.isEmpty ? field.str("name").replacingOccurrences(of: "_", with: " ").capitalized : t
    }
    private var multiline: Bool { ["code", "text", "list", "cases", "map"].contains(type) }
    private var isBool: Bool {
        field["default"] is Bool || (field["default"] as? NSNumber).map({ CFGetTypeID($0) == CFBooleanGetTypeID() }) == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).foregroundStyle(.secondary).font(.callout)
                Spacer()
                if !suggestions.isEmpty && !code {
                    Menu {
                        ForEach(suggestions.prefix(400), id: \.self) { s in Button(s) { text = s; commit() } }
                    } label: { Image(systemName: "chevron.up.chevron.down") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .help("Suggestions")
                }
                if (type == "path" || type == "folder") && !code {
                    Button { choose() } label: { Image(systemName: "folder") }.buttonStyle(.borderless).help("Choose…")
                }
                Button { toggleCode() } label: {
                    Text("fx").font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(code ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help("Lua expression")
            }
            if code || multiline {
                TextEditor(text: $text)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(minHeight: type == "list" || type == "map" || type == "cases" ? 44 : 60, maxHeight: 160)
                    .scrollContentBackground(.hidden)
                    .onChange(of: text) { _, _ in commitLater() }
                if !code, let hint = placeholder { Text(hint).font(.caption2).foregroundStyle(.tertiary) }
            } else if let choices = field["choices"] as? [String] {
                Picker("", selection: Binding(get: { text }, set: { text = $0; commit() })) {
                    ForEach(choices, id: \.self) { Text($0.isEmpty ? "—" : $0).tag($0) }
                }.labelsHidden()
            } else if isBool {
                Toggle(title, isOn: Binding(get: { text == "true" }, set: { text = $0 ? "true" : "false"; commit() })).labelsHidden()
            } else {
                TextField(field.str("hint"), text: $text)
                    .font(type == "expr" ? .system(size: 12, design: .monospaced) : .body)
                    .onSubmit(commit)
            }
        }
        .onAppear(perform: load)
        .onChange(of: model.id) { _, _ in load() }
    }

    private var placeholder: String? {
        switch type {
        case "list": return "One per line" + (field.str("hint").isEmpty ? "" : " · " + field.str("hint"))
        case "cases": return "name: test, one per line"
        case "map": return "Key: value, one per line"
        default: return nil
        }
    }

    private func show(_ v: Any) -> String {
        switch type {
        case "list": return (v as? [Any])?.map { "\($0)" }.joined(separator: "\n") ?? "\(v)"
        case "cases": return (v as? [[Any]])?.map { $0.map { "\($0)" }.joined(separator: ": ") }.joined(separator: "\n") ?? "\(v)"
        case "map":
            guard let d = v as? [String: Any] else { return (v as? [Any])?.isEmpty == true ? "" : "\(v)" }
            return d.keys.sorted().map { "\($0): \(d[$0]!)" }.joined(separator: "\n")
        default:
            if let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            return "\(v)"
        }
    }

    private func parsed() -> Any {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        func pair(_ l: String) -> [String] {
            guard let r = l.range(of: ":") else { return [l, ""] }
            return [String(l[..<r.lowerBound]).trimmingCharacters(in: .whitespaces), String(l[r.upperBound...]).trimmingCharacters(in: .whitespaces)]
        }
        switch type {
        case "list": return lines
        case "cases": return lines.map(pair)
        case "map":
            var d: [String: Any] = [:]
            for l in lines { let p = pair(l); d[p[0]] = p[1] }
            return d
        default: return text
        }
    }

    private func load() {
        if let name = field["suggest"] as? String {
            suggestions = Suggestions.list(name)
        } else if type == "app" {
            suggestions = Suggestions.list("apps")
        } else {
            suggestions = []
        }
        if let c = arg?["code"] as? String {
            code = type != "code"
            text = c
        } else if let v = arg?["value"] {
            code = false
            text = show(v)
        } else {
            code = false
            text = field["default"].map { show($0) } ?? ""
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = type != "folder"
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let home = NSHomeDirectory()
        text = url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
        commit()
    }

    private func toggleCode() {
        code.toggle()
        commit()
    }

    @State private var work: DispatchWorkItem?

    private func commitLater() {
        work?.cancel()
        let target = model.id
        let w = DispatchWorkItem { if model.id == target { commit() } }
        work = w
        model.flush.append { w.perform() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    private func commit() {
        if code || type == "code" {
            model.set(index, value: nil, code: text)
            return
        }
        if ["list", "cases", "map"].contains(type) {
            model.set(index, value: parsed())
            return
        }
        let def = field["default"]
        var value: Any = text
        if def is NSNumber || type == "number", let n = Double(text) {
            value = isBool ? (text == "true") as Any : (n.rounded() == n && abs(n) < 1e15 ? Int(n) as Any : n as Any)
        } else if isBool {
            value = text == "true"
        }
        model.set(index, value: value)
    }
}

final class Banner: NSView {
    private let glass = HoverGlass()
    private let icon = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Error") ?? NSImage())
    private let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        glass.cornerRadius = 18
        icon.contentTintColor = .systemRed
        icon.symbolConfiguration = .init(pointSize: 13, weight: .semibold)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        let stack = NSStackView(views: [icon, label])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 16)
        glass.contentView = stack
        addSubview(glass)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        glass.frame = bounds
    }

    var message: String? {
        didSet {
            label.stringValue = message ?? ""
            toolTip = message
            setAccessibilityLabel(message)
            isHidden = (message ?? "").isEmpty
            superview?.needsLayout = true
        }
    }

    func place(in r: NSRect) {
        let w = min(r.width - 32, label.fittingSize.width + 58)
        frame = NSRect(x: (r.midX - w / 2).rounded(), y: r.minY + 16, width: max(0, w), height: 36)
    }
}

final class CodePane: NSView {
    let banner = Banner()
    var scroll: NSScrollView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let scroll { addSubview(scroll, positioned: .below, relativeTo: banner) }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(banner)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        scroll?.frame = bounds
        banner.place(in: bounds)
    }
}
