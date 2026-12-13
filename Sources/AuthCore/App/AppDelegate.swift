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

    /// One per open window: its NSWindow and the per-window session (camera, selection, panes).
    struct WindowEntry {
        let window: NSWindow
        let session: WindowSession
    }

    private(set) var controller: WorkspaceController!
    private(set) var windowEntries: [WindowEntry] = []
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
        openWindow(canvasId: controller.initialCanvasId(), primary: true)
        installKeyMonitor()
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.controller?.handleAppDidBecomeActive() }
        }
        // Agents start lazily on first prompt or explicit Test Connection — 0 MB child RAM on launch.
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Re-applies the window background to every window (theme change).
    func refreshWindowAppearance() {
        for e in windowEntries { e.window.backgroundColor = Theme.canvasBackgroundNS }
        settingsWindow?.backgroundColor = Theme.canvasBackgroundNS
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let obs = activeObserver {
            NotificationCenter.default.removeObserver(obs)
            activeObserver = nil
        }
        guard !didShutdown else { return }
        didShutdown = true
        controller?.shutdown()
    }

    // MARK: Windows

    /// The session of the key window (falls back to the most recent window).
    var keySession: WindowSession? {
        if let key = NSApp.keyWindow, let e = windowEntries.first(where: { $0.window === key }) { return e.session }
        return controller?.focusedSession ?? windowEntries.last?.session
    }

    private var keyWindow: NSWindow? {
        if let key = NSApp.keyWindow, windowEntries.contains(where: { $0.window === key }) { return key }
        return windowEntries.last?.window
    }

    func openCanvasInNewWindow(_ canvasId: UUID) {
        openWindow(canvasId: canvasId, primary: false)
    }

    @discardableResult
    private func openWindow(canvasId: UUID, primary: Bool) -> WindowEntry {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1340, height: 860),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Auth"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 960, height: 640)
        window.backgroundColor = Theme.canvasBackgroundNS
        window.tabbingMode = .disallowed
        let toolbar = NSToolbar(identifier: "AuthToolbar")
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.delegate = self

        let session = WindowSession(controller: controller, initialCanvasId: canvasId)
        session.window = window
        let root = MainShellView()
            .environmentObject(controller)
            .environmentObject(session)
            .environmentObject(controller.agents)
        window.contentView = NSHostingView(rootView: root)

        if primary {
            if !window.setFrameUsingName("AuthMainWindow") { window.center() }
            window.setFrameAutosaveName("AuthMainWindow")
        } else if let ref = keyWindow {
            var f = ref.frame
            f.origin.x += 28
            f.origin.y -= 28
            window.setFrame(f, display: false)
        } else {
            window.center()
        }
        let entry = WindowEntry(window: window, session: session)
        windowEntries.append(entry)
        controller.focusedSession = session
        window.makeKeyAndOrderFront(nil)
        return entry
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let w = notification.object as? NSWindow, let e = windowEntries.first(where: { $0.window === w }) else { return }
        controller.focusedSession = e.session
    }

    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow else { return }
        if w === settingsWindow {
            settingsWindow?.contentView = nil
            settingsWindow?.delegate = nil
            settingsWindow = nil
            return
        }
        guard let idx = windowEntries.firstIndex(where: { $0.window === w }) else { return }
        let e = windowEntries.remove(at: idx)
        e.session.commitCameraToDocument()
        e.session.closePalette()
        e.session.closeSplit()
        if let id = e.session.activeCanvasId { controller.saveNow(id) }
        // Closing a window (not quitting) ends its shell; quitting is handled by `shutdown()`.
        if !windowEntries.isEmpty, e.session.hasTerminal { e.session.terminal.terminate(wait: false) }
        if controller.focusedSession === e.session { controller.focusedSession = windowEntries.last?.session }
        e.window.contentView = nil
        e.window.delegate = nil
        updateOcclusionState()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        updateOcclusionState()
    }

    private func updateOcclusionState() {
        let anyVisible = windowEntries.contains { $0.window.occlusionState.contains(.visible) }
        controller?.isAppOccluded = !windowEntries.isEmpty && !anyVisible
        controller?.resourceMonitor.setOccluded(controller?.isAppOccluded ?? false)
    }

    @objc func showSettings(_ sender: Any?) {
        if settingsWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 560),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            w.title = "Auth Settings"
            w.isReleasedWhenClosed = false
            w.delegate = self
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
        fileMenu.addItem(item("Open Canvas in New Window", #selector(openInNewWindow(_:)), "n", [.command, .shift]))
        fileMenu.addItem(item("Attach Folder…", #selector(attachFolder(_:)), "o"))
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("Pin Canvas", #selector(togglePin(_:)), ""))
        fileMenu.addItem(item("Archive Canvas", #selector(toggleArchive(_:)), ""))
        fileMenu.addItem(item("Copy Canvas as Markdown", #selector(copyCanvasMarkdown(_:)), ""))
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(submenu(fileMenu))

        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(item("Undo", #selector(performSmartUndo(_:)), "z"))
        editMenu.addItem(item("Redo", #selector(performSmartRedo(_:)), "z", [.command, .shift]))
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
        viewMenu.addItem(item("Toggle Right Panel", #selector(toggleRightPane(_:)), "b", [.command, .option]))
        viewMenu.addItem(item("Toggle Chat Sidebar", #selector(toggleChatDock(_:)), "l"))
        viewMenu.addItem(item("View Usage…", #selector(showUsage(_:)), ""))
        viewMenu.addItem(item("Open Data Panel", #selector(openDataPane(_:)), "d", [.command, .shift]))
        viewMenu.addItem(item("Changes & Diff", #selector(toggleDiffPane(_:)), "g", [.command, .shift]))
        viewMenu.addItem(item("Toggle Terminal", #selector(toggleTerminal(_:)), "`", [.control]))
        viewMenu.addItem(item("Performance HUD", #selector(togglePerformanceHUD(_:)), "i", [.command, .shift]))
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
        agentMenu.addItem(item("Jump to Next Needs You", #selector(jumpToAttention(_:)), "a", [.command, .shift]))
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
        guard let s = keySession else { return menuItem.action == #selector(showSettings(_:)) }
        switch menuItem.action {
        case #selector(fitAll(_:)), #selector(tidy(_:)), #selector(actualSize(_:)), #selector(zoomIn(_:)):
            return !s.isPageMode && s.activeCanvas != nil
        case #selector(openPage(_:)): return !s.isPageMode && s.selectedBlockId != nil
        case #selector(backToCanvas(_:)): return s.isPageMode
        case #selector(stopStreaming(_:)):
            let id = s.pageBlockId ?? s.selectedBlockId
            return id.flatMap { s.activeCanvas?.block($0) }?.status.isActive ?? false
        case #selector(togglePin(_:)):
            menuItem.title = s.activeCanvas?.isPinned == true ? "Unpin Canvas" : "Pin Canvas"
            return s.activeCanvas != nil
        case #selector(toggleArchive(_:)):
            menuItem.title = s.activeCanvas?.isArchived == true ? "Unarchive Canvas" : "Archive Canvas"
            return s.activeCanvas != nil
        case #selector(toggleRightPane(_:)):
            menuItem.title = s.rightPaneVisible ? "Hide Right Panel" : "Show Right Panel"
            return true
        case #selector(performSmartUndo(_:)):
            if let tv = keyWindow?.firstResponder as? NSTextView, tv.isEditable {
                menuItem.title = "Undo"
                return tv.undoManager?.canUndo ?? false
            }
            if let label = controller.undoLabel(in: s.activeCanvasId) {
                menuItem.title = "Undo \(label)"
                return !s.isPageMode
            }
            menuItem.title = "Undo"
            return false
        case #selector(performSmartRedo(_:)):
            if let tv = keyWindow?.firstResponder as? NSTextView, tv.isEditable {
                menuItem.title = "Redo"
                return tv.undoManager?.canRedo ?? false
            }
            if let label = controller.redoLabel(in: s.activeCanvasId) {
                menuItem.title = "Redo \(label)"
                return !s.isPageMode
            }
            menuItem.title = "Redo"
            return false
        default: return true
        }
    }

    // MARK: Actions (always routed to the key window's session)

    @objc func newCanvas(_ sender: Any?) { _ = keySession?.newCanvas() }
    @objc func openInNewWindow(_ sender: Any?) {
        guard let id = keySession?.activeCanvasId else { return }
        openCanvasInNewWindow(id)
    }
    @objc func attachFolder(_ sender: Any?) { keySession?.chooseWorkspaceFolder() }
    @objc func togglePin(_ sender: Any?) {
        guard let doc = keySession?.activeCanvas else { return }
        controller.setPinned(doc.id, !doc.isPinned)
    }
    @objc func toggleArchive(_ sender: Any?) {
        guard let s = keySession, let doc = s.activeCanvas else { return }
        s.setArchived(doc.id, !doc.isArchived)
    }
    @objc func copyCanvasMarkdown(_ sender: Any?) { keySession?.copyCanvasMarkdown() }
    @objc func toggleSidebar(_ sender: Any?) { keySession?.toggleSidebar() }
    @objc func toggleRightPane(_ sender: Any?) { keySession?.toggleRightPane() }
    @objc func toggleChatDock(_ sender: Any?) { keySession?.toggleChatDockMode() }
    @objc func showUsage(_ sender: Any?) { keySession?.showUsageModal.toggle() }
    @objc func openDataPane(_ sender: Any?) {
        guard let s = keySession else { return }
        if s.rightPaneVisible && s.rightPaneTool == .data { s.closeRightPane() } else { s.openRightPane(.data) }
    }
    @objc func toggleTerminal(_ sender: Any?) { keySession?.toggleTerminal() }
    @objc func toggleDiffPane(_ sender: Any?) { keySession?.toggleDiffPane() }
    @objc func jumpToAttention(_ sender: Any?) { controller.jumpToNextAttentionCanvas() }
    @objc func togglePerformanceHUD(_ sender: Any?) {
        controller.updatePreferences { $0.showPerformanceHUD.toggle() }
    }
    @objc func showCommandPalette(_ sender: Any?) {
        guard let s = keySession else { return }
        if s.paletteScope == .all { s.closePalette() } else { s.openPalette(.all) }
    }
    @objc func searchBlocks(_ sender: Any?) {
        guard let s = keySession else { return }
        if s.paletteScope == .blocks { s.closePalette() } else { s.openPalette(.blocks) }
    }
    @objc func focusComposer(_ sender: Any?) { keySession?.focusComposer() }
    @objc func fitAll(_ sender: Any?) { keySession?.fitAll() }
    @objc func tidy(_ sender: Any?) { keySession?.tidy() }
    @objc func openPage(_ sender: Any?) { keySession?.enterSelectedPage() }
    @objc func backToCanvas(_ sender: Any?) { keySession?.exitPage() }
    @objc func stopStreaming(_ sender: Any?) { keySession?.stopFocusedBlock() }
    @objc func actualSize(_ sender: Any?) { keySession?.resetZoom() }
    @objc func zoomIn(_ sender: Any?) { keySession?.stepZoom(1.25) }
    @objc func zoomOut(_ sender: Any?) {
        guard let s = keySession else { return }
        if s.isPageMode { s.exitPage() } else { s.stepZoom(0.8) }
    }
    @objc func performSmartUndo(_ sender: Any?) {
        if let tv = keyWindow?.firstResponder as? NSTextView, tv.isEditable {
            tv.undoManager?.undo()
            return
        }
        keySession?.undoCanvas()
    }
    @objc func performSmartRedo(_ sender: Any?) {
        if let tv = keyWindow?.firstResponder as? NSTextView, tv.isEditable {
            tv.undoManager?.redo()
            return
        }
        keySession?.redoCanvas()
    }

    // MARK: Keys
    //
    // Esc priority: command palette → popovers (their own windows handle Esc natively) → terminal (passes
    // through to the shell) → exit Page → clear card selection. Return opens the selected card.
    // ⌘\ toggles the sidebar (⌘B is the menu item); ⌃` and ⌃' toggle the terminal. Always the key window.

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = event.window, NSApp.keyWindow === window,
                  let s = self.windowEntries.first(where: { $0.window === window })?.session else { return event }
            let editingText = (window.firstResponder as? NSTextView) != nil
            let terminalFocused = window.firstResponder is TerminalTextView
            let composing = (window.firstResponder as? NSTextView)?.hasMarkedText() ?? false // IME composition
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])

            if s.isPaletteOpen && !composing {
                let palette = s.palette
                let ctrlKey = mods == [.control] ? event.charactersIgnoringModifiers?.lowercased() : nil
                switch event.keyCode {
                case 125: palette.move(1); return nil
                case 126: palette.move(-1); return nil
                case 36, 76: palette.runHighlighted(); return nil
                case 53: s.closePalette(); return nil
                default:
                    if ctrlKey == "n" { palette.move(1); return nil }
                    if ctrlKey == "p" { palette.move(-1); return nil }
                }
            }
            if event.keyCode == 42, mods == [.command] { // ⌘\
                s.toggleSidebar()
                return nil
            }
            if event.keyCode == 38, mods == [.command, .shift] { // ⌘⇧J legacy alias for ⌘L
                s.toggleChatDockMode()
                return nil
            }
            if event.keyCode == 50 || event.keyCode == 39, mods == [.control] { // ⌃` / ⌃'
                s.toggleTerminal()
                return nil
            }
            let keyChar = event.charactersIgnoringModifiers?.lowercased()
            // Canvas Undo / Redo / Select All: both ⌃Z and ⌘Z (when not typing in a text view or terminal).
            if !editingText && !terminalFocused && !composing && !s.isPageMode {
                if (mods == [.control] || mods == [.command]) && keyChar == "z" {
                    s.undoCanvas()
                    return nil
                }
                if (mods == [.control, .shift] || mods == [.command, .shift]) && keyChar == "z" {
                    s.redoCanvas()
                    return nil
                }
                if mods == [.control] && keyChar == "y" {
                    s.redoCanvas()
                    return nil
                }
                if mods == [.command] && keyChar == "a" && !s.isPaletteOpen {
                    s.selectAllBlocks()
                    return nil
                }
            }
            switch event.keyCode {
            case 51, 117: // Delete / Backspace or Forward Delete on selected card(s) / arrow
                guard !editingText && !terminalFocused && !composing && mods.isEmpty && !s.isPageMode && !s.isPaletteOpen else { return event }
                if !s.selectedBlockIds.isEmpty || s.selectedConnectorId != nil {
                    s.deleteSelectedBlocks()
                    return nil
                }
                return event
            case 53: // Esc
                guard mods.isEmpty, !terminalFocused, !composing else { return event }
                if s.compareVariantGroupId != nil {
                    s.compareVariantGroupId = nil
                    return nil
                }
                if s.showUsageModal {
                    s.showUsageModal = false
                    return nil
                }
                if s.connectingFromBlockId != nil || s.draftConnector != nil {
                    s.cancelConnectModes()
                    return nil
                }
                if s.inlineDraft != nil {
                    s.cancelInlineDraft()
                    return nil
                }
                if s.isPageMode {
                    s.exitPage()
                    return nil
                }
                if !editingText, !s.selectedBlockIds.isEmpty || s.selectedConnectorId != nil {
                    s.selectedBlockId = nil
                    s.selectedConnectorId = nil
                    return nil
                }
                return event
            case 36, 76: // Return / Enter
                guard !editingText, mods.isEmpty, !s.isPageMode, s.selectedBlockId != nil else { return event }
                s.enterSelectedPage()
                return nil
            default:
                return event
            }
        }
    }
}
