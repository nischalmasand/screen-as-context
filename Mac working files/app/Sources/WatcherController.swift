import Foundation
import AppKit
import Darwin

/// Spawns and manages one bundled watcher process without blocking the UI.
@MainActor
final class WatcherController {
    static let shared = WatcherController()

    private var process: Process?
    private var currentProject: String?

    /// Reap only true orphaned copies of this app's bundled watcher.
    /// This runs off the main actor during launch.
    nonisolated static func killOrphans() {
        guard let bundledScript = Bundle.main.resourceURL?
            .appendingPathComponent("watcher.py").path else { return }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-ax", "-o", "pid=,ppid=,command="]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        do { try task.run() } catch { return }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8) ?? ""
        for line in output.split(separator: "\n") {
            let parts = line.split(
                separator: " ",
                maxSplits: 2,
                omittingEmptySubsequences: true
            )
            guard parts.count == 3,
                  let pid = Int32(parts[0]),
                  let parentPID = Int32(parts[1]),
                  parentPID == 1,
                  parts[2].contains(bundledScript) else { continue }
            kill(pid, SIGTERM)
        }
    }

    private var watcherScriptURL: URL {
        if let resource = Bundle.main.resourceURL?.appendingPathComponent("watcher.py"),
           FileManager.default.fileExists(atPath: resource.path) {
            return resource
        }
        return URL(fileURLWithPath: Bundle.main.bundlePath)
            .deletingLastPathComponent()
            .appendingPathComponent("watcher.py")
    }

