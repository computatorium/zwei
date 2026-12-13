import AppKit
import AVFoundation
import AVKit
import Quartz
import UniformTypeIdentifiers

final class PreviewHeader: DrawnView {
    static func drawDivider(in bounds: NSRect, previewLeft: Bool, theme: Theme = .current) {
        theme.hair.setFill()
        NSRect(x: previewLeft ? bounds.maxX.rounded() - 1 : bounds.minX.rounded(), y: bounds.minY,
               width: 1, height: bounds.height).fill(using: .sourceOver)
    }

    var spec: Spec? { didSet {
        needsDisplay = true
        toolTip = spec.flatMap { s in
            guard s.header else { return nil }
            return ([s.title, s.subtitle] + s.meta.map { $0.0 + "  " + $0.1 }).filter { !$0.isEmpty }.joined(separator: "\n")
        }
    } }
    var theme: Theme? { didSet { needsDisplay = true } }
    var rows = 8
    override var isFlipped: Bool { true }
    var iconRect: NSRect { NSRect(x: 16, y: 14, width: 36, height: 36) }

    var height: CGFloat {
        guard let s = spec, s.header else { return 0 }
        let n = min(s.meta.count, rows)
        return 14 + 36 + (n > 0 ? 10 + CGFloat(n) * 17 : 0) + 12
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let s = spec, s.header else { return }
        let t = theme ?? Theme.of(window)
        let w = bounds.width
        s.icon?.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        let tx: CGFloat = s.icon == nil ? 16 : 62
        guard w > tx + 16 else { return }
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingMiddle
        NSAttributedString(string: s.title, attributes: [.font: t.font(13, .semibold), .foregroundColor: t.text, .paragraphStyle: para])
            .draw(with: NSRect(x: tx, y: 15, width: w - tx - 16, height: 18), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        let tail = NSMutableParagraphStyle()
        tail.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: s.subtitle, attributes: [.font: t.font(11), .foregroundColor: t.dim, .paragraphStyle: tail])
            .draw(with: NSRect(x: tx, y: 33, width: w - tx - 16, height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        let meta = s.meta.prefix(rows)
        guard !meta.isEmpty else { return }
        let keyFont = t.font(11), valFont = t.font(11)
        let kw = min(w * 0.36, (meta.map { ($0.0 as NSString).size(withAttributes: [.font: keyFont]).width }.max() ?? 60) + 4)
        let right = NSMutableParagraphStyle()
        right.alignment = .right
        right.lineBreakMode = .byTruncatingTail
        var y: CGFloat = 60
        for (k, v) in meta {
            NSAttributedString(string: k, attributes: [.font: keyFont, .foregroundColor: t.dim, .paragraphStyle: right])
                .draw(with: NSRect(x: 16, y: y, width: kw, height: 15), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            NSAttributedString(string: v.replacingOccurrences(of: "\n", with: " "), attributes: [.font: valFont, .foregroundColor: t.text, .paragraphStyle: tail])
                .draw(with: NSRect(x: 16 + kw + 8, y: y, width: w - kw - 40, height: 15), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            y += 17
        }
    }
}

final class Gutter: NSRulerView {
    var starts: [Int] = [0]
    var font = UI.digits(Theme.current.font(10))

    func set(_ text: String) {
        var s = [0]
        var i = 0
        for c in text.utf16 {
            i += 1
            if c == 10 { s.append(i) }
        }
        starts = s
        let digits = max(2, String(s.count).count)
        ruleThickness = CGFloat(digits) * 7 + 16
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) { drawHashMarksAndLabels(in: dirtyRect) }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv = clientView as? NSTextView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        let vis = tv.visibleRect
        let length = tv.textStorage?.length ?? 0
        guard length > 0 else { return }
        let glyphs = lm.glyphRange(forBoundingRect: vis, in: tc)
        guard glyphs.location != NSNotFound, glyphs.length > 0 else { return }
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        guard chars.location != NSNotFound else { return }
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= chars.location { lo = mid } else { hi = mid - 1 }
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.of(window).faint]
        let inset = tv.textContainerOrigin.y
        let end = NSMaxRange(chars)
        var line = lo
        while line < starts.count && starts[line] < min(end, length) {
            let ci = starts[line]
            let gi = lm.glyphIndexForCharacter(at: ci)
            guard gi < NSMaxRange(glyphs) else { break }
            let r = lm.lineFragmentRect(forGlyphAt: gi, effectiveRange: nil)
            let y = r.minY + inset - vis.minY
            let s = NSAttributedString(string: "\(line + 1)", attributes: attrs)
            let sz = s.size()
            s.draw(at: NSPoint(x: (ruleThickness - sz.width - UI.Space.s).rounded(), y: (y + (r.height - sz.height) / 2).rounded() - 1))
            line += 1
        }
    }
}

final class Grid: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private final class Cell: NSTableCellView {
        var retryIcon = false
    }

    let table = NSTableView()
    var rows: [[String]] = []
    var list: [ListRow] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        table.style = .plain
        table.backgroundColor = .clear
        table.usesAlternatingRowBackgroundColors = false
        table.gridStyleMask = []
        table.intercellSpacing = NSSize(width: 8, height: 2)
        table.rowHeight = 18
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.allowsColumnReordering = false
        table.focusRingType = .none
        documentView = table
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        scrollerStyle = .overlay
        autohidesScrollers = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ columns: [String], _ rows: [[String]], list: [ListRow] = [], header: Bool = true) {
        for c in table.tableColumns { table.removeTableColumn(c) }
        self.rows = rows
        self.list = list
        table.headerView = header ? NSTableHeaderView() : nil
        let font = Theme.of(window).font(11)
        for (i, name) in columns.enumerated() {
            let c = NSTableColumn(identifier: .init("\(i)"))
            c.title = name
            let sample = rows.prefix(60).map { i < $0.count ? $0[i] : "" } + [name]
            let w = sample.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 60
            c.width = min(max(40, w + (i == 0 && !list.isEmpty ? 30 : 12)), 360)
            c.minWidth = 30
            if i == columns.count - 1 && columns.count > 1 { c.headerCell.alignment = .left }
            table.addTableColumn(c)
        }
        table.deselectAll(nil)
        table.reloadData()
        if !rows.isEmpty { table.scrollRowToVisible(0) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let col = Int(tableColumn?.identifier.rawValue ?? "0") ?? 0
        let id = NSUserInterfaceItemIdentifier("cell\(col == 0 && !list.isEmpty ? "i" : "")")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? Cell ?? {
            let c = Cell()
            c.identifier = id
            let t = NSTextField(labelWithString: "")
            t.font = Theme.of(window).font(UI.Size.caption)
            t.lineBreakMode = .byTruncatingMiddle
            t.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(t)
            c.textField = t
            var lead = t.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2)
            if id.rawValue.hasSuffix("i") {
                let iv = NSImageView()
                iv.translatesAutoresizingMaskIntoConstraints = false
                c.addSubview(iv)
                c.imageView = iv
                NSLayoutConstraint.activate([iv.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2), iv.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                                             iv.widthAnchor.constraint(equalToConstant: 16), iv.heightAnchor.constraint(equalToConstant: 16)])
                lead = t.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6)
            }
            NSLayoutConstraint.activate([lead, t.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -2), t.centerYAnchor.constraint(equalTo: c.centerYAnchor)])
            return c
        }()
        let r = rows[row]
        cell.textField?.stringValue = col < r.count ? r[col] : ""
        cell.toolTip = list.indices.contains(row) ? list[row].hint ?? cell.textField?.stringValue : cell.textField?.stringValue
        cell.textField?.alignment = col == 1 && !list.isEmpty ? .right : .left
        cell.textField?.textColor = col == 0 ? Theme.of(window).text : Theme.of(window).dim
        if col == 0, list.indices.contains(row) {
            setIcon(cell, row: row)
        }
        return cell
    }

    private func setIcon(_ cell: Cell, row: Int) {
        let item = list[row]
        cell.textField?.tag = row
        guard let path = item.path else {
            cell.retryIcon = false
            cell.imageView?.image = item.icon
            return
        }
        cell.retryIcon = !Icons.resolve("file:" + path, size: 16, fallback: "doc") { [weak cell, weak self] image in
            guard let self, cell?.textField?.tag == row, self.list.indices.contains(row), self.list[row].path == path else { return }
            cell?.imageView?.image = image
        }
    }

    func retryIcons() {
        guard !isHidden, !list.isEmpty else { return }
        table.enumerateAvailableRowViews { _, row in
            guard self.list.indices.contains(row),
                  let cell = self.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? Cell, cell.retryIcon else { return }
            self.setIcon(cell, row: row)
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { true }
}

final class MediaView: NSView {
    let poster = NSImageView()
    let button = NSButton()
    private var player: AVPlayer?
    private var playerView: AVPlayerView?
    private var url: URL?
    private var video = false
    private var end: Any?

    override init(frame: NSRect) {
        super.init(frame: frame)
        poster.imageScaling = .scaleProportionallyUpOrDown
        poster.wantsLayer = true
        poster.layer?.cornerRadius = UI.Radius.control
        poster.layer?.masksToBounds = true
        button.bezelStyle = .circular
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(toggle)
        addSubview(poster)
        addSubview(button)
        setIcon(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { if let end { NotificationCenter.default.removeObserver(end) } }

    private func setIcon(_ playing: Bool) {
        let cfg = NSImage.SymbolConfiguration(pointSize: 40, weight: .regular).applying(.init(paletteColors: [.white, NSColor.black.withAlphaComponent(0.45)]))
        button.image = NSImage(systemSymbolName: playing ? "pause.circle.fill" : "play.circle.fill", accessibilityDescription: playing ? "Pause" : "Play")?.withSymbolConfiguration(cfg)
        button.toolTip = playing ? "Pause" : "Play"
        button.setAccessibilityLabel(button.toolTip)
    }

    func show(_ url: URL, poster img: NSImage?, video: Bool) {
        stop()
        self.url = url
        self.video = video
        let fallback = NSImage(systemSymbolName: video ? "film" : "music.note", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 64, weight: .light).applying(.init(hierarchicalColor: Theme.of(window).faint)))
        poster.image = img ?? fallback
        poster.imageScaling = img == nil ? .scaleNone : .scaleProportionallyUpOrDown
        button.isHidden = false
        needsLayout = true
    }

    @objc private func toggle() {
        if let p = player {
            if p.timeControlStatus == .playing { p.pause(); setIcon(false) } else { p.play(); setIcon(true) }
            if video { button.isHidden = p.timeControlStatus == .playing }
            return
        }
        guard let url else { return }
        let p = AVPlayer(url: url)
        player = p
        end = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: p.currentItem, queue: .main) { [weak self] _ in
            p.seek(to: .zero)
            self?.setIcon(false)
            self?.button.isHidden = false
        }
        if video {
            let v = AVPlayerView()
            v.controlsStyle = .floating
            v.player = p
            v.frame = poster.frame
            addSubview(v, positioned: .below, relativeTo: button)
            playerView = v
            poster.isHidden = true
            button.isHidden = true
        }
        p.play()
        setIcon(true)
    }

    func stop() {
        if let end { NotificationCenter.default.removeObserver(end) }
        end = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        playerView?.player = nil
        playerView?.removeFromSuperview()
        playerView = nil
        poster.isHidden = false
        setIcon(false)
    }

    override func layout() {
        super.layout()
        // insetBy on a smaller rect gives the null rect, whose infinite origin AutoLayout rejects.
        guard bounds.width > UI.Space.l * 2, bounds.height > UI.Space.m * 2 else { return }
        let r = bounds.insetBy(dx: UI.Space.l, dy: UI.Space.m)
        if let img = poster.image, poster.imageScaling != .scaleNone, img.size.width > 0 {
            let s = min(r.width / img.size.width, r.height / img.size.height)
            let w = img.size.width * s, h = img.size.height * s
            poster.frame = snap(NSRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h))
        } else {
            poster.frame = r
        }
        playerView?.frame = poster.frame.width > 40 ? poster.frame : r
        button.frame = snap(NSRect(x: poster.frame.midX - 28, y: poster.frame.midY - 28, width: 56, height: 56))
    }
}

