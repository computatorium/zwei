import SwiftUI

struct SourceRuleField: View {
    let key: String
    let title: String
    let values: [String]
    let commit: ([String]) -> Void
    @State private var editing = false

    var body: some View {
        LabeledContent(title) {
            let summary = values.isEmpty ? (key == "search.order" ? "Relevance" : "None") : "\(values.count) selected"
            Button(summary) { editing = true }
                .accessibilityLabel("Edit \(title)")
                .sheet(isPresented: $editing) {
                    SourceRuleEditor(key: key, title: title, values: values, commit: commit)
                }
        }
    }
}

private struct SourceRuleEditor: View {
    let key: String
    let title: String
    @State var values: [String]
    let commit: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Int?
    @State private var names: [(id: String, title: String)] = []
    @State private var custom = ""
    private var ordered: Bool { key == "search.order" }
    private var details: String {
        switch key {
        case "search.order": "Move sources into priority order. Other results use relevance."
        case "search.hidden": "Hide these sources from main search. Their prefixes stay available."
        default: "Turn off these sources in main search and prefix searches."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Text(details).foregroundStyle(.secondary)
            List(selection: $selected) {
                ForEach(Array(values.enumerated()), id: \.offset) { i, value in
                    let source = names.first { $0.id == value }
                    HStack {
                        Text(source?.title ?? value)
                        Spacer()
                        if let source, source.title != value {
                            Text(value).foregroundStyle(.secondary)
                        }
                    }
                    .tag(i)
                }
            }
            .frame(height: 150)
            .overlay {
                if values.isEmpty { Text(ordered ? "Results use relevance" : "No sources selected").foregroundStyle(.secondary) }
            }
            .onDeleteCommand { remove() }
            HStack {
                Menu("Add Source") {
                    ForEach(names.filter { !contains($0.id) }, id: \.id) { s in
                        Button(s.title == s.id ? s.title : "\(s.title) · \(s.id)") { add(s.id) }
                    }
                }
                .fixedSize()
                Button { remove() } label: { Image(systemName: "minus") }
                    .disabled(selected == nil).accessibilityLabel("Remove Source")
                Spacer()
                if ordered {
                    Button { move(-1) } label: { Image(systemName: "chevron.up") }
                        .keyboardShortcut(.upArrow, modifiers: .option)
                        .disabled((selected ?? 0) <= 0).accessibilityLabel("Move Source Up")
                    Button { move(1) } label: { Image(systemName: "chevron.down") }
                        .keyboardShortcut(.downArrow, modifiers: .option)
                        .disabled((selected ?? values.count) >= values.count - 1).accessibilityLabel("Move Source Down")
                }
            }
            HStack {
                TextField("Custom source name or title", text: $custom)
                    .onSubmit { add(custom) }
                Button("Add") { add(custom) }.disabled(custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || contains(custom))
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Done") { commit(values); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            let rows = Core.call("search.sources") as? [[String: Any]] ?? []
            names = rows.filter { d in
                key == "search.disabled" || (d.bool("root") && (!ordered || !d.bool("fallback")))
            }.map { ($0.str("name"), $0.str("title")) }.sorted {
                if $0.1 == $1.1 { return $0.0 < $1.0 }
                return $0.1.localizedStandardCompare($1.1) == .orderedAscending
            }
        }
    }

    private func contains(_ name: String) -> Bool {
        values.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    private func add(_ name: String) {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !contains(value) else { return }
        values.append(value)
        selected = values.count - 1
        custom = ""
    }

    private func remove() {
        guard let i = selected, values.indices.contains(i) else { return }
        values.remove(at: i)
        selected = values.isEmpty ? nil : min(i, values.count - 1)
    }

    private func move(_ delta: Int) {
        guard let i = selected, values.indices.contains(i), values.indices.contains(i + delta) else { return }
        values.swapAt(i, i + delta)
        selected = i + delta
    }
}

struct SourceChoice {
    let id: String
    let title: String

    static func load() -> [Self] {
        let rows = Core.call("search.sources") as? [[String: Any]] ?? []
        return rows.map { Self(id: $0.str("name"), title: $0.str("title")) }.sorted {
            if $0.title == $1.title { return $0.id < $1.id }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }
}

struct SourceNumberRules: View {
    let key: String
    let title: String
    let values: [String: Any]
    let commit: ([String: Any]) -> Void
    var choices: () -> [SourceChoice] = SourceChoice.load
    @State private var sources: [SourceChoice] = []

    private var weights: Bool { key == "search.weights" }

    private func edit(_ id: String, value: Double?) {
        var updated = Core.dict("config.get", ["key": key])["value"] as? [String: Any] ?? values
        if let value {
            guard value.isFinite else { return }
            if weights { updated[id] = value }
            else if let n = Int(exactly: value) { updated[id] = n }
            else { return }
        } else {
            updated.removeValue(forKey: id)
        }
        commit(updated)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(title) {
                Menu("Add Source") {
                    ForEach(sources.filter { values[$0.id] == nil }, id: \.id) { source in
                        Button(source.title == source.id ? source.title : "\(source.title) · \(source.id)") {
                            edit(source.id, value: 1)
                        }
                    }
                }.fixedSize()
            }
            ForEach(values.keys.sorted(), id: \.self) { id in
                let number = (values[id] as? NSNumber)?.doubleValue ?? Double(values[id] as? String ?? "") ?? 0
                let label = sources.first { $0.id == id }?.title ?? id
                HStack {
                    NumberRow(title: label, value: number, min: 0, max: nil, step: weights ? 0.1 : 1,
                              unit: "", integer: !weights) { edit(id, value: $0) }
                    Button { edit(id, value: nil) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).accessibilityLabel("Remove \(label)")
                }.help(id)
            }
        }
        .onAppear { sources = choices() }
    }
}
