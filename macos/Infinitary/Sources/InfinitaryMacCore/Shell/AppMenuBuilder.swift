import AppKit
import InfinitaryKit

/// Native macOS `NSMenu` hierarchy matching `docs/keyboard.md:804-815`.
@MainActor
public final class AppMenuBuilder: NSObject {
    public struct Handlers {
        public var onOpenSettings: () -> Void
        public var onOpenCommandSearch: () -> Void
        public var onZoomIn: () -> Void
        public var onZoomOut: () -> Void
        public var onZoomReset: () -> Void
        public var onToggleOverlay: () -> Void
        public var onOpenFeedback: () -> Void
        public var onCheckForUpdates: () -> Void
        public var onShowReleaseNotes: () -> Void
        public var onShowMainWindow: () -> Void

        public init(
            onOpenSettings: @escaping () -> Void = {},
            onOpenCommandSearch: @escaping () -> Void = {},
            onZoomIn: @escaping () -> Void = {},
            onZoomOut: @escaping () -> Void = {},
            onZoomReset: @escaping () -> Void = {},
            onToggleOverlay: @escaping () -> Void = {},
            onOpenFeedback: @escaping () -> Void = {},
            onCheckForUpdates: @escaping () -> Void = {},
            onShowReleaseNotes: @escaping () -> Void = {},
            onShowMainWindow: @escaping () -> Void = {}
        ) {
            self.onOpenSettings = onOpenSettings
            self.onOpenCommandSearch = onOpenCommandSearch
            self.onZoomIn = onZoomIn
            self.onZoomOut = onZoomOut
            self.onZoomReset = onZoomReset
            self.onToggleOverlay = onToggleOverlay
            self.onOpenFeedback = onOpenFeedback
            self.onCheckForUpdates = onCheckForUpdates
            self.onShowReleaseNotes = onShowReleaseNotes
            self.onShowMainWindow = onShowMainWindow
        }
    }

    private let handlers: Handlers

    public init(handlers: Handlers) {
        self.handlers = handlers
        super.init()
    }

    public func buildMainMenu() -> NSMenu {
        let mainMenu = NSMenu()

        // 1. Application Menu
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Infinitary") // i18n-exempt: brand name
        appMenu.addItem(withTitle: "About Infinitary", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "") // i18n-exempt: standard macOS menu
        appMenu.addItem(makeItem(title: "Check for Updates…", action: #selector(handleCheckForUpdates), key: "")) // i18n-exempt: standard macOS menu
        appMenu.addItem(.separator())
        appMenu.addItem(makeItem(title: PhoneMessages.commandSettingsOpen(), action: #selector(handleOpenSettings), key: ","))
        appMenu.addItem(makeItem(title: PhoneMessages.commandCommandsSearch(), action: #selector(handleOpenCommandSearch), key: "k"))
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Infinitary", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h") // i18n-exempt: standard macOS menu
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h") // i18n-exempt: standard macOS menu
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "") // i18n-exempt: standard macOS menu
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Infinitary", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q") // i18n-exempt: standard macOS menu
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // 2. Edit Menu
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit") // i18n-exempt: standard macOS menu
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z") // i18n-exempt: standard macOS menu
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z") // i18n-exempt: standard macOS menu
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x") // i18n-exempt: standard macOS menu
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c") // i18n-exempt: standard macOS menu
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v") // i18n-exempt: standard macOS menu
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a") // i18n-exempt: standard macOS menu
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        // 3. View Menu
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View") // i18n-exempt: standard macOS menu
        viewMenu.addItem(makeItem(title: PhoneMessages.commandSizeLarger(), action: #selector(handleZoomIn), key: "="))
        viewMenu.addItem(makeItem(title: PhoneMessages.commandSizeSmaller(), action: #selector(handleZoomOut), key: "-"))
        viewMenu.addItem(makeItem(title: PhoneMessages.commandSizeReset(), action: #selector(handleZoomReset), key: "0"))
        viewMenu.addItem(.separator())
        let overlayItem = makeItem(title: "Toggle Card Overlay", action: #selector(handleToggleOverlay), key: "o", modifiers: [.control, .shift]) // i18n-exempt: pending M4B catalog
        viewMenu.addItem(overlayItem)
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        // 4. Window Menu
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window") // i18n-exempt: standard macOS menu
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m") // i18n-exempt: standard macOS menu
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "") // i18n-exempt: standard macOS menu
        windowMenu.addItem(.separator())
        windowMenu.addItem(makeItem(title: "Infinitary", action: #selector(handleShowMainWindow), key: "")) // i18n-exempt: brand name
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        // 5. Help Menu
        let helpItem = NSMenuItem()
        let helpMenu = NSMenu(title: "Help") // i18n-exempt: standard macOS menu
        helpMenu.addItem(makeItem(title: "What's New", action: #selector(handleShowReleaseNotes), key: "")) // i18n-exempt: pending M4B catalog
        helpMenu.addItem(makeItem(title: PhoneMessages.commandFeedbackStart(), action: #selector(handleOpenFeedback), key: ""))
        helpItem.submenu = helpMenu
        mainMenu.addItem(helpItem)

        return mainMenu
    }

    private func makeItem(
        title: String,
        action: Selector,
        key: String,
        modifiers: NSEvent.ModifierFlags = [.command]
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        if !key.isEmpty {
            item.keyEquivalentModifierMask = modifiers
        }
        return item
    }

    @objc private func handleOpenSettings() { handlers.onOpenSettings() }
    @objc private func handleOpenCommandSearch() { handlers.onOpenCommandSearch() }
    @objc private func handleZoomIn() { handlers.onZoomIn() }
    @objc private func handleZoomOut() { handlers.onZoomOut() }
    @objc private func handleZoomReset() { handlers.onZoomReset() }
    @objc private func handleToggleOverlay() { handlers.onToggleOverlay() }
    @objc private func handleOpenFeedback() { handlers.onOpenFeedback() }
    @objc private func handleCheckForUpdates() { handlers.onCheckForUpdates() }
    @objc private func handleShowReleaseNotes() { handlers.onShowReleaseNotes() }
    @objc private func handleShowMainWindow() { handlers.onShowMainWindow() }
}