private final class PreviewTextView: NSTextView {
    var tracking: ((Bool) -> Void)?

    override func mouseDown(with event: NSEvent) {
        tracking?(true)
        defer { tracking?(false) }
        super.mouseDown(with: event)
    }
}

final class PreviewView: DrawnView {
    private var token = UUID()
    private let header = PreviewHeader()
    private let codeScroll = NSScrollView()
    private let code = PreviewTextView(usingTextLayoutManager: false)
    private let gutter: Gutter
    private let proseScroll = NSScrollView()
    private let prose = PreviewTextView(usingTextLayoutManager: false)
    private let image = NSImageView()
    private let grid = Grid()
    private let media = MediaView()
    private var quick: QLPreviewView?
    private var current = ""
    private var requestedFallback: [String: Any]?
    private var requested: Any?
    private var body = "none"
    private var loading: Operation?
    private var trackingDepth = 0
    private var pendingUpdate: (() -> Void)?
    private var pendingRender: ((PreviewView) -> Void)?
    private var dragFile: String?
    private var fallbackIcon: String?

    func refreshIcon() {
        if !isHidden { grid.retryIcons() }
        guard let fallbackIcon, let spec = header.spec,
              let image = Icons.cached(fallbackIcon, size: 36), image !== spec.icon else { return }
        spec.icon = image
        header.needsDisplay = true
    }

