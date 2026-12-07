import AppKit
import SwiftUI

/// Right-sidebar terminal + command palette + composer focus (Phase D).
extension WorkspaceController {
    // MARK: Terminal

    var isTerminalVisible: Bool { preferences.terminalVisible }

    func toggleTerminal() {
        setTerminalVisible(!preferences.terminalVisible)
    }

    /// Show (and focus) the terminal; optionally `cd` into the active canvas's folder.
    func showTerminal(cdToWorkspace: Bool = false) {
        setTerminalVisible(true)
        if cdToWorkspace { terminal.cdToWorkspace() }
    }

    private func setTerminalVisible(_ visible: Bool) {
        withAnimation(.easeOut(duration: 0.2)) {
            preferences.terminalVisible = visible
        }
        savePreferences()
        if visible {
            terminal.startIfNeeded()
            terminal.focusToken += 1
        } else if let window = NSApp.keyWindow, window.firstResponder is TerminalTextView {
            window.makeFirstResponder(nil)
        }
    }

    func setTerminalWidth(_ width: Double) {
        let w = width.isFinite ? min(max(width, Preferences.terminalMinWidth), Preferences.terminalMaxWidth) : 420
        guard abs(preferences.terminalWidth - w) > 0.5 else { return }
        preferences.terminalWidth = w
        savePreferences()
    }

    func toggleSidebar() {
        withAnimation(.easeOut(duration: 0.2)) { preferences.sidebarVisible.toggle() }
        savePreferences()
    }

    // MARK: Command palette

    var isPaletteOpen: Bool { paletteScope != nil }

    func openPalette(_ scope: CommandPaletteScope = .all) {
        palette.open(scope: scope)
        paletteScope = scope
    }

    func closePalette() {
        guard paletteScope != nil else { return }
        paletteScope = nil
    }

    // MARK: Composer

    /// ⌘K — the composer for the current mode (page follow-up or canvas bottom bar) takes focus.
    func focusComposer() {
        closePalette()
        focusComposerToken &+= 1
    }
}
