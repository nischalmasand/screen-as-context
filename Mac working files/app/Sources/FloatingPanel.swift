import AppKit
import SwiftUI

/// Hosts the FloatingPanelView in a non-activating floating NSPanel.
@MainActor
final class FloatingPanelController {
    private let panel: NSPanel
    private let state: AppState

    init(state: AppState) {
        self.state = state
        let contentRect = NSRect(x: 0, y: 0, width: 420, height: 520)
        panel = NSPanel(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "Screen as Context"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.contentView = NSHostingView(rootView: FloatingPanelView(state: state))
        panel.setFrameAutosaveName("ScreenAsContextFloatingPanel")
        center()
    }

    func center() {
        // Always position at horizontal center of the main display, near the top.
        // Avoids the "panel is on a disconnected/secondary monitor" problem.
        if let screen = NSScreen.main {
            let sf = screen.visibleFrame
            let pf = panel.frame
            let x = sf.midX - pf.width / 2
            let y = sf.maxY - pf.height - 80
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
    }

    func show() {
        if !panel.isVisible {
            center()
        }
        panel.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }

    func toggle() {
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            show()
        }
    }

    func hide() {
        panel.orderOut(nil)
    }
}