    func dragSource(at point: NSPoint) -> String? {
        guard !isHidden, let dragFile else { return nil }
        if header.frame.contains(point) {
            let hit = header.convert(header.iconRect, to: self).insetBy(dx: -6, dy: -6).contains(point)
            return hit || body == "none" ? dragFile : nil
        }
        if body == "image", image.frame.contains(point) { return dragFile }
        if body == "quick" { return dragFile }
        if body == "media" {
            let hit = convert(point, to: media)
            if media.poster.frame.contains(hit), !media.button.frame.contains(hit) { return dragFile }
        }
        return nil
    }

    override init(frame: NSRect) {
        gutter = Gutter(scrollView: codeScroll, orientation: .verticalRuler)
        super.init(frame: frame)
        isHidden = true
        let extent = CGFloat(FileInfo.codeLimit) * 32
        let maximum = NSSize(width: extent, height: extent)
        for (sv, tv) in [(codeScroll, code), (proseScroll, prose)] {
            tv.tracking = { [weak self] active in self?.trackText(active) }
            tv.isEditable = false
            tv.isSelectable = true
            tv.drawsBackground = false
            tv.isVerticallyResizable = true
            tv.isRichText = true
            tv.maxSize = maximum
            if let container = tv.textContainer {
                container.containerSize = NSSize(width: min(extent, container.containerSize.width), height: extent)
            }
            tv.layoutManager?.allowsNonContiguousLayout = true
            sv.documentView = tv
            sv.drawsBackground = false
            sv.hasVerticalScroller = true
            sv.scrollerStyle = .overlay
            sv.autohidesScrollers = true
            addSubview(sv)
        }
        code.textContainerInset = NSSize(width: UI.Space.s, height: UI.Space.s + 2)
        code.isHorizontallyResizable = true
        code.textContainer?.widthTracksTextView = false
        code.textContainer?.containerSize = maximum
        codeScroll.hasHorizontalScroller = true
        codeScroll.drawsBackground = true
        codeScroll.backgroundColor = Syntax.codeBg(Theme.of(window))
        codeScroll.wantsLayer = true
        codeScroll.layer?.cornerRadius = UI.Radius.tile
        codeScroll.layer?.cornerCurve = .continuous
        codeScroll.layer?.masksToBounds = true
        codeScroll.verticalRulerView = gutter
        codeScroll.hasVerticalRuler = true
        codeScroll.rulersVisible = true
        gutter.clientView = code
        prose.textContainerInset = NSSize(width: UI.Space.l - 1, height: UI.Space.m)
        prose.autoresizingMask = [.width]
        prose.textContainer?.widthTracksTextView = true
        image.imageScaling = .scaleAxesIndependently
        image.animates = true
        image.wantsLayer = true
        for v in [image, grid, media, header] as [NSView] { addSubview(v) }
        mode("none")
    }