    private func pythonURL(forProject project: String) -> URL {
        if let bundled = Bundle.main.resourceURL?
            .appendingPathComponent("python-runtime/bin/python3"),
           FileManager.default.fileExists(atPath: bundled.path) {
            return bundled
        }
        let shared = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".screen-as-context/venv/bin/python3")
        if FileManager.default.fileExists(atPath: shared.path) {
            return shared
        }
        let local = URL(fileURLWithPath: project)
            .appendingPathComponent(".venv/bin/python3")
        if FileManager.default.fileExists(atPath: local.path) {
            return local
        }
        return URL(fileURLWithPath: "/usr/bin/env")
    }

    func start(
        project: String,
        intervalSeconds: Double,
        pinApp: String?,
        region: CGRect? = nil,
        forceOCRFailure: Bool = false,
        testStartDelay: Double = 0
    ) async throws {
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            throw NSError(domain: "Watcher", code: 4, userInfo: [
                NSLocalizedDescriptionKey:
                    "Screen Recording access is required. Enable Screen as Context in System Settings → Privacy & Security → Screen & System Audio Recording, then try again."
            ])
        }

        if process != nil {
            try await stop()
        }

        let canonicalProject = URL(fileURLWithPath: project)
            .resolvingSymlinksInPath()
            .standardizedFileURL.path
        let scriptURL = watcherScriptURL
        guard FileManager.default.fileExists(atPath: scriptURL.path) else {
            throw NSError(domain: "Watcher", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "watcher.py not found at \(scriptURL.path)"
            ])
        }

        let contextDirectory = URL(fileURLWithPath: canonicalProject)
            .appendingPathComponent(".screen-context")
        try FileManager.default.createDirectory(
            at: contextDirectory,
            withIntermediateDirectories: true
        )
        let startupLock = try acquireStartupLock(contextDirectory)
        defer { releaseStartupLock(startupLock) }
        try assertNoLiveWatcher(contextDirectory)
        if testStartDelay > 0 {
            try? await Task.sleep(
                nanoseconds: UInt64(testStartDelay * 1_000_000_000)
            )
        }
        let logURL = contextDirectory.appendingPathComponent("daemon.log")
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }

        // Remove session-state files before launch. Logs and keyframes remain.
        for name in ["daemon.pid", "latest.png", "latest.txt", "CONTEXT.md"] {
            try? FileManager.default.removeItem(
                at: contextDirectory.appendingPathComponent(name)
            )
        }

        let task = Process()
        let python = pythonURL(forProject: canonicalProject)
        if python.lastPathComponent == "env" {
            task.executableURL = python
            task.arguments = [
                "python3", scriptURL.path,
                "--project", canonicalProject,
                "--interval", String(intervalSeconds),
            ]
        } else {
            task.executableURL = python
            task.arguments = [
                scriptURL.path,
                "--project", canonicalProject,
                "--interval", String(intervalSeconds),
            ]
        }
        if let pinApp, !pinApp.isEmpty {
            task.arguments?.append(contentsOf: ["--pin-app", pinApp])
        }
        if let region {
            let value = "\(region.origin.x),\(region.origin.y),\(region.width),\(region.height)"
            task.arguments?.append(contentsOf: ["--region", value])
        }
        if forceOCRFailure {
            task.arguments?.append("--test-force-ocr-failure")
        }

        let logHandle = try FileHandle(forWritingTo: logURL)
        _ = try? logHandle.seekToEnd()
        task.standardOutput = logHandle
        task.standardError = logHandle

        try task.run()
        process = task
        currentProject = canonicalProject

        let expectedPID = task.processIdentifier
        let pidFile = contextDirectory.appendingPathComponent("daemon.pid")
        let deadline = Date().addingTimeInterval(5)
        var ready = false
        while Date() < deadline, task.isRunning {
            if let value = try? String(contentsOf: pidFile, encoding: .utf8),
               Int32(value.trimmingCharacters(in: .whitespacesAndNewlines)) == expectedPID {
                ready = true
                break
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        guard ready, task.isRunning else {
            let tail = logTail(at: logURL)
            try await stop()
            throw NSError(domain: "Watcher", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Watcher failed to start. \(tail)"
            ])
        }
    }

    func stop() async throws {
        guard let task = process else {
            currentProject = nil
            return
        }
        let project = currentProject
        let expectedPID = task.processIdentifier

        if task.isRunning {
            task.terminate()
            await waitForExit(task, timeout: 3)
        }
        if task.isRunning {
            let result = kill(expectedPID, SIGKILL)
            if result != 0 && errno != ESRCH {
                throw NSError(domain: "Watcher", code: 5, userInfo: [
                    NSLocalizedDescriptionKey:
                        "The watcher could not be stopped safely. Capture may still be active (pid \(expectedPID))."
                ])
            }
            await waitForExit(task, timeout: 1)
        }

        guard !task.isRunning else {
            throw NSError(domain: "Watcher", code: 6, userInfo: [
                NSLocalizedDescriptionKey:
                    "The watcher did not stop. Its ownership information was kept so it can still be stopped safely (pid \(expectedPID))."
            ])
        }
        cleanPIDFile(project: project, expectedPID: expectedPID)
        if process === task {
            process = nil
            currentProject = nil
        }
    }

    /// AppKit does not reliably execute asynchronous work after Quit has begun.
    /// Force-stop only this controller's known child before allowing the app to
    /// exit, so screen capture can never survive its parent application.
    func stopImmediatelyForApplicationTermination() -> Bool {
        guard let task = process else {
            currentProject = nil
            return true
        }
        let project = currentProject
        let expectedPID = task.processIdentifier
        if task.isRunning {
            let result = kill(expectedPID, SIGKILL)
            if result != 0 && errno != ESRCH {
                return false
            }
        }
        Self.cleanPIDFileOnDisk(project: project, expectedPID: expectedPID)
        process = nil
        currentProject = nil
        return true
    }

    func isRunning() -> Bool {
        process?.isRunning == true
    }

    private func waitForExit(_ task: Process, timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        while task.isRunning, Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// Hold a separate startup lock from preflight through PID readiness. This
    /// closes the gap where two app instances could both pass preflight and one
    /// could delete the other watcher's newly written PID.
    private func acquireStartupLock(_ contextDirectory: URL) throws -> Int32 {
        let lockURL = contextDirectory.appendingPathComponent("startup.lock")
        let descriptor = Darwin.open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else {
            throw NSError(domain: "Watcher", code: 7, userInfo: [
                NSLocalizedDescriptionKey:
                    "The project startup lock could not be opened: \(lockURL.path)"
            ])
        }
        guard Darwin.lockf(descriptor, F_TLOCK, 0) == 0 else {
            Darwin.close(descriptor)
            throw NSError(domain: "Watcher", code: 8, userInfo: [
                NSLocalizedDescriptionKey:
                    "Another Screen as Context window is already starting this project. Wait a moment or stop that watcher first."
            ])
        }
        return descriptor
    }

    private func releaseStartupLock(_ descriptor: Int32) {
        _ = Darwin.lockf(descriptor, F_ULOCK, 0)
        Darwin.close(descriptor)
    }

    /// Called only while the startup lock is held.
    private func assertNoLiveWatcher(_ contextDirectory: URL) throws {
        let lockURL = contextDirectory.appendingPathComponent("daemon.lock")
        let descriptor = Darwin.open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else {
            throw NSError(domain: "Watcher", code: 10, userInfo: [
                NSLocalizedDescriptionKey:
                    "The project capture lock could not be opened: \(lockURL.path)"
            ])
        }
        defer { Darwin.close(descriptor) }

        guard Darwin.lockf(descriptor, F_TLOCK, 0) == 0 else {
            throw NSError(domain: "Watcher", code: 11, userInfo: [
                NSLocalizedDescriptionKey:
                    "This project is already being watched by another Screen as Context window. Stop that watcher before starting a new one."
            ])
        }
        defer { _ = Darwin.lockf(descriptor, F_ULOCK, 0) }

        let pidFile = contextDirectory.appendingPathComponent("daemon.pid")
        guard let raw = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = Int32(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            try? FileManager.default.removeItem(at: pidFile)
            return
        }
        if kill(pid, 0) == 0 {
            throw NSError(domain: "Watcher", code: 9, userInfo: [
                NSLocalizedDescriptionKey:
                    "This project has a live watcher (pid \(pid)). Stop it before starting another one."
            ])
        }
        try? FileManager.default.removeItem(at: pidFile)
    }

    private func cleanPIDFile(project: String?, expectedPID: Int32) {
        Self.cleanPIDFileOnDisk(project: project, expectedPID: expectedPID)
    }

    nonisolated private static func cleanPIDFileOnDisk(
        project: String?,
        expectedPID: Int32
    ) {
        guard let project else { return }
        let pidFile = URL(fileURLWithPath: project)
            .appendingPathComponent(".screen-context/daemon.pid")
        guard let value = try? String(contentsOf: pidFile, encoding: .utf8),
              Int32(value.trimmingCharacters(in: .whitespacesAndNewlines)) == expectedPID else {
            return
        }
        try? FileManager.default.removeItem(at: pidFile)
    }

    private func logTail(at url: URL) -> String {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return "(no daemon.log)"
        }
        let tail = text.split(separator: "\n").suffix(6).joined(separator: " | ")
        return tail.isEmpty
            ? "(daemon.log empty — Python may not have started at all)"
            : tail
    }
}
