import AppKit
import QuotaCore

extension Controller: NSPopoverDelegate {
    // A transient popover can receive a close request before NSStatusBarButton
    // sends its action. A secondary click on this button must preserve input.
    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        shouldClosePanel(for: NSApp.currentEvent)
    }

    func shouldClosePanel(for event: NSEvent?) -> Bool {
        // AppKit can handle Escape before SwiftUI's overlay gets the exit command.
        if pending != nil, event?.type == .keyDown, event?.charactersIgnoringModifiers == "\u{1B}" {
            resolvePending(discard: false)
            return false
        }
        return access.canShowMenu || !secondaryClickOnStatusItem
    }

    var secondaryClickOnStatusItem: Bool {
        guard let button = item?.button, let window = button.window else { return false }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        let secondary = NSEvent.pressedMouseButtons & 2 != 0 || NSEvent.modifierFlags.contains(.control)
        return secondary && rect.contains(NSEvent.mouseLocation)
    }

    func installCommands(in menu: NSMenu) {
        menu.addItem(withTitle: tr("设置…", "Settings…"), action: #selector(openPreferences), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: tr("退出", "Quit"), action: #selector(quitApp), keyEquivalent: "q").target = self
    }

    func contextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let refresh = menu.addItem(withTitle: tr("立即刷新本机用量", "Refresh local usage"),
                                   action: #selector(refreshLocal), keyEquivalent: "")
        refresh.target = self
        refresh.isEnabled = access.canRefresh
        let styles = NSMenu()
        styles.autoenablesItems = false
        let display = menu.addItem(withTitle: tr("显示样式", "Display style"), action: nil, keyEquivalent: "")
        display.submenu = styles
        display.isEnabled = access.styleAllowed
        for (style, title) in [(MenuStyle.progress, tr("进度条", "Progress")),
                               (.initials, tr("首字母", "Initials")), (.stacked, tr("双行", "Two lines"))] {
            let entry = styles.addItem(withTitle: title, action: #selector(chooseStyle(_:)), keyEquivalent: "")
            entry.representedObject = style.rawValue
            entry.state = state.options.style == style ? .on : .off
            entry.target = self
            entry.isEnabled = access.styleAllowed
        }
        menu.addItem(.separator())
        installCommands(in: menu)
        menu.items.first { $0.keyEquivalent == "," }?.isEnabled = access.canNavigate
        menu.items.last?.isEnabled = access.quit != .blocked
        return menu
    }

    @objc private func refreshLocal() { if access.canRefresh { refresh() } }
    @objc private func openPreferences() { showSettings() }
    @objc private func quitApp() { NSApp.terminate(nil) }

    @objc private func chooseStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let style = MenuStyle(rawValue: raw) else { return }
        Task { await changeStyle(style) }
    }
}