    required init?(coder: NSCoder) { fatalError() }

    private func mode(_ m: String) {
        body = m
        codeScroll.isHidden = m != "code"
        proseScroll.isHidden = m != "prose"
        image.isHidden = m != "image"
        grid.isHidden = m != "table"
        media.isHidden = m != "media"
        if m != "media" { media.stop() }
        if m != "quick" { stopQuick() }
        if m != "image" { image.image = nil }
        needsLayout = true
    }

    private func stopQuick() {
        guard let q = quick else { return }
        q.previewItem = nil
        q.close()
        q.removeFromSuperview()
        quick = nil
    }

    private func trackText(_ active: Bool) {
        trackingDepth += active ? 1 : -1
        guard trackingDepth == 0 else { return }
        let update = pendingUpdate
        let render = pendingRender
        pendingUpdate = nil
        pendingRender = nil
        update?()
        render?(self)
    }

    private func renderAfterTracking(_ render: @escaping (PreviewView) -> Void) {
        if trackingDepth > 0 { pendingRender = render } else { render(self) }
    }

    func stop() {
        loading?.cancel()
        pendingUpdate = nil
        pendingRender = nil
        loading = nil
        media.stop()
        stopQuick()
        token = UUID()
        current = ""
        requested = nil
        dragFile = nil
    }

