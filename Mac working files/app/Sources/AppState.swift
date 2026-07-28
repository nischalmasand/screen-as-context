import Foundation
import AppKit
import SwiftUI

enum CaptureMode: String, CaseIterable, Identifiable {
    case activeWindow
    case pinApp
    case region

    var id: String { rawValue }
    var label: String {
        switch self {
        case .activeWindow: return "Active window"
        case .pinApp:       return "Pin to app"
        case .region:       return "Region"
        }
    }
    var systemImage: String {
        switch self {
        case .activeWindow: return "rectangle.inset.filled.and.cursorarrow"
        case .pinApp:       return "pin.fill"
        case .region:       return "selection.pin.in.out"
        }
    }
}

private enum Defaults {
    static let projectPath  = "sac.projectPath"
    static let captureMode  = "sac.captureMode"
    static let pinAppName   = "sac.pinAppName"
    static let interval     = "sac.interval"
    static let regionRect   = "sac.regionRect"   // [x,y,w,h]
}

/// One running app's metadata, used to render the inline app list.
struct AppEntry: Identifiable, Equatable {
    let id: String          // bundle identifier or name fallback
    let name: String        // display name (matches pinAppName binding)
    let icon: NSImage?

    static func == (lhs: AppEntry, rhs: AppEntry) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var projectPath: String = ""
    @Published var captureMode: CaptureMode = .pinApp
    @Published var pinAppName: String = ""
    @Published var interval: Double = 3.0
    @Published var selectedRegion: CGRect? = nil    // Quartz screen coords (top-left origin)

    @Published private(set) var isWatching: Bool = false
    @Published var isSwappingPin: Bool = false      // brief flag during hot-swap
    @Published var lastTickAt: Date? = nil
    @Published var lastErrorMessage: String? = nil
    @Published var latestPNGURL: URL? = nil
    @Published var latestText: String = ""
    @Published var runningAppNames: [String] = []
    @Published var runningAppEntries: [AppEntry] = []
    @Published var discoveredClaudeProjects: [String] = []
    @Published var hookInstalled: Bool = false

    private var fastTimer: Timer?
    private var slowTimer: Timer?
    private var watchingStartedAt: Date?

    init() {
        loadPersistedDefaults()
        refreshRunningApps()
        refreshHookStatus()
        startPolling()
        Task.detached(priority: .utility) {
            let dirs = ClaudeDiscovery.findRunningProjectDirs()
            await MainActor.run { self.applyClaudeProjects(dirs) }
        }
    }

    // MARK: persistence
    private func loadPersistedDefaults() {
        let d = UserDefaults.standard
        if let p = d.string(forKey: Defaults.projectPath) { projectPath = p }
        if let raw = d.string(forKey: Defaults.captureMode),
           let m = CaptureMode(rawValue: raw) { captureMode = m }
        if let app = d.string(forKey: Defaults.pinAppName) { pinAppName = app }
        let iv = d.double(forKey: Defaults.interval)
        if iv > 0 { interval = iv }
        if let arr = d.array(forKey: Defaults.regionRect) as? [Double], arr.count == 4 {
            selectedRegion = CGRect(x: arr[0], y: arr[1], width: arr[2], height: arr[3])
        }
    }
    func persistDefaults() {
        let d = UserDefaults.standard
        d.set(projectPath, forKey: Defaults.projectPath)
        d.set(captureMode.rawValue, forKey: Defaults.captureMode)
        d.set(pinAppName, forKey: Defaults.pinAppName)
        d.set(interval, forKey: Defaults.interval)
        if let r = selectedRegion {
            d.set([r.origin.x, r.origin.y, r.size.width, r.size.height], forKey: Defaults.regionRect)
        } else {
            d.removeObject(forKey: Defaults.regionRect)
        }
    }

