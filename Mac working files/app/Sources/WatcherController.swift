import Foundation
import AppKit

/// Spawns and manages the watcher.py daemon process. One daemon per AppState lifetime.
@MainActor
final class WatcherController {
    static let shared = WatcherController()
    private var process: Process?
    private var currentProject: String?

    /// Find and kill any watcher.py processes spawned by previous app instances
    /// (orphans with PPID=1) that are running our bundled watcher.py. Called once
    /// on app launch. Designed to never block the main thread for more than ~1s.
    static func killOrphans() {
        guard let bundledScript = Bundle.main.resourceURL?
            .appendingPathComponent("watcher.py").path else { return }
        let psTask = Process()
        psTask.executableURL = URL(fileURLWithPath: "/bin/ps")
        psTask.arguments = ["-ax", "-o", "pid=,command="]
        let pipe = Pipe()
        psTask.standardOutput = pipe
        psTask.standardError = Pipe()
        do { try psTask.run() } catch { return }

        // Drain the pipe BEFORE waitUntilExit — otherwise ps blocks on a full pipe
        // buffer (Mac has many processes) and waitUntilExit deadlocks.
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""

        // Bounded wait so a stuck ps can't hang the app.
        let deadline = Date().addingTimeInterval(1.0)
        while psTask.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if psTask.isRunning { psTask.terminate() }

        for line in out.split(separator: "\n") {
            guard line.contains(bundledScript) else { continue }
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard let pid = Int32(parts.first?.trimmingCharacters(in: .whitespaces) ?? "") else { continue }
            kill(pid, SIGTERM)
        }
        Thread.sleep(forTimeInterval: 0.3)
        let active = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".screen-as-context/active.json")
        if let data = try? Data(contentsOf: active),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let pid = obj["pid"] as? Int32,
           kill(pid, 0) != 0 {
            try? FileManager.default.removeItem(at: active)
        }
    }

    /// Path to bundled watcher.py inside the .app, or fallback to repo root next to the binary.
    private var watcherScriptURL: URL {
        if let r = Bundle.main.resourceURL?.appendingPathComponent("watcher.py"),
           FileManager.default.fileExists(atPath: r.path) {
            return r
        }
        // Dev fallback: ../../../watcher.py relative to the binary
        let binDir = URL(fileURLWithPath: Bundle.main.bundlePath)
            .deletingLastPathComponent()
        return binDir.appendingPathComponent("watcher.py")
    }

    /// Path to a python with pyobjc. Tries, in order:
    ///   1. bundled python inside the .app
    ///   2. shared user venv at ~/.screen-as-context/venv
    ///   3. project-local .venv
    ///   4. system python via /usr/bin/env (usually missing pyobjc)
    private func pythonURL(forProject project: String) -> URL {
        if let bundledPy = Bundle.main.resourceURL?
            .appendingPathComponent("python-runtime/bin/python3"),
           FileManager.default.fileExists(atPath: bundledPy.path) {
            return bundledPy
        }
        let sharedVenv = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".screen-as-context/venv/bin/python3")
        if FileManager.default.fileExists(atPath: sharedVenv.path) {
            return sharedVenv
        }
        let projectVenv = URL(fileURLWithPath: project)
            .appendingPathComponent(".venv/bin/python3")
        if FileManager.default.fileExists(atPath: projectVenv.path) {
            return projectVenv
        }
        return URL(fileURLWithPath: "/usr/bin/env")
    }

    func start(project: String, intervalSeconds: Double, pinApp: String?, region: CGRect? = nil) throws {
        if isRunning() {
            // Capture the existing process reference, terminate, then wait for it
            // to actually die before spawning a new one. Otherwise the old watcher's
            // signal handler races with the new one's startup and can clobber
            // daemon.pid / active.json.
            let oldProcess = process
            stop()
            if let p = oldProcess {
                let deadline = Date().addingTimeInterval(3.0)
                while p.isRunning && Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.05)
                }
            }
        }
        let scriptURL = watcherScriptURL
        guard FileManager.default.fileExists(atPath: scriptURL.path) else {
            throw NSError(domain: "Watcher", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "watcher.py not found at \(scriptURL.path)"
            ])
        }

        let projectURL = URL(fileURLWithPath: project)
        let ctxDir = projectURL.appendingPathComponent(".screen-context")
        try? FileManager.default.createDirectory(at: ctxDir, withIntermediateDirectories: true)
        let logURL = ctxDir.appendingPathComponent("daemon.log")
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }

        let task = Process()
        let py = pythonURL(forProject: project)
        if py.lastPathComponent == "env" {
            task.executableURL = py
            task.arguments = ["python3", scriptURL.path,
                              "--project", project,
                              "--interval", String(intervalSeconds)]
        } else {
            task.executableURL = py
            task.arguments = [scriptURL.path,
                              "--project", project,
                              "--interval", String(intervalSeconds)]
        }
        if let pin = pinApp, !pin.isEmpty {
            task.arguments?.append(contentsOf: ["--pin-app", pin])
        }
        if let r = region {
            let arg = "\(r.origin.x),\(r.origin.y),\(r.size.width),\(r.size.height)"
            task.arguments?.append(contentsOf: ["--region", arg])
        }

        let logHandle = try FileHandle(forWritingTo: logURL)
        try? logHandle.seekToEnd()
        task.standardOutput = logHandle
        task.standardError = logHandle

        try task.run()
        process = task
        currentProject = project
        // pid file and global active.json are owned by watcher.py — see write_pid_files()
        // in watcher.py. Don't write them here; the watcher's signal handler cleans them
        // up on exit, including if the .app is force-killed.

        // Post-spawn healthcheck: the watcher MUST write daemon.pid within 5.0s.
        // If it doesn't (because Python crashed on a syntax error, ImportError,
        // or the bundled script is invalid), surface the tail of daemon.log so the
        // user sees the actual error instead of silent failure.
        let pidFile = ctxDir.appendingPathComponent("daemon.pid")
        let deadline = Date().addingTimeInterval(5.0)
        var pidReady = false
        while Date() < deadline {
            if !task.isRunning { break }
            if FileManager.default.fileExists(atPath: pidFile.path) {
                pidReady = true
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        if !pidReady || !task.isRunning {
            // Capture the failure reason from the daemon log.
            var tail = "(no daemon.log)"
            if let data = try? Data(contentsOf: logURL),
               let s = String(data: data, encoding: .utf8) {
                let lines = s.split(separator: "\n").suffix(6)
                tail = lines.joined(separator: " | ")
                if tail.isEmpty { tail = "(daemon.log empty — Python may not have started at all)" }
            }
            // Clean up the half-broken state before throwing.
            if task.isRunning { task.terminate() }
            process = nil
            currentProject = nil
            throw NSError(domain: "Watcher", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Watcher failed to start. \(tail)"
            ])
        }
    }

    func stop() {
        if let p = process, p.isRunning {
            // Watcher's signal handler removes daemon.pid + active.json on SIGTERM.
            p.terminate()
        }
        process = nil
        currentProject = nil
    }

    func isRunning() -> Bool {
        guard let p = process else { return false }
        return p.isRunning
    }
}