    private func codeStyle() -> (font: String, size: CGFloat) {
        let t = Theme.of(window)
        let custom = Core.option("files.preview.font") as? String ?? ""
        let font = custom.isEmpty && t.mono ? t.fontName : custom
        let size = max(10, t.fontSize - 3)
        gutter.font = UI.digits(t.font(max(9, size - 2)))
        return (font, size)
    }

    func restyle() {
        codeScroll.backgroundColor = Syntax.codeBg(Theme.of(window))
    }

    func reloadOptions() {
        guard requested != nil || requestedFallback != nil else { return }
        update(requested, fallback: requestedFallback, force: true)
    }

    func update(_ value: Any?, fallback: [String: Any]? = nil, force: Bool = false) {
        requested = value
        requestedFallback = fallback
        if trackingDepth > 0 {
            pendingUpdate = { [weak self] in self?.update(value, fallback: fallback, force: force) }
            return
        }
        guard value != nil || fallback != nil else {
            guard !isHidden || header.spec != nil else { return }
            isHidden = true
            stop()
            header.spec = nil
            fallbackIcon = nil
            code.string = ""
            gutter.set("")
            prose.string = ""
            grid.set([], [])
            mode("none")
            return
        }
        var key = ""
        if let fallback {
            key = "item:" + ["id", "title", "subtitle", "icon"].map { fallback.str($0) }.joined(separator: "\u{1f}")
        } else if let s = value as? String {
            key = "s:" + s
        } else if let d = value as? [String: Any] {
            key = JSON.string(d, sorted: true) ?? UUID().uuidString
        }
        if !force, key == current, !isHidden { return }
        loading?.cancel()
        loading = nil
        current = key
        media.stop()
        dragFile = nil
        isHidden = false
        let style = codeStyle()
        let theme = Theme.of(window)
        let token = UUID()
        self.token = token
        fallbackIcon = nil
        if let fallback {
            let spec = Spec()
            spec.title = fallback.str("title")
            spec.subtitle = fallback.str("subtitle")
            fallbackIcon = fallback.str("icon")
            spec.icon = Icons.artwork(fallback.str("icon"), size: 36, fallback: "command")
            return show(spec)
        }
        if let s = value as? String {
            let spec = Spec()
            spec.header = false
            spec.body = .prose(NSAttributedString(string: s, attributes: [.font: Theme.of(window).font(13), .foregroundColor: Theme.of(window).text]))
            return show(spec)
        }
        guard let d = value as? [String: Any] else { isHidden = true; return }
        let file = (d.str("file").isEmpty ? d.str("quicklook") : d.str("file")) as NSString
        if file.length > 0 { dragFile = file.expandingTildeInPath }
        let slow = d["file"] != nil && d["text"] == nil && d["table"] == nil && d["list"] == nil && d["markdown"] == nil
        let path = file.expandingTildeInPath
        if slow {
            let quick = Spec()
            quick.title = (path as NSString).lastPathComponent
            quick.icon = Icons.cached("file:" + path, size: 36)
            quick.subtitle = "Loading…"
            show(quick)
        }
        let font = theme.font(13)
        let work = BlockOperation()
        work.addExecutionBlock { [weak self, weak work] in
            guard let work, !work.isCancelled else { return }
            let context = Preview.Context(work: work, font: style.font, size: style.size, theme: theme, highlight: !slow || theme.previewHighlight)
            let s = Preview.request.withValue(context) {
                if !slow { return Preview.structured(d, font: font, theme: theme) }
                let s = FileInfo.load(path, archiveContents: theme.previewArchives).copy()
                if !work.isCancelled { Preview.merge(s, d) }
                return s
            }
            guard !work.isCancelled else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.token == token else { return }
                self.loading = nil
                self.renderAfterTracking { preview in
                    if preview.token == token { preview.show(s) }
                }
                guard let later = s.later else { return }
                let metadata = BlockOperation()
                metadata.addExecutionBlock { [weak self, weak metadata] in
                    guard let metadata, !metadata.isCancelled else { return }
                    let extra = later { !metadata.isCancelled }
                    guard !metadata.isCancelled else { return }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.token == token else { return }
                        self.loading = nil
                        for (k, v) in extra {
                            if let i = s.meta.firstIndex(where: { $0.0 == k }) { s.meta[i].1 = v } else { s.meta.append((k, v)) }
                        }
                        if self.header.spec === s { self.header.spec = s }
                        self.needsLayout = true
                    }
                }
                self.loading = metadata
                Preview.extras.addOperation(metadata)
            }
        }
        loading = work
        Preview.queue.addOperation(work)
    }

    private func show(_ s: Spec) {
        header.spec = s
        header.rows = { if case .none = s.body { return 20 } else { return 8 } }()
        if dragFile == nil, let f = s.file { dragFile = f }
        switch s.body {
        case .none:
            mode("none")
        case let .code(attr, _, end):
            mode("code")
            code.textStorage?.setAttributedString(attr)
            gutter.set(attr.string)
            codeScroll.rulersVisible = true
            if end { code.scrollToEndOfDocument(nil) } else { code.scroll(.zero) }
        case let .prose(attr):
            mode("prose")
            prose.textStorage?.setAttributedString(attr)
            prose.scroll(.zero)
        case let .image(img, frame):
            mode("image")
            image.image = img
            image.layer?.shadowOpacity = frame ? 0.18 : 0
            image.layer?.shadowRadius = 6
            image.layer?.shadowOffset = CGSize(width: 0, height: -1)
        case let .table(cols, rows):
            mode("table")
            grid.set(cols, rows)
        case let .list(rows):
            mode("table")
            grid.set(["Name", ""], rows.map { [$0.title, $0.detail] }, list: rows, header: false)
        case let .quick(url):
            if let t = UTType(filenameExtension: url.pathExtension), t.conforms(to: .audiovisualContent) {
                mode("media")
                media.show(url, poster: nil, video: t.conforms(to: .movie))
            } else {
                mode("quick")
                stopQuick()
                if let q = QLPreviewView(frame: bounds.width > 16 ? bounds.insetBy(dx: UI.Space.s, dy: UI.Space.s) : NSRect(x: 0, y: 0, width: 300, height: 300), style: .compact) {
                    q.shouldCloseWithWindow = false
                    q.autostarts = false
                    addSubview(q, positioned: .below, relativeTo: header)
                    quick = q
                    q.previewItem = url as NSURL
                }
            }
        case let .media(url, poster, video):
            mode("media")
            media.show(url, poster: poster, video: video)
        }
        needsLayout = true
        needsDisplay = true
        header.needsDisplay = true
    }

    override func layout() {
        super.layout()
        guard bounds.width > 48, bounds.height > 48 else { return }
        let hh = min(header.height, bounds.height * (body == "none" ? 1 : 0.55))
        header.frame = NSRect(x: 0, y: bounds.height - hh, width: bounds.width, height: hh)
        let rest = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - hh)
        codeScroll.frame = rest.insetBy(dx: UI.Space.s, dy: UI.Space.s)
        proseScroll.frame = rest.insetBy(dx: 1, dy: 0)
        grid.frame = rest.insetBy(dx: UI.Space.s, dy: UI.Space.s)
        image.frame = Self.fit(image.image?.size ?? .zero, in: rest.insetBy(dx: UI.Space.l, dy: UI.Space.l))
        media.frame = rest
        quick?.frame = rest.insetBy(dx: UI.Space.s, dy: UI.Space.s)
        if hh > 0 { header.needsDisplay = true }
        needsDisplay = true
    }

    static func fit(_ size: NSSize, in r: NSRect) -> NSRect {
        guard !r.isNull else { return .zero }
        guard size.width > 0, size.height > 0, r.width > 0, r.height > 0 else { return r }
        let s = min(r.width / size.width, r.height / size.height, 2)
        let w = (size.width * s).rounded(), h = (size.height * s).rounded()
        return NSRect(x: (r.midX - w / 2).rounded(), y: (r.midY - h / 2).rounded(), width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.of(window)
        PreviewHeader.drawDivider(in: bounds, previewLeft: t.previewLeft, theme: t)
        if header.height > 0, body != "none" {
            UI.hairline(NSRect(x: UI.Space.l, y: header.frame.minY, width: bounds.width - UI.Space.l * 2, height: 0), in: self, theme: t)
        }
    }
}

