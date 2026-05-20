#!/usr/bin/env bash
# UserPromptSubmit hook: inject recent screen OCR diffs as additionalContext.
# No-op when watcher daemon isn't running. Caps injected text at ~8 KB.
set -euo pipefail

ROOT="${CLAUDE_PROJECT_DIR:-$(pwd)}"
CTX="$ROOT/.screen-context"
PID_FILE="$CTX/daemon.pid"
OCR_LOG="$CTX/ocr.log"
LATEST_TXT="$CTX/latest.txt"
LATEST_PNG="$CTX/latest.png"
CURSOR="$CTX/.hook-cursor"
MAX_BYTES=8192

# No daemon → silent no-op.
if [[ ! -f "$PID_FILE" ]] || ! kill -0 "$(cat "$PID_FILE" 2>/dev/null || echo 0)" 2>/dev/null; then
  exit 0
fi
[[ -f "$OCR_LOG" ]] || exit 0

# Read cursor (byte offset of last injection); default 0.
prev_offset=0
[[ -f "$CURSOR" ]] && prev_offset=$(cat "$CURSOR" 2>/dev/null || echo 0)
cur_size=$(wc -c <"$OCR_LOG" | tr -d ' ')

# Log rotated/shrunk → reset cursor.
if (( prev_offset > cur_size )); then
  prev_offset=0
fi

new_bytes=$(( cur_size - prev_offset ))
if (( new_bytes <= 0 )); then
  # No new diff since last prompt — still surface latest screenshot path + small tail of latest.txt
  body=""
else
  # Pull new region; cap to MAX_BYTES (keep most recent tail if oversized).
  if (( new_bytes > MAX_BYTES )); then
    body=$(tail -c "$MAX_BYTES" "$OCR_LOG")
  else
    body=$(tail -c "$new_bytes" "$OCR_LOG")
  fi
fi

echo "$cur_size" >"$CURSOR"

# Build context block.
{
  printf '<screen-context>\n'
  printf 'Source: active-window screen watcher (auto-injected).\n'
  if [[ -f "$LATEST_PNG" ]]; then
    rel_png=".screen-context/latest.png"
    printf 'Latest screenshot: %s  (Read it as an image if visual context matters.)\n' "$rel_png"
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
} | python3 -c '
import json, sys
ctx = sys.stdin.read()
print(json.dumps({
    "hookSpecificOutput": {
        "hookEventName": "UserPromptSubmit",
        "additionalContext": ctx,
    }
}))
'
