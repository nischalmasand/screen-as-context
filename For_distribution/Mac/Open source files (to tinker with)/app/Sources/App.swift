import AppKit
import SwiftUI

private let debugLogURL = URL(fileURLWithPath: "/tmp/screenascontext-debug.log")
private func dlog(_ msg: String) {
    let line = "[\(Date())] \(msg)\n"
    if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: debugLogURL.path),
           let h = try? FileHandle(forWritingTo: debugLogURL) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
            try? h.close()
        } else {
            try? data.write(to: debugLogURL)
        }
    }
}

/// Hidden launch arguments used by the release smoke-test script. They exercise
/// the real app -> WatcherController -> bundled watcher.py path without relying
/// on Accessibility permissions to click the UI.
///
/// Example:
///   open -n ScreenAsContext.app --args \
///     --sac-test-project /tmp/project --sac-test-pin Finder
private struct SelfTestOptions {
    let project: String
    let pinApp: String?
    let region: CGRect?
    let interval: Double
    let stopFile: String?
    let normalStopFile: String?
    let resultFile: String?
    let forceOCRFailure: Bool
    let startDelay: Double

    static func parse(_ arguments: [String]) -> SelfTestOptions? {
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag),
                  arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }

        guard let project = value(after: "--sac-test-project"), !project.isEmpty else {
            return nil
        }

        var region: CGRect?
        if let raw = value(after: "--sac-test-region") {
            let parts = raw.split(separator: ",").compactMap { Double($0) }
            if parts.count == 4 {
                region = CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
            }
        }

        let interval = value(after: "--sac-test-interval").flatMap(Double.init) ?? 1.0
        return SelfTestOptions(
            project: project,
            pinApp: value(after: "--sac-test-pin"),
            region: region,
            interval: max(0.5, interval),
            stopFile: value(after: "--sac-test-stop-file"),
            normalStopFile: value(after: "--sac-test-normal-stop-file"),
            resultFile: value(after: "--sac-test-result-file"),
            forceOCRFailure: arguments.contains("--sac-test-force-ocr-failure"),
            startDelay: value(after: "--sac-test-start-delay").flatMap(Double.init) ?? 0
        )
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()
    var panel: FloatingPanelController!
    var hotkey: HotkeyManager!
    var statusItem: NSStatusItem!
    var selfTestStopTimer: Timer?
    var selfTestWatcherStopTimer: Timer?
    var selfTestStateTimer: Timer?
    private var terminationInProgress = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        dlog("applicationDidFinishLaunching enter")
        Task.detached(priority: .utility) {
            WatcherController.killOrphans()
        }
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

        let selfTest = SelfTestOptions.parse(ProcessInfo.processInfo.arguments)

        // First-run setup: show the welcome sheet if anything is missing or the user
        // has never completed setup. Always shown above the floating panel.
        if selfTest == nil && (!SetupManager.hasCompletedFirstRun || SetupManager.needsSetup()) {
            DispatchQueue.main.async { self.presentFirstRunSheet() }
        }

        if let selfTest {
            Task { @MainActor in
                await self.startSelfTest(selfTest)
            }
        }
        dlog("applicationDidFinishLaunching exit")
    }

    private func startSelfTest(_ options: SelfTestOptions) async {
        configureSelfTestTimers(options)
        state.projectPath = options.project
        state.interval = options.interval
        state.latestPNGURL = nil
        state.latestText = ""
        state.lastTickAt = nil
        state.lastErrorMessage = nil

        if options.region != nil {
            state.captureMode = .region
            state.selectedRegion = options.region
        } else if let pin = options.pinApp, !pin.isEmpty {
            state.captureMode = .pinApp
            state.pinAppName = pin
        } else {
            state.captureMode = .activeWindow
        }

        do {
            try await WatcherController.shared.start(
                project: options.project,
                intervalSeconds: options.interval,
                pinApp: options.pinApp,
                region: options.region,
                forceOCRFailure: options.forceOCRFailure,
                testStartDelay: options.startDelay
            )
            state.beginWatching()
            dlog("self-test watcher started: project=\(options.project)")
            writeSelfTestResult("started", to: options.resultFile)
            configureRuntimeErrorTimer(options.resultFile)
        } catch {
            state.endWatching()
            state.lastErrorMessage = error.localizedDescription
            writeSelfTestResult(
                "start-failed: \(error.localizedDescription)",
                to: options.resultFile
            )
            dlog("self-test watcher failed: \(error.localizedDescription)")
        }
    }

    private func configureSelfTestTimers(_ options: SelfTestOptions) {
        if let stopFile = options.stopFile {
            selfTestStopTimer?.invalidate()
            let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] timer in
                guard FileManager.default.fileExists(atPath: stopFile) else { return }
                timer.invalidate()
                dlog("self-test quit requested")
                Task { @MainActor in
                    self?.selfTestStopTimer = nil
                    try? FileManager.default.removeItem(atPath: stopFile)
                    NSApp.terminate(nil)
                }
            }
            selfTestStopTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }

        if let normalStopFile = options.normalStopFile {
            selfTestWatcherStopTimer?.invalidate()
            let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] timer in
                guard FileManager.default.fileExists(atPath: normalStopFile) else { return }
                timer.invalidate()
                dlog("self-test normal watcher stop requested")
                Task { @MainActor in
                    self?.selfTestWatcherStopTimer = nil
                    do {
                        try await WatcherController.shared.stop()
                        self?.state.endWatching()
                        try? "stopped\n".write(
                            toFile: normalStopFile + ".done",
                            atomically: true,
                            encoding: .utf8
                        )
                    } catch {
                        self?.state.lastErrorMessage = error.localizedDescription
                        try? error.localizedDescription.write(
                            toFile: normalStopFile + ".failed",
                            atomically: true,
                            encoding: .utf8
                        )
                    }
                    try? FileManager.default.removeItem(atPath: normalStopFile)
                }
            }
            selfTestWatcherStopTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }

    }

    private func configureRuntimeErrorTimer(_ resultFile: String?) {
        guard let resultFile else { return }
        selfTestStateTimer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self,
                      !self.state.isWatching,
                      let error = self.state.lastErrorMessage,
                      !error.isEmpty else { return }
                timer.invalidate()
                self.selfTestStateTimer = nil
                self.writeSelfTestResult("runtime-error: \(error)", to: resultFile)
            }
        }
        selfTestStateTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func writeSelfTestResult(_ value: String, to path: String?) {
        guard let path else { return }
        try? "\(value)\n".write(toFile: path, atomically: true, encoding: .utf8)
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

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminationInProgress else { return .terminateNow }
        terminationInProgress = true
        dlog("application termination requested")
        selfTestStopTimer?.invalidate()
        selfTestWatcherStopTimer?.invalidate()
        selfTestStateTimer?.invalidate()
        guard WatcherController.shared.stopImmediatelyForApplicationTermination() else {
            terminationInProgress = false
            state.lastErrorMessage =
                "The watcher could not be stopped safely, so the app stayed open. Try Stop again."
            panel.show()
            dlog("application termination cancelled: watcher kill failed")
            return .terminateCancel
        }
        dlog("watcher force-stopped; completing application termination")
        return .terminateNow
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