    // MARK: polling
    func startPolling() {
        fastTimer?.invalidate()
        slowTimer?.invalidate()
        fastTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            Task { @MainActor in
                if self.isWatching {
                    self.refreshLatestArtifacts()
                    self.checkDaemonAlive()
                }
            }
        }
        slowTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { _ in
            Task { @MainActor in self.refreshRunningApps() }
            Task.detached(priority: .utility) {
                let dirs = ClaudeDiscovery.findRunningProjectDirs()
                await MainActor.run { self.applyClaudeProjects(dirs) }
            }
        }
    }

    /// While we believe the daemon is alive, verify it actually is. Reconciles
    /// `isWatching` with the daemon's pid file + process aliveness. If the
    /// daemon died, surface the daemon.log tail as the error and clear the
    /// preview so the panel stops showing stale content.
    func checkDaemonAlive() {
        guard isWatching, !isSwappingPin, !projectPath.isEmpty else { return }
        let ctx = URL(fileURLWithPath: projectPath).appendingPathComponent(".screen-context")
        let pidFile = ctx.appendingPathComponent("daemon.pid")
        let logFile = ctx.appendingPathComponent("daemon.log")

        var alive = false
        if let s = try? String(contentsOf: pidFile, encoding: .utf8),
           let pid = pid_t(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
            // Checking both the Process object and PID prevents a stale PID file
            // from producing a green "watching" state after PID reuse.
            alive = WatcherController.shared.isRunning() && (kill(pid, 0) == 0)
        }
        if alive { return }

        var tail = "(no daemon.log)"
        if let s = try? String(contentsOf: logFile, encoding: .utf8) {
            let lines = s.split(separator: "\n").suffix(6)
            tail = lines.joined(separator: " | ")
            if tail.isEmpty { tail = "(daemon.log empty)" }
        }
        endWatching()
        lastErrorMessage = "Watcher died: \(tail)"
    }

    func refreshRunningApps() {
        let raw = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
        var seen = Set<String>()
        var entries: [AppEntry] = []
        for app in raw {
            guard let name = app.localizedName, !name.isEmpty else { continue }
            let id = app.bundleIdentifier ?? name
            if seen.insert(id).inserted {
                entries.append(AppEntry(id: id, name: name, icon: app.icon))
            }
        }
        entries.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let names = entries.map(\.name)
        if names != runningAppNames { runningAppNames = names }
        if entries != runningAppEntries { runningAppEntries = entries }
    }

    private func applyClaudeProjects(_ dirs: [String]) {
        if dirs != discoveredClaudeProjects { discoveredClaudeProjects = dirs }
    }

    func refreshHookStatus() { hookInstalled = HookInstaller.isInstalled() }

    func beginWatching() {
        isWatching = true
        watchingStartedAt = Date()
    }

    func endWatching() {
        isWatching = false
        watchingStartedAt = nil
        latestPNGURL = nil
        lastTickAt = nil
        latestText = ""
    }

    func refreshLatestArtifacts() {
        guard !isSwappingPin, !projectPath.isEmpty else { return }
        let ctx = URL(fileURLWithPath: projectPath).appendingPathComponent(".screen-context")
        let png = ctx.appendingPathComponent("latest.png")
        let txt = ctx.appendingPathComponent("latest.txt")

        // Mtime-guard: only show artifacts that are FRESH (within 2× the configured
        // interval, plus a 5s grace). Stops the panel from displaying stale captures
        // from a prior session when the current daemon isn't actually producing.
        let staleThreshold = max(10.0, interval * 2 + 5.0)

        if let attrs = try? FileManager.default.attributesOfItem(atPath: png.path),
           let mtime = attrs[.modificationDate] as? Date {
            let age = Date().timeIntervalSince(mtime)
            if age <= staleThreshold {
                latestPNGURL = png
                if mtime != lastTickAt { lastTickAt = mtime }
            } else {
                // File exists but is stale — don't render it.
                latestPNGURL = nil
                lastTickAt = nil
            }
        } else {
            latestPNGURL = nil
            lastTickAt = nil
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: txt.path),
           let mtime = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(mtime) <= staleThreshold,
           let text = try? String(contentsOf: txt, encoding: .utf8) {
            let tail = String(text.suffix(1500))
            if tail != latestText { latestText = tail }
        } else if !latestText.isEmpty {
            latestText = ""
        }

        let successFile = ctx.appendingPathComponent("CONTEXT.md")
        let successIsFresh: Bool
        if let attrs = try? FileManager.default.attributesOfItem(atPath: successFile.path),
           let mtime = attrs[.modificationDate] as? Date {
            successIsFresh = Date().timeIntervalSince(mtime) <= staleThreshold
        } else {
            successIsFresh = false
        }

        if isWatching,
           let started = watchingStartedAt,
           Date().timeIntervalSince(started) > staleThreshold,
           !successIsFresh {
            endWatching()
            lastErrorMessage =
                "No fresh capture arrived. The selected app may be closed or minimized, or Screen Recording permission may have changed."
            Task { @MainActor in
                try? await WatcherController.shared.stop()
            }
        }
    }
}
