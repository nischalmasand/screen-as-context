import Foundation

/// Installs a UserPromptSubmit hook into ~/.claude/settings.json. The hook only
/// reads the current Claude project's live `.screen-context` directory.
enum HookInstaller {
    static let hookSentinel = "# screen-as-context: project injector v5"
    static let legacyHookSentinels = [
        "# screen-as-context: global injector v1",
        "# screen-as-context: global injector v2",
        "# screen-as-context: project injector v3",
        "# screen-as-context: project injector v4",
    ]

    static var claudeDir: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".claude")
    }
    static var settingsURL: URL { claudeDir.appendingPathComponent("settings.json") }
    static var hookScriptURL: URL { claudeDir.appendingPathComponent("hooks/screen-as-context.sh") }

    static func isInstalled() -> Bool {
        guard FileManager.default.fileExists(atPath: hookScriptURL.path) else { return false }
        guard let s = try? String(contentsOf: hookScriptURL, encoding: .utf8) else { return false }
        guard s.contains(hookSentinel),
              let root = try? loadSettingsRoot() else { return false }
        return settingsContainHook(root, command: hookScriptURL.path)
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
        // Validate the user's existing settings before touching either file.
        // A malformed or unexpected settings structure must never be replaced.
        _ = try loadSettingsRoot()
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
        // Update settings first. If they are malformed, leave the working hook
        // script in place and report the problem instead of creating a half-state.
        try mergeIntoSettings(addHookCommand: nil)
        try? FileManager.default.removeItem(at: hookScriptURL)
    }

    private static func loadSettingsRoot() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: settingsURL.path) else {
            return [:]
        }
        do {
            let data = try Data(contentsOf: settingsURL)
            let value = try JSONSerialization.jsonObject(with: data)
            guard let root = value as? [String: Any] else {
                throw NSError(domain: "HookInstaller", code: 10, userInfo: [
                    NSLocalizedDescriptionKey:
                        "Claude's settings file is not a JSON object. Screen as Context left it unchanged: \(settingsURL.path)"
                ])
            }
            return root
        } catch let error as NSError where error.domain == "HookInstaller" {
            throw error
        } catch {
            throw NSError(domain: "HookInstaller", code: 11, userInfo: [
                NSLocalizedDescriptionKey:
                    "Claude's settings file could not be read safely. Screen as Context left it unchanged: \(settingsURL.path)",
                NSUnderlyingErrorKey: error,
            ])
        }
    }

    private static func settingsContainHook(
        _ root: [String: Any],
        command: String
    ) -> Bool {
        guard let hooks = root["hooks"] as? [String: Any],
              let submissions = hooks["UserPromptSubmit"] as? [[String: Any]] else {
            return false
        }
        return submissions.contains { entry in
            guard let inner = entry["hooks"] as? [[String: Any]] else { return false }
            return inner.contains { ($0["command"] as? String) == command }
        }
    }

    private static func mergeIntoSettings(addHookCommand: String?) throws {
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        var root = try loadSettingsRoot()

        let hooks: [String: Any]
        if let existing = root["hooks"] {
            guard let dictionary = existing as? [String: Any] else {
                throw NSError(domain: "HookInstaller", code: 12, userInfo: [
                    NSLocalizedDescriptionKey:
                        "Claude's “hooks” setting has an unexpected format. Screen as Context left settings unchanged."
                ])
            }
            hooks = dictionary
        } else {
            hooks = [:]
        }
        var updatedHooks = hooks

        var ups: [[String: Any]]
        if let existing = hooks["UserPromptSubmit"] {
            guard let array = existing as? [[String: Any]] else {
                throw NSError(domain: "HookInstaller", code: 13, userInfo: [
                    NSLocalizedDescriptionKey:
                        "Claude's “UserPromptSubmit” hooks have an unexpected format. Screen as Context left settings unchanged."
                ])
            }
            ups = array
        } else {
            ups = []
        }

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
            updatedHooks.removeValue(forKey: "UserPromptSubmit")
        } else {
            updatedHooks["UserPromptSubmit"] = ups
        }
        if updatedHooks.isEmpty {
            root.removeValue(forKey: "hooks")
        } else {
            root["hooks"] = updatedHooks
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
        # Project-only, per-Claude-session screen-context injector.
        set -euo pipefail

        HOOK_PY="$HOME/.screen-as-context/venv/bin/python3"
        if [[ ! -x "$HOOK_PY" ]]; then
          HOOK_PY="$(command -v python3 2>/dev/null || true)"
        fi
        [[ -n "$HOOK_PY" && -x "$HOOK_PY" ]] || exit 0

        HOOK_INPUT="$(cat || true)"
        SESSION_META="$(
          printf '%s' "$HOOK_INPUT" | "$HOOK_PY" -c '
        import json, os, sys
        try:
            data = json.loads(sys.stdin.read() or "{}")
        except Exception:
            data = {}
        print(data.get("session_id") or os.environ.get("CLAUDE_CODE_SESSION_ID") or os.getppid())
        print(data.get("cwd") or "")
        ' 2>/dev/null
        )"
        SESSION_ID="$(printf '%s\n' "$SESSION_META" | /usr/bin/sed -n '1p')"
        INPUT_CWD="$(printf '%s\n' "$SESSION_META" | /usr/bin/sed -n '2p')"
        SESSION_CWD="${CLAUDE_PROJECT_DIR:-${INPUT_CWD:-$(pwd)}}"
        ROOT="$(cd "$SESSION_CWD" 2>/dev/null && pwd -P)" || exit 0
        CTX="$ROOT/.screen-context"
        PID_FILE="$CTX/daemon.pid"
        OCR_LOG="$CTX/ocr.log"
        LATEST_TXT="$CTX/latest.txt"
        LATEST_PNG="$CTX/latest.png"
        MAX_BYTES=8192

        [[ -f "$PID_FILE" ]] || exit 0
        PID="$(cat "$PID_FILE" 2>/dev/null || true)"
        [[ "$PID" =~ ^[0-9]+$ ]] || exit 0
        kill -0 "$PID" 2>/dev/null || exit 0
        COMMAND="$(/bin/ps -p "$PID" -o command= 2>/dev/null || true)"
        if [[ "$COMMAND" != *"watcher.py --project $ROOT --interval "* &&
              "$COMMAND" != *"watcher.py --project $SESSION_CWD --interval "* ]]; then
          exit 0
        fi

        SAFE_SESSION="$(printf '%s' "$SESSION_ID" | /usr/bin/tr -c '[:alnum:]_.-' '_')"
        [[ -n "$SAFE_SESSION" ]] || SAFE_SESSION="session-$$"
        CURSOR_DIR="$CTX/.hook-cursors"
        /bin/mkdir -p "$CURSOR_DIR"
        CURSOR="$CURSOR_DIR/$SAFE_SESSION"

        prev_offset=0
        [[ -f "$CURSOR" ]] && prev_offset=$(cat "$CURSOR" 2>/dev/null || echo 0)
        cur_size=0
        if [[ -f "$OCR_LOG" ]]; then
          cur_size=$(wc -c <"$OCR_LOG" | tr -d ' ')
        fi
        [[ "$prev_offset" =~ ^[0-9]+$ ]] || prev_offset=0
        [[ "$cur_size" =~ ^[0-9]+$ ]] || cur_size=0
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
        printf '%s\n' "$cur_size" >"$CURSOR.tmp.$$"
        /bin/mv -f "$CURSOR.tmp.$$" "$CURSOR"

        {
          printf '<screen-context>\n'
          printf 'Source: screen-as-context daemon, watching %s\n' "$ROOT"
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
        } | "$HOOK_PY" -c '
        import json, sys
        ctx = sys.stdin.read()
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "additionalContext": ctx}}))
        '
        """#
    }
}
