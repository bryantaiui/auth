import AppKit
import SwiftUI

public enum AuthApplication {
    @MainActor public static func run() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    static weak var shared: AppDelegate?

    private(set) var controller: WorkspaceController!
    private var window: NSWindow!
    private var settingsWindow: NSWindow?
    private var keyMonitor: Any?
    private var activeObserver: NSObjectProtocol?
    private var didShutdown = false

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = WorkspaceController()
        controller.applyAppearance()
        if Bundle.main.bundleURL.pathExtension != "app", let icon = AppIcon.image() {
            NSApp.applicationIconImage = icon // unbundled dev runs
        }
        buildMenus()
        buildWindow()
        installKeyMonitor()
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.controller?.handleAppDidBecomeActive() }
        }
        controller.warmUpAgents()
        NSApp.activate(ignoringOtherApps: true)
    }

    func refreshWindowAppearance() {
        window?.backgroundColor = Theme.canvasBackgroundNS
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        guard !didShutdown else { return }
        didShutdown = true
        controller?.shutdown()
    }

    // MARK: Window

    private func buildWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1340, height: 860),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Auth"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 960, height: 640)
        window.backgroundColor = Theme.canvasBackgroundNS
        window.tabbingMode = .disallowed
        let toolbar = NSToolbar(identifier: "AuthToolbar")
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.delegate = self

        let root = MainShellView()
            .environmentObject(controller)
            .environmentObject(controller.agents)
        window.contentView = NSHostingView(rootView: root)
        if !window.setFrameUsingName("AuthMainWindow") { window.center() }
        window.setFrameAutosaveName("AuthMainWindow")
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }

    @objc func showSettings(_ sender: Any?) {
        if settingsWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 560),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            w.title = "Auth Settings"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView()
                .environmentObject(controller)
                .environmentObject(controller.agents)
                .preferredColorScheme(controller.preferences.appearance.colorScheme))
            w.center()
            w.setFrameAutosaveName("AuthSettingsWindow")
            settingsWindow = w
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: Menus

    private func buildMenus() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Auth")
        appMenu.addItem(withTitle: "About Auth", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(item("Settings…", #selector(showSettings(_:)), ","))
        appMenu.addItem(.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services")
        NSApp.servicesMenu = services.submenu
        appMenu.addItem(services)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Auth", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Auth", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(item("New Canvas", #selector(newCanvas(_:)), "n"))
        fileMenu.addItem(item("Attach Folder…", #selector(attachFolder(_:)), "o"))
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(submenu(fileMenu))

        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenu(editMenu))

        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(item("Command Palette…", #selector(showCommandPalette(_:)), "p", [.command, .shift]))
        viewMenu.addItem(item("Search Blocks…", #selector(searchBlocks(_:)), "f"))
        viewMenu.addItem(.separator())
        viewMenu.addItem(item("Toggle Sidebar", #selector(toggleSidebar(_:)), "b"))
        viewMenu.addItem(item("Toggle Terminal", #selector(toggleTerminal(_:)), "`", [.control]))
        viewMenu.addItem(.separator())
        viewMenu.addItem(item("Fit All", #selector(fitAll(_:)), "1"))
        viewMenu.addItem(item("Tidy Tree", #selector(tidy(_:)), "l", [.command, .shift]))
        viewMenu.addItem(.separator())
        viewMenu.addItem(item("Zoom In", #selector(zoomIn(_:)), "="))
        viewMenu.addItem(item("Zoom Out / Back to Canvas", #selector(zoomOut(_:)), "-"))
        viewMenu.addItem(item("Actual Size", #selector(actualSize(_:)), "0"))
        viewMenu.addItem(.separator())
        viewMenu.addItem(item("Open Page", #selector(openPage(_:)), ""))
        viewMenu.addItem(item("Back to Canvas", #selector(backToCanvas(_:)), ""))
        main.addItem(submenu(viewMenu))

        let agentMenu = NSMenu(title: "Agent")
        agentMenu.addItem(item("Focus Composer", #selector(focusComposer(_:)), "k"))
        agentMenu.addItem(item("Stop Streaming", #selector(stopStreaming(_:)), "."))
        main.addItem(submenu(agentMenu))

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windowMenu
        main.addItem(submenu(windowMenu))

        NSApp.mainMenu = main
    }

    private func item(_ title: String, _ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.target = self
        return i
    }

    private func submenu(_ menu: NSMenu) -> NSMenuItem {
        let i = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        i.submenu = menu
        return i
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let c = controller else { return false }
        switch menuItem.action {
        case #selector(fitAll(_:)), #selector(tidy(_:)), #selector(actualSize(_:)), #selector(zoomIn(_:)):
            return !c.isPageMode && c.activeCanvas != nil
        case #selector(openPage(_:)): return !c.isPageMode && c.selectedBlockId != nil
        case #selector(backToCanvas(_:)): return c.isPageMode
        case #selector(stopStreaming(_:)):
            let id = c.pageBlockId ?? c.selectedBlockId
            return id.flatMap { c.activeCanvas?.block($0) }?.status.isActive ?? false
        default: return true
        }
    }

    // MARK: Actions

    @objc func newCanvas(_ sender: Any?) { controller.createCanvas() }
    @objc func attachFolder(_ sender: Any?) { controller.chooseWorkspaceFolder() }
    @objc func toggleSidebar(_ sender: Any?) { controller.toggleSidebar() }
    @objc func toggleTerminal(_ sender: Any?) { controller.toggleTerminal() }
    @objc func showCommandPalette(_ sender: Any?) {
        if controller.paletteScope == .all { controller.closePalette() } else { controller.openPalette(.all) }
    }
    @objc func searchBlocks(_ sender: Any?) {
        if controller.paletteScope == .blocks { controller.closePalette() } else { controller.openPalette(.blocks) }
    }
    @objc func focusComposer(_ sender: Any?) { controller.focusComposer() }
    @objc func fitAll(_ sender: Any?) { controller.fitAll() }
    @objc func tidy(_ sender: Any?) { controller.tidy() }
    @objc func openPage(_ sender: Any?) { controller.enterSelectedPage() }
    @objc func backToCanvas(_ sender: Any?) { controller.exitPage() }
    @objc func stopStreaming(_ sender: Any?) { controller.stopFocusedBlock() }
    @objc func actualSize(_ sender: Any?) { controller.resetZoom() }
    @objc func zoomIn(_ sender: Any?) { stepZoom(1.25) }
    @objc func zoomOut(_ sender: Any?) {
        if controller.isPageMode { controller.exitPage() } else { stepZoom(0.8) }
    }

    private func stepZoom(_ factor: Double) {
        let cam = controller.camera
        let anchor = CGPoint(x: cam.viewSize.width / 2, y: cam.viewSize.height / 2)
        controller.setViewport(TreeLayoutEngine.zoom(cam.viewport, to: cam.viewport.scale * factor, anchor: anchor), animated: true)
    }

    // MARK: Keys
    //
    // Esc priority: command palette → popovers (their own windows handle Esc natively) → terminal (passes
    // through to the shell) → exit Page → clear card selection. Return opens the selected card.
    // ⌘\ toggles the sidebar (⌘B is the menu item); ⌃` and ⌃' toggle the terminal.

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window, NSApp.keyWindow === window else { return event }
            let editingText = (window.firstResponder as? NSTextView) != nil
            let terminalFocused = window.firstResponder is TerminalTextView
            let composing = (window.firstResponder as? NSTextView)?.hasMarkedText() ?? false // IME composition
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])

            if self.controller.isPaletteOpen && !composing {
                let palette = self.controller.palette
                let ctrlKey = mods == [.control] ? event.charactersIgnoringModifiers?.lowercased() : nil
                switch event.keyCode {
                case 125: palette.move(1); return nil
                case 126: palette.move(-1); return nil
                case 36, 76: palette.runHighlighted(); return nil
                case 53: self.controller.closePalette(); return nil
                default:
                    if ctrlKey == "n" { palette.move(1); return nil }
                    if ctrlKey == "p" { palette.move(-1); return nil }
                }
            }
            if event.keyCode == 42, mods == [.command] { // ⌘\
                self.controller.toggleSidebar()
                return nil
            }
            if event.keyCode == 50 || event.keyCode == 39, mods == [.control] { // ⌃` / ⌃'
                self.controller.toggleTerminal()
                return nil
            }
            switch event.keyCode {
            case 53: // Esc
                guard mods.isEmpty, !terminalFocused, !composing else { return event }
                if self.controller.isPageMode {
                    self.controller.exitPage()
                    return nil
                }
                if !editingText, self.controller.selectedBlockId != nil {
                    self.controller.select(nil)
                    return nil
                }
                return event
            case 36, 76: // Return / Enter
                guard !editingText, mods.isEmpty, !self.controller.isPageMode, self.controller.selectedBlockId != nil else { return event }
                self.controller.enterSelectedPage()
                return nil
            default:
                return event
            }
        }
    }
}
