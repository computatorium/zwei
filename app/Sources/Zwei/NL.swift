import Foundation

extension Host {
    static func installNL() {
        on("nl.date") { a in NLKit.dates(a.str("text")) }
        on("nl.lemma") { a in NLKit.lemmas(a.str("text")) }
        on("nl.lang") { a in NLKit.language(a.str("text")) }
        on("nl.spell") { a in
            DispatchQueue.main.async { reply(a, NLKit.spell(a.str("text"), ignore: a["ignore"] as? [String] ?? [])) }
            return nil
        }
        on("nl.index") { a in
            let items = a["items"] as? [[String: Any]] ?? []
            let name = a.str("name"), cache = a["cache"] as? String
            NLKit.queue.async {
                let n = NLKit.index(name, items, cache: cache)
                DispatchQueue.main.async { reply(a, n) }
            }
            return nil
        }
        on("nl.similar") { a in
            let text = a.str("text"), name = a["name"] as? String, cands = a["candidates"] as? [[String: Any]]
            let k = min(1000, max(0, a.int("k", 8)))
            let request = a.bool("interactive") ? NLKit.request() : nil
            NLKit.queue.async {
                let r = NLKit.similar(text, name: name, candidates: cands, k: k, request: request)
                DispatchQueue.main.async { reply(a, r) }
            }
            return nil
        }
    }
}
