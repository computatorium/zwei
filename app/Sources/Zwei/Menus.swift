import AppKit

final class MenuTarget: NSObject {
    let pick: ([Int]) -> Void
    init(_ pick: @escaping ([Int]) -> Void) { self.pick = pick }
    @objc func picked(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? [Int] { pick(path) }
    }
}

private final class ActionMenu: NSMenu {
    var actionTarget: MenuTarget?
}

enum Menus {
    static func build(_ items: [[String: Any]], pick: @escaping ([Int]) -> Void) -> NSMenu? {
        guard !items.isEmpty else { return nil }
        return fill(items, path: [], target: MenuTarget(pick))
    }

    private static func fill(_ items: [[String: Any]], path: [Int], target: MenuTarget) -> NSMenu {
        let menu = ActionMenu()
        menu.actionTarget = target
        menu.autoenablesItems = false
        for (i, a) in items.enumerated() {
            if a.bool("separator") {
                menu.addItem(.separator())
                continue
            }
            if !a.str("header").isEmpty {
                menu.addItem(.sectionHeader(title: a.str("header")))
                continue
            }
            let (mods, key) = Keys.split(Theme.current.shown(a.str("key")))
            let item = NSMenuItem(title: a.str("name"), action: #selector(MenuTarget.picked(_:)),
                                  keyEquivalent: key == "enter" ? "" : Keys.equivalent(key))
            item.keyEquivalentModifierMask = Keys.modifiers(mods)
            item.target = target
            item.representedObject = path + [i]
            item.state = a.bool("checked") ? .on : .off
            let reason = a.str("disabled")
            item.isEnabled = reason.isEmpty && a["enabled"] as? Bool != false
            if !reason.isEmpty { item.subtitle = reason }
            if !a.str("detail").isEmpty { item.subtitle = a.str("detail") }
            if !a.str("badge").isEmpty { item.badge = NSMenuItemBadge(string: a.str("badge")) }
            let children = a.list("children")
            Icons.resolve(a.str("icon"), size: 18, fallback: children.isEmpty ? "command" : "folder") { [weak item] in item?.image = $0 }
            if !children.isEmpty { item.submenu = fill(children, path: path + [i], target: target) }
            menu.addItem(item)
        }
        return menu
    }

    static func popUp(_ items: [[String: Any]], in view: NSView? = nil, at point: NSPoint? = nil,
                      pick: @escaping ([Int]) -> Void) {
        guard let menu = build(items, pick: pick) else { return }
        if let view, let point {
            menu.popUp(positioning: nil, at: point, in: view)
        } else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }
}