enum Preview {
    struct Context: @unchecked Sendable {
        let work: Operation
        let font: String
        let size: CGFloat
        let theme: Theme
        let highlight: Bool
    }

    static let request = TaskLocal<Context?>(wrappedValue: nil)
    static var context: Context? { request.get() }
    static var cancelled: Bool { context?.work.isCancelled == true }

    private static func pool(_ name: String, _ qos: QualityOfService) -> OperationQueue {
        let q = OperationQueue()
        q.name = name
        q.qualityOfService = qos
        q.maxConcurrentOperationCount = 2
        return q
    }

    static let queue = pool("zwei.preview", .userInitiated)
    static let extras = pool("zwei.preview.extras", .utility)

    static func meta(_ v: Any?) -> [(String, String)] {
        if let a = v as? [Any] {
            return a.compactMap { x in
                if let p = x as? [Any], p.count >= 2 { return ("\(p[0])", "\(p[1])") }
                if let d = x as? [String: Any] { return (d.str("key").ifEmpty(d.str("1")), "\(d["value"] ?? d["2"] ?? "")") }
                return nil
            }
        }
        if let d = v as? [String: Any] { return d.keys.sorted().map { ($0, "\(d[$0]!)") } }
        return []
    }

    static func merge(_ s: Spec, _ d: [String: Any]) {
        if !d.str("title").isEmpty { s.title = d.str("title") }
        if !d.str("subtitle").isEmpty { s.subtitle = d.str("subtitle") }
        if !d.str("icon").isEmpty, let i = Icons.image(d.str("icon"), size: 64) { s.icon = i }
        s.meta += meta(d["meta"])
    }

