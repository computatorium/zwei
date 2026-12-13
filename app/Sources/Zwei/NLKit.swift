import AppKit
import NaturalLanguage

enum NLKit {
    static let queue = DispatchQueue(label: "zwei.nl", qos: .utility)
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
    private static let timeCue = try? NSRegularExpression(
        pattern: #"\d\s*(a\.?m|p\.?m)\b|\d:\d\d|\b(noon|midnight|morning|afternoon|evening|tonight|night|now)\b|\bat \d|\bin \d+\s*(s|m|h|sec|min|hour)"#,
        options: [.caseInsensitive])
    private static let mainTagger = NLTagger(tagSchemes: [.lemma])

    static func dates(_ text: String) -> [[String: Any]] {
        guard let d = detector else { return [] }
        let ns = text as NSString
        return d.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let date = m.date else { return nil }
            let s = ns.substring(with: m.range)
            let timed = timeCue?.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
            var r: [String: Any] = ["t": date.timeIntervalSince1970, "text": s, "allday": !timed]
            if m.duration > 0 { r["duration"] = m.duration }
            if let tz = m.timeZone { r["tz"] = tz.identifier }
            return r
        }
    }

    static func lemmas(_ text: String, tagger: NLTagger = mainTagger) -> [String] {
        tagger.string = text
        var out: [String] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lemma,
                             options: [.omitPunctuation, .omitWhitespace]) { tag, r in
            out.append((tag?.rawValue ?? String(text[r])).lowercased())
            return true
        }
        return out
    }

    static func language(_ text: String) -> String? { NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue }

    /// Main thread only (NSSpellChecker).
    static func spell(_ text: String, ignore: [String] = []) -> String? {
        let sc = NSSpellChecker.shared
        let tag = NSSpellChecker.uniqueSpellDocumentTag()
        defer { sc.closeSpellDocument(withTag: tag) }
        if !ignore.isEmpty { sc.setIgnoredWords(ignore, inSpellDocumentWithTag: tag) }
        var out = text as NSString
        var start = 0, changed = false
        while start < out.length {
            let r = sc.checkSpelling(of: out as String, startingAt: start, language: "en", wrap: false,
                                     inSpellDocumentWithTag: tag, wordCount: nil)
            if r.location == NSNotFound || r.length == 0 { break }
            guard let fix = sc.correction(forWordRange: r, in: out as String, language: "en", inSpellDocumentWithTag: tag)
                ?? sc.guesses(forWordRange: r, in: out as String, language: "en", inSpellDocumentWithTag: tag)?.first
            else { start = r.location + r.length; continue }
            out = out.replacingCharacters(in: r, with: fix) as NSString
            start = r.location + (fix as NSString).length
            changed = true
        }
        return changed ? out as String : nil
    }

    // MARK: embeddings

    struct Doc { let id: String; let text: String; let words: [String] }

    private static var sentence: NLEmbedding?
    private static var word: NLEmbedding?
    private static var loaded = false
    private static var vectors: [String: [Float]] = [:]
    private static var corpora: [String: [Doc]] = [:]
    private static var cachePath: String?
    private static var dirty = false
    private static let bgTagger = NLTagger(tagSchemes: [.lemma])
    static let stop: Set<String> = ["the", "a", "an", "my", "me", "to", "of", "be", "is", "what", "how", "much", "make",
                                    "please", "i", "it", "this", "that", "on", "off", "turn", "set", "can", "you", "want",
                                    "would", "like", "do", "get", "go", "for", "with", "in", "at", "all", "and", "or",
                                    "toggle", "show", "open", "start", "stop", "some", "up", "down", "now", "just"]

    private static func load() {
        if loaded { return }
        loaded = true
        sentence = NLEmbedding.sentenceEmbedding(for: .english)
        word = NLEmbedding.wordEmbedding(for: .english)

    }

    /// A sentence vector; only indexed corpus texts are kept and persisted, not queries or ad-hoc candidates.
    private static func vec(_ text: String, keep: Bool = true) -> [Float]? {
        let key = text.lowercased()
        if let v = vectors[key] { return v }
        guard let v = sentence?.vector(for: key) else { return nil }
        let f = v.map(Float.init)
        if keep {
            vectors[key] = f
            dirty = true
        }
        return f
    }

    private static func content(_ text: String) -> [String] {
        lemmas(text, tagger: bgTagger).filter { !stop.contains($0) && $0.count > 1 }
    }

    /// Call on `queue`.
    static func index(_ name: String, _ items: [[String: Any]], cache: String?) -> Int {
        if cachePath == nil, let cache { cachePath = cache; read(cache) }
        load()
        corpora[name] = items.map { it in
            let text = it["text"] as? String ?? ""
            let keys = it["keys"] as? String ?? ""
            return Doc(id: it["id"] as? String ?? text, text: text, words: Array(Set(content(text + " " + keys))))
        }
        for d in corpora[name] ?? [] { _ = vec(d.text) }
        let indexed = Set(corpora.values.flatMap { docs in docs.map { $0.text.lowercased() } })
        if vectors.keys.contains(where: { !indexed.contains($0) }) {
            vectors = vectors.filter { indexed.contains($0.key) }
            dirty = true
        }
        save()
        return corpora[name]?.count ?? 0
    }

    private static func cos(_ a: [Float], _ b: [Float]) -> Float {
        var d: Float = 0, x: Float = 0, y: Float = 0
        for i in 0..<min(a.count, b.count) { d += a[i] * b[i]; x += a[i] * a[i]; y += b[i] * b[i] }
        return d / ((x * y).squareRoot() + 1e-9)
    }

    private static func clamp(_ v: Float) -> Float { max(0, min(1, v)) }

    static func wordScore(_ q: [String], _ doc: [String]) -> Float {
        guard !doc.isEmpty else { return 0 }
        var total: Float = 0, n: Float = 0
        for a in q {
            if doc.contains(a) { total += 1; n += 1; continue }
            guard let w = word, w.contains(a) else { continue }
            var best: Float = 0
            for b in doc where w.contains(b) {
                best = max(best, clamp(Float(1.2 - w.distance(between: a, and: b)) / 0.4))
            }
            total += best
            n += 1
        }
        return n > 0 ? total / n : 0
    }

    /// Call on `queue`. Scores in 0...1, best first.
    static func similar(_ text: String, name: String?, candidates: [[String: Any]]?, k: Int) -> [[String: Any]] {
        guard k > 0 else { return [] }
        load()
        let docs: [Doc]
        if let name, let c = corpora[name] { docs = c } else {
            docs = (candidates ?? []).compactMap { item in
                guard let id = item["id"] as? String, let text = item["text"] as? String else { return nil }
                return Doc(id: id, text: text, words: Array(Set(content(text))))
            }
        }
        let q = content(text)
        let qv = vec(text, keep: false)
        let keep = name != nil && corpora[name ?? ""] != nil
        var out: [(String, Float, Float, Float)] = []
        for d in docs {
            let s = qv.flatMap { a in vec(d.text, keep: keep).map { clamp((cos(a, $0) - 0.45) / 0.4) } } ?? 0
            let w = q.isEmpty ? 0 : wordScore(q, d.words)
            out.append((d.id, 0.45 * s + 0.55 * w + 0.25 * min(s, w), s, w))
        }
        out.sort { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
        return out.prefix(k).map { ["id": $0.0, "score": Double(min(1, $0.1)), "s": Double($0.2), "w": Double($0.3)] }
    }

    // MARK: disk cache

    private static func save() {
        guard dirty, let p = cachePath else { return }
        var data = Data()
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; data.append(Data(bytes: &x, count: 4)) }
        for (k, v) in vectors {
            let b = Data(k.utf8)
            u32(b.count); data.append(b); u32(v.count)
            v.withUnsafeBufferPointer { data.append(Data(buffer: $0)) }
        }
        try? data.write(to: URL(fileURLWithPath: p), options: .atomic)
        dirty = false
    }

    private static func read(_ p: String) {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: p)) else { return }
        var i = 0
        func u32() -> Int? {
            guard i + 4 <= data.count else { return nil }
            let v = data.subdata(in: i..<i + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            i += 4
            return Int(UInt32(littleEndian: v))
        }
        while let n = u32(), i + n <= data.count {
            let key = String(decoding: data.subdata(in: i..<i + n), as: UTF8.self)
            i += n
            guard let dim = u32(), i + dim * 4 <= data.count else { return }
            let v = data.subdata(in: i..<i + dim * 4).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            i += dim * 4
            vectors[key] = v
        }
    }
}
