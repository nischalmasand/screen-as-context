import Foundation
import AppKit

/// Orchestrates the one-time setup steps for a new install:
///   1. Create the shared pyobjc venv at ~/.screen-as-context/venv
///   2. Install the global Claude hook
///   3. Open System Settings to the Screen Recording pane (user grants manually)
///
/// Each step is independent, idempotent, and reports progress through a callback.
@MainActor
enum SetupManager {
    enum StepID: String { case venv, hook, permission }
    enum StepStatus { case pending, running, done, failed(String) }

    struct Progress {
        var step: StepID
        var status: StepStatus
        var detail: String
    }

    static var venvDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".screen-as-context/venv")
    }

    static var bundledPython: URL? {
        guard let r = Bundle.main.resourceURL?.appendingPathComponent("python-runtime/bin/python3"),
              FileManager.default.fileExists(atPath: r.path) else { return nil }
        return r
    }

    static func isVenvReady() -> Bool {
        if bundledPython != nil { return true }
        let py = venvDir.appendingPathComponent("bin/python3")
        guard FileManager.default.fileExists(atPath: py.path) else { return false }
        // Verify pyobjc imports succeed.
        let task = Process()
        task.executableURL = py
        task.arguments = ["-c", "import Quartz, Vision, AppKit"]
        task.standardOutput = Pipe()
        task.standardError = Pipe()
        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus == 0
        } catch { return false }
    }

    // MARK: - Steps

    /// Create the venv and install pyobjc. Streams stdout/stderr lines through `onLine`.
    /// Calls completion with nil on success or an error message.
    static func bootstrapVenv(onLine: @escaping @Sendable (String) -> Void,
                              completion: @escaping @Sendable (String?) -> Void) {
        if bundledPython != nil { completion(nil); return }
        let dir = venvDir
        try? FileManager.default.createDirectory(at: dir.deletingLastPathComponent(),
                                                  withIntermediateDirectories: true)

        Task.detached(priority: .userInitiated) {
            // Find a system python3.
            let py3 = which("python3") ?? "/usr/bin/python3"
            onLine("Using \(py3)")

            // 1. Create venv if missing.
            let pyVenv = dir.appendingPathComponent("bin/python3")
            if !FileManager.default.fileExists(atPath: pyVenv.path) {
                onLine("Creating venv at \(dir.path)…")
                let code = await runStreaming(py3, args: ["-m", "venv", dir.path], onLine: onLine)
                if code != 0 {
                    completion("venv create exited with code \(code)")
                    return
                }
            } else {
                onLine("venv already exists; reusing.")
            }

            // 2. Upgrade pip (best-effort).
            onLine("Upgrading pip…")
            _ = await runStreaming(pyVenv.path, args: ["-m", "pip", "install", "--quiet", "--upgrade", "pip"], onLine: onLine)

            // 3. Install pyobjc frameworks needed by watcher.py.
            onLine("Installing pyobjc (this is the slow part, ~30s)…")
            let code = await runStreaming(pyVenv.path, args: [
                "-m", "pip", "install", "--quiet",
                "pyobjc-framework-Quartz",
                "pyobjc-framework-Vision",
                "pyobjc-framework-Cocoa",
            ], onLine: onLine)
            if code != 0 {
                completion("pip install pyobjc exited with code \(code)")
                return
            }

            // 4. Verify import.
            onLine("Verifying pyobjc imports…")
            let verifyCode = await runStreaming(pyVenv.path,
                                                args: ["-c", "import Quartz, Vision, AppKit; print('ok')"],
                                                onLine: onLine)
            if verifyCode != 0 {
                completion("pyobjc verification failed (exit code \(verifyCode))")
                return
            }
            onLine("Python runtime ready.")
            completion(nil)
        }
    }

    /// Install (or upgrade) the global Claude hook.
    static func installHook() throws { try HookInstaller.install() }
    static func isHookInstalled() -> Bool { HookInstaller.isInstalled() }

    /// Open the Screen Recording privacy pane in System Settings.
    static func openScreenRecordingSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        NSWorkspace.shared.open(url)
    }

    /// Best-effort detection: have we successfully captured at least one frame from
    /// any previous run for this binary identity?
    static func isScreenRecordingPermissionLikelyGranted() -> Bool {
        // Heuristic: try a 1×1 capture of the primary display via CGWindowList.
        // If it returns nil, we don't have permission (CGWindowListCreateImage returns
        // a black/empty image OR nil when permission is missing — varies by OS).
        guard let screen = NSScreen.main else { return false }
        let probeRect = CGRect(x: screen.frame.midX, y: screen.frame.midY, width: 1, height: 1)
        let img = CGWindowListCreateImage(
            probeRect,
            .optionOnScreenOnly,
            kCGNullWindowID,
            .nominalResolution
        )
        return img != nil
    }

    // MARK: - First run flag

    private static let firstRunFlag = "sac.firstRunComplete"

    static var hasCompletedFirstRun: Bool {
        get { UserDefaults.standard.bool(forKey: firstRunFlag) }
        set { UserDefaults.standard.set(newValue, forKey: firstRunFlag) }
    }

    /// True if anything required is missing — we should show the sheet regardless of flag.
    static func needsSetup() -> Bool {
        !isVenvReady() || !isHookInstalled()
    }

    // MARK: - Helpers

    nonisolated private static func which(_ tool: String) -> String? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        task.arguments = [tool]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        do { try task.run(); task.waitUntilExit() } catch { return nil }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(),
                         encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return out.isEmpty ? nil : out
    }

    /// Run a process and stream each output line through `onLine`. Returns the exit code.
    private nonisolated static func runStreaming(_ path: String,
                                                  args: [String],
                                                  onLine: @escaping @Sendable (String) -> Void) async -> Int32 {
        await withCheckedContinuation { cont in
            let task = Process()
            task.executableURL = URL(fileURLWithPath: path)
            task.arguments = args
            let out = Pipe(); let err = Pipe()
            task.standardOutput = out
            task.standardError = err
            out.fileHandleForReading.readabilityHandler = { h in
                let data = h.availableData
                guard !data.isEmpty,
                      let s = String(data: data, encoding: .utf8) else { return }
                for line in s.split(separator: "\n", omittingEmptySubsequences: true) {
                    onLine(String(line))
                }
            }
            err.fileHandleForReading.readabilityHandler = { h in
                let data = h.availableData
                guard !data.isEmpty,
                      let s = String(data: data, encoding: .utf8) else { return }
                for line in s.split(separator: "\n", omittingEmptySubsequences: true) {
                    onLine(String(line))
                }
            }
            task.terminationHandler = { t in
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                cont.resume(returning: t.terminationStatus)
            }
            do { try task.run() }
            catch {
                cont.resume(returning: 127)
            }
        }
    }
}
