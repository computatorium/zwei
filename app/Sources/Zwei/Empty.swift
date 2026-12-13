import AppKit

/// A ContentUnavailableView-style placeholder for AppKit: symbol, title, one line and an optional button.
final class EmptyState: NSView {
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let sub = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton(title: "", target: nil, action: nil)
    private let stack = NSStackView()
    var onAction: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.symbolConfiguration = .init(pointSize: 40, weight: .light)
        icon.setAccessibilityElement(false)
        title.font = Theme.current.font(17, .semibold)
        title.alignment = .center
        title.lineBreakMode = .byTruncatingTail
        sub.font = Theme.current.font(13)
        sub.alignment = .center
        sub.maximumNumberOfLines = 3
        sub.preferredMaxLayoutWidth = 340
        button.bezelStyle = .glass
        button.target = self
        button.action = #selector(tap)
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 4
        for v in [icon, title, sub, button] as [NSView] { stack.addArrangedSubview(v) }
        stack.setCustomSpacing(12, after: icon)
        stack.setCustomSpacing(16, after: sub)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        // Below required, so the cap yields while the view is still zero wide instead of breaking the stack.
        let cap = stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48)
        cap.priority = .init(999)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            cap,
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError() }

    var preferredHeight: CGFloat { ceil(stack.fittingSize.height) + 20 }

    func set(icon symbol: String, title t: String, subtitle: String = "", action: String = "", compact: Bool = false) {
        icon.image = NSImage(systemSymbolName: symbol.isEmpty ? "tray" : symbol, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "tray", accessibilityDescription: nil)
        title.stringValue = t
        icon.isHidden = compact
        sub.stringValue = subtitle
        sub.isHidden = subtitle.isEmpty
        button.title = action
        button.isHidden = action.isEmpty
        setAccessibilityLabel(subtitle.isEmpty ? t : t + ". " + subtitle)
    }

    func tint(text: NSColor, dim: NSColor) {
        let t = Theme.of(window)
        title.font = t.font(17, .semibold)
        sub.font = t.font(13)
        button.bezelStyle = t.material == "solid" ? .push : .glass
        title.textColor = text
        sub.textColor = dim
        icon.contentTintColor = dim
    }

    @objc private func tap() { onAction?() }
}
