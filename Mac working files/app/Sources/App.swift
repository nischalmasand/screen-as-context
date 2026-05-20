import AppKit
import SwiftUI

private let debugLogURL = URL(fileURLWithPath: "/tmp/screenascontext-debug.log")
private func dlog(_ msg: String) {
    let line = "[\(Date())] \(msg)\n"
    if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: debugLogURL.path),
           let h = try? FileHandle(forWritingTo: debugLogURL) {
            try? h.seekToEnd()
            try? h.write(contentsOf: data)
            try? h.close()
        } else {
            try? data.write(to: debugLogURL)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()
    var panel: FloatingPanelController!
    var hotkey: HotkeyManager!
    var statusItem: NSStatusItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        dlog("applicationDidFinishLaunching enter")
        WatcherController.killOrphans()
        HookInstaller.upgradeIfNeeded()
        state.refreshHookStatus()

        panel = FloatingPanelController(state: state)
        hotkey = HotkeyManager { [weak self] in
            Task { @MainActor in self?.panel.toggle() }
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = statusItem.button {
            btn.image = NSImage(systemSymbolName: "eye.circle", accessibilityDescription: "Screen as Context")
            btn.image?.isTemplate = true
            btn.target = self
            btn.action = #selector(togglePanel)
        }

        panel.show()

        // First-run setup: show the welcome sheet if anything is missing or the user
        // has never completed setup. Always shown above the floating panel.
        if !SetupManager.hasCompletedFirstRun || SetupManager.needsSetup() {
            DispatchQueue.main.async { self.presentFirstRunSheet() }
        }
        dlog("applicationDidFinishLaunching exit")
    }

    private var firstRunWindow: NSWindow?

    private func presentFirstRunSheet() {
        let view = FirstRunSheet(state: state) { [weak self] in
            self?.firstRunWindow?.close()
            self?.firstRunWindow = nil
        }
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        // Standard chrome with all 3 traffic-light slots so they render at correct
        // size; we just hide the disabled minimize/zoom buttons.
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.title = "Setup"
        window.titlebarAppearsTransparent = false
        window.isReleasedWhenClosed = false
        window.level = .modalPanel
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        firstRunWindow = window
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel.show()
        return true
    }

    @objc func togglePanel() { panel.toggle() }

    func applicationWillTerminate(_ notification: Notification) {
        Task { @MainActor in WatcherController.shared.stop() }
    }
}

@main
struct ScreenAsContextApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
