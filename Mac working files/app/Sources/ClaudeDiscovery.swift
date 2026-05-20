import Foundation

enum ClaudeDiscovery {
    /// Find cwds of running `claude` CLI processes. Designed to be called from a background queue.
    static func findRunningProjectDirs() -> [String] {
        let psOut = shell("/bin/ps", ["-ax", "-o", "pid=,command="], timeout: 1.5)
        guard !psOut.isEmpty else { return [] }
        var pids: [Int32] = []
        for line in psOut.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2,
                  let pid = Int32(parts[0].trimmingCharacters(in: .whitespaces)) else { continue }
            let cmd = String(parts[1]).lowercased()
            let isClaudeCLI = (cmd.contains("/claude") || cmd.hasPrefix("claude "))
                && !cmd.contains("claude.app")
                && !cmd.contains("screenascontext")
            if isClaudeCLI {
                pids.append(pid)
            }
        }
        var cwds = Set<String>()
        for pid in pids {
            if let cwd = lsofCwd(pid: pid) {
                cwds.insert(cwd)
            }
        }
        return Array(cwds).sorted()
    }

    private static func lsofCwd(pid: Int32) -> String? {
        let out = shell("/usr/sbin/lsof", ["-a", "-p", "\(pid)", "-d", "cwd", "-Fn"], timeout: 1.0)
        for line in out.split(separator: "\n") {
            if line.hasPrefix("n") {
                return String(line.dropFirst())
            }
        }
        return nil
    }

    /// Run a process with a hard timeout. Returns whatever stdout is captured before exit/kill.
    private static func shell(_ path: String, _ args: [String], timeout: TimeInterval) -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = args
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        do {
            try task.run()
        } catch {
            return ""
        }

        let deadline = Date().addingTimeInterval(timeout)
        while task.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if task.isRunning {
            task.terminate()
            // Brief grace period for terminate to take effect.
            let killDeadline = Date().addingTimeInterval(0.2)
            while task.isRunning && Date() < killDeadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        let data = pipe.fileHandleForReading.availableData
        return String(data: data, encoding: .utf8) ?? ""
    }
}
