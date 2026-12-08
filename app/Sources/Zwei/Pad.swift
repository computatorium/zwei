import AppKit

/// The calculator pad: a native editor whose lines Lua works out; answers sit in a column on the right.
final class PadNode: NSScrollView, Node, NSTextViewDelegate {
    let kind = "pad"
    weak var stage: StageView?
    private let text = PadTextView()
    private var focused = false

    init() {
        super.init(frame: .zero)
        text.isRichText = false
        text.drawsBackground = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.textContainerInset = NSSize(width: 14, height: 14)
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = false
        text.allowsUndo = true
        text.delegate = self
        text.onKey = { [weak self] e in self?.key(e) ?? false }
        documentView = text
        drawsBackground = false
        hasVerticalScroller = true
        scrollerStyle = .overlay
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ n: [String: Any], _ stage: StageView) {
        self.stage = stage
        let t = Theme.current
        let size = max(t.fontSize, 15) + 1
        let font = t.mono ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            : t.fontName.isEmpty ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular) : t.font(size)
        if text.font != font { text.font = font }
        text.textColor = t.text
        text.insertionPointColor = t.accent
        if window?.firstResponder !== text, text.string != n.str("value") { text.string = n.str("value") }
        text.theme = t
        text.answers = n["answers"] as? [[String: Any]] ?? []
        text.apply(spans: Spans.parse(n["spans"] as? [Any] ?? []))
        text.headings()
        if n.bool("focus"), !focused { focus() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, !focused { focus() }
    }

    private func focus() {
        guard window != nil else { return }
        focused = true
        DispatchQueue.main.async { [weak self] in
            guard let self, let w = self.window else { return }
            w.makeFirstResponder(self.text)
        }
    }

    func textDidChange(_ notification: Notification) { stage?.emit(box.id, "change", ["value": text.string]) }

    private func key(_ e: NSEvent) -> Bool {
        let chord = Keys.chord(e)
        if chord == "cmd+enter" {
            guard let a = text.answer(at: text.selectedRange().location) else { return true }
            copy(a.str("plain").isEmpty ? a.str("text") : a.str("plain"))
            return true
        }
        if chord == "shift+cmd+c" {
            copy(text.document(), toast: "Copied pad with answers")
            return true
        }
        return false
    }

    fileprivate func copy(_ s: String, toast: String? = nil) {
        guard !s.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        Toast.show(toast ?? "Copied \(s)")
    }
}

final class PadTextView: SpanTextView {
    var answers: [[String: Any]] = [] { didSet { needsDisplay = true } }
    private var hits: [(NSRect, Int)] = []
    private var flash = -1

    private var reserve: CGFloat { max(120, bounds.width * 0.38) }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let w = max(40, newSize.width - reserve - textContainerInset.width * 2)
        if let tc = textContainer, tc.containerSize.width != w {
            tc.containerSize = NSSize(width: w, height: .greatestFiniteMagnitude)
        }
    }

    /// Where each source line starts, in UTF-16 offsets.
    private func starts() -> [Int] {
        var out = [0]
        let s = string as NSString
        var i = 0
        while i < s.length {
            let r = s.range(of: "\n", range: NSRange(location: i, length: s.length - i))
            if r.location == NSNotFound { break }
            out.append(r.location + 1)
            i = r.location + 1
        }
        return out
    }

    func answer(at location: Int) -> [String: Any]? {
        let line = (starts().lastIndex { $0 <= location }) ?? 0
        guard line < answers.count, !answers[line].str("text").isEmpty else { return nil }
        return answers[line]
    }

    /// The whole pad with answers: `line  = answer`.
    func document() -> String {
        let lines = string.components(separatedBy: "\n")
        return lines.enumerated().map { i, l in
            let a = i < answers.count ? answers[i].str("text") : ""
            return a.isEmpty ? l : "\(l)  = \(a)"
        }.joined(separator: "\n")
    }

    /// `# ` lines in semibold: font attributes only, skipped while composing.
    func headings() {
        guard let storage = textStorage, !hasMarkedText(), let font else { return }
        let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        let s = string as NSString
        let starts = starts()
        storage.beginEditing()
        for (i, a) in starts.enumerated() {
            let end = i + 1 < starts.count ? starts[i + 1] : s.length
            let r = NSRange(location: a, length: end - a)
            let heading = s.substring(with: r).trimmingCharacters(in: .whitespaces).hasPrefix("#")
            let want = heading ? bold : font
            if r.length > 0, (storage.attribute(.font, at: a, effectiveRange: nil) as? NSFont) != want {
                storage.addAttribute(.font, value: want, range: r)
            }
        }
        storage.endEditing()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        hits = []
        guard let lm = layoutManager, let font else { return }
        let starts = starts()
        let n = (string as NSString).length
        let right = bounds.width - textContainerInset.width
        let small = NSFont.monospacedDigitSystemFont(ofSize: max(11, font.pointSize - 3), weight: .regular)
        for (i, a) in answers.enumerated() where i < starts.count {
            let err = a.str("err")
            let shown = err.isEmpty ? a.str("text") : err
            guard !shown.isEmpty else { continue }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: err.isEmpty ? font : small,
                .foregroundColor: err.isEmpty ? (flash == i ? theme.text : theme.accent) : theme.faint,
            ]
            let str = NSAttributedString(string: shown, attributes: attrs)
            let line: NSRect
            if starts[i] < n {
                line = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: starts[i]), effectiveRange: nil)
            } else {
                line = lm.extraLineFragmentRect
            }
            guard line.height > 0 else { continue }
            let size = str.size()
            let w = min(size.width, reserve - 12)
            let box = NSRect(x: right - w, y: line.minY + textContainerOrigin.y + (line.height - size.height) / 2,
                             width: w, height: size.height)
            if box.intersects(dirtyRect) {
                str.draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
            if err.isEmpty { hits.append((box.insetBy(dx: -4, dy: -2), i)) }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let (_, i) = hits.first(where: { $0.0.contains(p) }), i < answers.count {
            let a = answers[i]
            (enclosingScrollView as? PadNode)?.copy(a.str("plain").isEmpty ? a.str("text") : a.str("plain"))
            flash = i
            needsDisplay = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.flash = -1
                self?.needsDisplay = true
            }
            return
        }
        super.mouseDown(with: event)
    }
}
