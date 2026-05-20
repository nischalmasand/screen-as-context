import Foundation

/// Installs a global UserPromptSubmit hook into ~/.claude/settings.json that injects
/// screen context only for projects with a live `.screen-context/daemon.pid`.
enum HookInstaller {
    static let hookSentinel = "# screen-as-context: global injector v2"
    static let legacyHookSentinels = ["# screen-as-context: global injector v1"]

    static var claudeDir: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".claude")
    }
    static var settingsURL: URL { claudeDir.appendingPathComponent("settings.json") }
    static var hookScriptURL: URL { claudeDir.appendingPathComponent("hooks/screen-as-context.sh") }

    static func isInstalled() -> Bool {
        guard FileManager.default.fileExists(atPath: hookScriptURL.path) else { return false }
        guard let s = try? String(contentsOf: hookScriptURL, encoding: .utf8) else { return false }
        return s.contains(hookSentinel)
    }

    /// True if a previous-version hook is on disk and should be upgraded.
    static func needsUpgrade() -> Bool {
        guard let s = try? String(contentsOf: hookScriptURL, encoding: .utf8) else { return false }
        if s.contains(hookSentinel) { return false }
        return legacyHookSentinels.contains(where: s.contains)
    }

    /// Call from app launch to silently bring legacy installs up to the current version.
    static func upgradeIfNeeded() {
        guard needsUpgrade() else { return }
        try? install()
    }

    static func install() throws {
        try FileManager.default.createDirectory(
            at: hookScriptURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try hookScriptBody.write(to: hookScriptURL, atomically: true, encoding: .utf8)
        // chmod +x
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o755))],
            ofItemAtPath: hookScriptURL.path
        )
        try mergeIntoSettings(addHookCommand: hookScriptURL.path)
    }

    static func uninstall() throws {
        try? FileManager.default.removeItem(at: hookScriptURL)
        try mergeIntoSettings(addHookCommand: nil)
    }

    private static func mergeIntoSettings(addHookCommand: String?) throws {
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: settingsURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = obj
        }
        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        var ups = (hooks["UserPromptSubmit"] as? [[String: Any]]) ?? []

        // Strip any prior screen-as-context entry
        ups = ups.compactMap { entry -> [String: Any]? in
            var e = entry
            if var inner = e["hooks"] as? [[String: Any]] {
                inner.removeAll { h in
                    (h["command"] as? String)?.contains("screen-as-context.sh") == true
                }
                if inner.isEmpty { return nil }
                e["hooks"] = inner
            }
            return e
        }

        if let cmd = addHookCommand {
            ups.append([
                "hooks": [[
                    "type": "command",
                    "command": cmd,
                ]]
            ])
        }

        if ups.isEmpty {
            hooks.removeValue(forKey: "UserPromptSubmit")
        } else {
            hooks["UserPromptSubmit"] = ups
        }
        if hooks.isEmpty {
            root.removeValue(forKey: "hooks")
        } else {
            root["hooks"] = hooks
        }

        let data = try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys]
        )
        try data.write(to: settingsURL, options: .atomic)
    }

    private static var hookScriptBody: String {
        #"""
        #!/usr/bin/env bash
        \#(hookSentinel)
        # Resolution order:
        #   1. $CLAUDE_PROJECT_DIR/.screen-context/daemon.pid (project-scoped)
        #   2. ~/.screen-as-context/active.json (global active watcher)
        #   3. silent no-op
        set -euo pipefail

        SESSION_CWD="${CLAUDE_PROJECT_DIR:-$(pwd)}"
        GLOBAL_ACTIVE="$HOME/.screen-as-context/active.json"

        resolve_project() {
          local proj_pid="$SESSION_CWD/.screen-context/daemon.pid"
          if [[ -f "$proj_pid" ]]; then
            local p
            p=$(cat "$proj_pid" 2>/dev/null || echo 0)
            if kill -0 "$p" 2>/dev/null; then
              echo "$SESSION_CWD"
              return 0
            fi
          fi
          if [[ -f "$GLOBAL_ACTIVE" ]]; then
            local p proj
            p=$(/usr/bin/python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("pid",""))' "$GLOBAL_ACTIVE" 2>/dev/null || echo "")
            proj=$(/usr/bin/python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("project",""))' "$GLOBAL_ACTIVE" 2>/dev/null || echo "")
            if [[ -n "$p" && -n "$proj" ]] && kill -0 "$p" 2>/dev/null; then
              echo "$proj"
              return 0
            fi
          fi
          return 1
        }

        ROOT=$(resolve_project) || exit 0
        CTX="$ROOT/.screen-context"
        OCR_LOG="$CTX/ocr.log"
        LATEST_TXT="$CTX/latest.txt"
        LATEST_PNG="$CTX/latest.png"
        CURSOR="$CTX/.hook-cursor"
        MAX_BYTES=8192

        [[ -f "$OCR_LOG" ]] || exit 0

        prev_offset=0
        [[ -f "$CURSOR" ]] && prev_offset=$(cat "$CURSOR" 2>/dev/null || echo 0)
        cur_size=$(wc -c <"$OCR_LOG" | tr -d ' ')
        if (( prev_offset > cur_size )); then prev_offset=0; fi
        new_bytes=$(( cur_size - prev_offset ))

        body=""
        if (( new_bytes > 0 )); then
          if (( new_bytes > MAX_BYTES )); then
            body=$(tail -c "$MAX_BYTES" "$OCR_LOG")
          else
            body=$(tail -c "$new_bytes" "$OCR_LOG")
          fi
        fi
        echo "$cur_size" >"$CURSOR"

        {
          printf '<screen-context>\n'
          printf 'Source: screen-as-context daemon, watching %s\n' "$ROOT"
          if [[ "$ROOT" != "$SESSION_CWD" ]]; then
            printf '(Your Claude session cwd is %s — screen context is from a different project.)\n' "$SESSION_CWD"
          fi
          if [[ -f "$LATEST_PNG" ]]; then
            printf 'Latest screenshot: %s/latest.png  (Read it as an image if visual context matters.)\n' "$CTX"
          fi
          if [[ -n "$body" ]]; then
            printf '\n--- New OCR diffs since last prompt ---\n%s\n' "$body"
          else
            printf '\n(No screen changes since last prompt.)\n'
            if [[ -f "$LATEST_TXT" ]]; then
              printf '\n--- Current window OCR (tail) ---\n'
              tail -c 2048 "$LATEST_TXT"
              printf '\n'
            fi
          fi
          printf '</screen-context>\n'
        } | /usr/bin/python3 -c '
        import json, sys
        ctx = sys.stdin.read()
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "additionalContext": ctx}}))
        '
        """#
    }
}
