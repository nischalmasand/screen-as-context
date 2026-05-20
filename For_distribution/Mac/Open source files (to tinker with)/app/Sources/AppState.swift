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

    @Published var isWatching: Bool = false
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
                if self.isWatching { self.refreshLatestArtifacts() }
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

    func refreshLatestArtifacts() {
        guard !projectPath.isEmpty else { return }
        let ctx = URL(fileURLWithPath: projectPath).appendingPathComponent(".screen-context")
        let png = ctx.appendingPathComponent("latest.png")
        let txt = ctx.appendingPathComponent("latest.txt")
        if FileManager.default.fileExists(atPath: png.path) {
            latestPNGURL = png
            if let attrs = try? FileManager.default.attributesOfItem(atPath: png.path),
               let mtime = attrs[.modificationDate] as? Date,
               mtime != lastTickAt {
                lastTickAt = mtime
            }
        }
        if let text = try? String(contentsOf: txt, encoding: .utf8) {
            let tail = String(text.suffix(1500))
            if tail != latestText { latestText = tail }
        }
    }
}