    static func image(_ spec: String) -> NSImage? {
        let p = (spec as NSString).expandingTildeInPath
        if p.hasPrefix("/") { return NSImage(contentsOfFile: p) }
        return Icons.image(spec, size: 256)
    }

    static func structured(_ d: [String: Any], font: NSFont, theme: Theme) -> Spec {
        let s = Spec()
        merge(s, d)
        s.header = !s.title.isEmpty || !s.meta.isEmpty
        let size = FileInfo.size
        if let t = d["text"] as? String {
            let lang = (d["lang"] as? String).flatMap { Syntax.canonical($0) }
            if lang != nil || d.bool("mono") || d.bool("code") {
                s.body = FileInfo.code(t, lang: lang)
            } else {
                let para = NSMutableParagraphStyle()
                para.lineSpacing = 3
                s.body = .prose(NSAttributedString(string: t, attributes: [.font: font, .foregroundColor: theme.text, .paragraphStyle: para]))
            }
        } else if let m = d["markdown"] as? String {
            s.body = .prose(Markdown.render(m, size: size + 1, theme: theme))
        } else if let t = d["table"] {
            var cols: [String] = [], rows: [[String]] = []
            if let td = t as? [String: Any] {
                cols = (td["columns"] as? [Any] ?? []).map { "\($0)" }
                rows = (td["rows"] as? [[Any]] ?? []).map { $0.map { "\($0)" } }
            } else if let a = t as? [[Any]] {
                rows = a.map { $0.map { "\($0)" } }
                cols = rows.isEmpty ? [] : rows.removeFirst()
            }
            s.body = .table(cols, rows)
        } else if let l = d["list"] as? [Any] {
            s.body = .list(l.map { x in
                if let r = x as? [String: Any] {
                    return ListRow(icon: Icons.image(r.str("icon"), size: 16), title: r.str("title").ifEmpty(r.str("1")), detail: r.str("detail").ifEmpty(r.str("subtitle")))
                }
                return ListRow(icon: nil, title: "\(x)")
            })
        } else if let img = d["image"] as? String, let i = image(img) {
            s.body = .image(i, frame: false)
            let p = (img as NSString).expandingTildeInPath
            if p.hasPrefix("/") { s.file = p } else if img.hasPrefix("app:") || img.hasPrefix("file:") { s.file = (String(img.drop { $0 != ":" }.dropFirst()) as NSString).expandingTildeInPath }
        } else if let q = d["quicklook"] as? String {
            let p = (q as NSString).expandingTildeInPath
            s.file = p
            s.body = .quick(URL(fileURLWithPath: p))
            if s.header, s.icon == nil { s.icon = FileInfo.icon(p) }
        }
        return s
    }
}
