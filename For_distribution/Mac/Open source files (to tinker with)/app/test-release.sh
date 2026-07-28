#!/usr/bin/env bash
# End-to-end release gate for the macOS app.
# Requires Screen Recording access for the current ScreenAsContext.app build.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
APP="$ROOT/build/ScreenAsContext.app"
EXECUTABLE="$APP/Contents/MacOS/ScreenAsContext"
WATCHER="$APP/Contents/Resources/watcher.py"
PYTHON_BIN="$HOME/.screen-as-context/venv/bin/python3"
HOOK="$HOME/.claude/hooks/screen-as-context.sh"
TEST_ROOT="$(mktemp -d /tmp/sac-release-test.XXXXXX)"
DEBUG_LOG="/tmp/screenascontext-debug.log"
CURRENT_PROJECT=""
CURRENT_STOP_FILE=""
CURRENT_NORMAL_STOP_FILE=""
CURRENT_RESULT_FILE=""

cleanup() {
  if [[ -n "$CURRENT_STOP_FILE" ]]; then
    : >"$CURRENT_STOP_FILE" 2>/dev/null || true
  fi
  pkill -f "$EXECUTABLE" 2>/dev/null || true
  pkill -f "$WATCHER" 2>/dev/null || true
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

wait_for_nonempty_file() {
  local path="$1"
  local seconds="$2"
  local i
  for ((i = 0; i < seconds * 2; i++)); do
    [[ -s "$path" ]] && return 0
    sleep 0.5
  done
  return 1
}

wait_for_path() {
  local path="$1"
  local seconds="$2"
  local i
  for ((i = 0; i < seconds * 2; i++)); do
    [[ -e "$path" ]] && return 0
    sleep 0.5
  done
  return 1
}

wait_for_file_contains() {
  local path="$1"
  local pattern="$2"
  local seconds="$3"
  local i
  for ((i = 0; i < seconds * 4; i++)); do
    if [[ -f "$path" ]] && grep -q "$pattern" "$path"; then return 0; fi
    sleep 0.25
  done
  return 1
}

wait_for_absence() {
  local path="$1"
  local seconds="$2"
  local i
  for ((i = 0; i < seconds * 4; i++)); do
    [[ ! -e "$path" ]] && return 0
    sleep 0.25
  done
  return 1
}

wait_for_finder_context() {
  local context_file="$1"
  local seconds="$2"
  local i
  for ((i = 0; i < seconds * 2; i++)); do
    /usr/bin/osascript -e 'tell application "Finder" to activate' >/dev/null 2>&1 || true
    if [[ -s "$context_file" ]] &&
       head -1 "$context_file" | grep -Eq '^# Screen Context — Finder( —|$)'; then
      return 0
    fi
    sleep 0.5
  done
  return 1
}

assert_no_cursor_rule() {
  local project="$1"
  [[ ! -e "$project/.cursorrules" ]] ||
    fail "watching modified the project's .cursorrules"
}

start_capture_mode() {
  local label="$1"
  local capture_interval="$2"
  shift 2

  CURRENT_PROJECT="$TEST_ROOT/$label"
  CURRENT_STOP_FILE="$CURRENT_PROJECT/.request-app-stop"
  CURRENT_NORMAL_STOP_FILE="$CURRENT_PROJECT/.request-watcher-stop"
  CURRENT_RESULT_FILE="$CURRENT_PROJECT/.self-test-result"
  mkdir -p "$CURRENT_PROJECT"
  rm -f "$CURRENT_STOP_FILE" "$CURRENT_NORMAL_STOP_FILE" \
    "$CURRENT_NORMAL_STOP_FILE.done" "$CURRENT_NORMAL_STOP_FILE.failed" \
    "$CURRENT_RESULT_FILE"
  rm -f "$DEBUG_LOG"

  open -n "$APP" --args \
    --sac-test-project "$CURRENT_PROJECT" \
    --sac-test-interval "$capture_interval" \
    --sac-test-stop-file "$CURRENT_STOP_FILE" \
    --sac-test-normal-stop-file "$CURRENT_NORMAL_STOP_FILE" \
    --sac-test-result-file "$CURRENT_RESULT_FILE" \
    "$@"

  if ! wait_for_nonempty_file "$CURRENT_PROJECT/.screen-context/daemon.pid" 8; then
    if [[ -f "$DEBUG_LOG" ]] &&
       grep -q "Screen Recording access is required" "$DEBUG_LOG"; then
      fail "Screen Recording access is missing. Enable Screen as Context in System Settings and rerun."
    fi
    tail -30 "$DEBUG_LOG" 2>/dev/null || true
    fail "$label did not start its watcher"
  fi
  wait_for_file_contains "$CURRENT_RESULT_FILE" '^started$' 5 ||
    fail "$label did not report a successful app-driven start"
}

verify_capture() {
  local label="$1"
  local expect_finder="$2"
  local context="$CURRENT_PROJECT/.screen-context"

  if [[ "$expect_finder" == "yes" ]]; then
    open -a Finder "$HOME"
    wait_for_finder_context "$context/CONTEXT.md" 30 || {
      tail -30 "$context/daemon.log" 2>/dev/null || true
      head -3 "$context/CONTEXT.md" 2>/dev/null || true
      fail "$label did not capture Finder"
    }
  else
    wait_for_nonempty_file "$context/CONTEXT.md" 30 ||
      fail "$label produced no CONTEXT.md"
  fi

  wait_for_nonempty_file "$context/latest.png" 15 ||
    fail "$label produced no screenshot"
  wait_for_path "$context/latest.txt" 30 ||
    fail "$label produced no OCR text file"
  if [[ "$expect_finder" == "yes" ]]; then
    wait_for_nonempty_file "$context/latest.txt" 20 ||
      fail "$label captured Finder but OCR returned no text"
  fi
  ! grep -Eq "Traceback|tick error|capture failed|Vision OCR failed" \
    "$context/daemon.log" ||
    fail "$label logged a capture or OCR error"
  assert_no_cursor_rule "$CURRENT_PROJECT"

  local png_size
  png_size="$(stat -f '%z' "$context/latest.png")"
  echo "PASS: $label captured the expected target (${png_size} bytes)"
}

stop_current_app() {
  local project="$CURRENT_PROJECT"
  local watcher_pid
  watcher_pid="$(cat "$project/.screen-context/daemon.pid")"
  : >"$CURRENT_NORMAL_STOP_FILE"
  wait_for_path "$CURRENT_NORMAL_STOP_FILE.done" 8 || {
    cat "$CURRENT_NORMAL_STOP_FILE.failed" 2>/dev/null || true
    fail "normal Stop did not complete"
  }
  if kill -0 "$watcher_pid" 2>/dev/null; then
    fail "normal Stop returned while watcher pid $watcher_pid was still alive"
  fi
  wait_for_absence "$project/.screen-context/daemon.pid" 5 ||
    fail "normal Stop left daemon.pid behind"
  echo "PASS: normal Stop ended the recorded watcher process"

  : >"$CURRENT_STOP_FILE"
  local i
  for ((i = 0; i < 60; i++)); do
    pgrep -f "$EXECUTABLE" >/dev/null 2>&1 || break
    sleep 0.25
  done
  pgrep -f "$EXECUTABLE" >/dev/null 2>&1 &&
    fail "app did not stop cleanly"
  wait_for_absence "$project/.screen-context/daemon.pid" 10 ||
    fail "watcher left daemon.pid behind"
  assert_no_cursor_rule "$project"
  echo "PASS: watcher stopped cleanly"
  CURRENT_PROJECT=""
  CURRENT_STOP_FILE=""
  CURRENT_NORMAL_STOP_FILE=""
  CURRENT_RESULT_FILE=""
}

quit_current_app() {
  : >"$CURRENT_STOP_FILE"
  local i
  for ((i = 0; i < 60; i++)); do
    pgrep -f "$EXECUTABLE" >/dev/null 2>&1 || break
    sleep 0.25
  done
  pgrep -f "$EXECUTABLE" >/dev/null 2>&1 &&
    fail "app did not quit cleanly"
  CURRENT_PROJECT=""
  CURRENT_STOP_FILE=""
  CURRENT_NORMAL_STOP_FILE=""
  CURRENT_RESULT_FILE=""
}

hook_call() {
  local project="$1"
  local session="$2"
  local output="$3"
  printf '{"session_id":"%s","cwd":"%s","hook_event_name":"UserPromptSubmit"}' \
    "$session" "$project" |
    CLAUDE_PROJECT_DIR="$project" bash "$HOOK" >"$output"
}

assert_hook_context() {
  local output="$1"
  local project="$2"
  /usr/bin/python3 - "$output" "$project" <<'PY'
import json
import os
import sys

data = json.load(open(sys.argv[1]))
context = data["hookSpecificOutput"]["additionalContext"]
assert data["hookSpecificOutput"]["hookEventName"] == "UserPromptSubmit"
assert "<screen-context>" in context
assert "Latest screenshot:" in context
assert os.path.realpath(sys.argv[2]) in context
print("PASS: Claude hook injected live project context")
PY
}

assert_both_hooks_received_ocr() {
  local output_a="$1"
  local output_b="$2"
  local ocr_log="$3"
  /usr/bin/python3 - "$output_a" "$output_b" "$ocr_log" <<'PY'
import json
import sys

contexts = [
    json.load(open(path))["hookSpecificOutput"]["additionalContext"]
    for path in sys.argv[1:3]
]
tail = open(sys.argv[3], encoding="utf-8", errors="replace").read()[-8000:]
added = [
    line[1:].strip()
    for line in tail.splitlines()
    if line.startswith("+") and not line.startswith("+++") and len(line[1:].strip()) >= 3
]
assert added, "real OCR log contains no added text"
for context in contexts:
    assert "--- New OCR diffs since last prompt ---" in context
    assert any(text in context for text in added), "session did not receive real OCR text"
print("PASS: both Claude sessions received the same real OCR change independently")
PY
}

app_process_count() {
  { pgrep -f "$EXECUTABLE" 2>/dev/null || true; } | wc -l | tr -d ' '
}

echo "=== Build ==="
if [[ "${SAC_SKIP_BUILD:-0}" != "1" ]]; then
  "$HERE/build.sh"
fi

echo
echo "=== Static bundle checks ==="
codesign --verify --deep --strict --verbose=2 "$APP"
[[ "$(lipo -archs "$EXECUTABLE")" == *arm64* ]] ||
  fail "arm64 architecture missing"
[[ "$(lipo -archs "$EXECUTABLE")" == *x86_64* ]] ||
  fail "x86_64 architecture missing"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' \
      "$APP/Contents/Info.plist")" == "14.0" ]] ||
  fail "Info.plist minimum system version is not 14.0"
cmp -s "$ROOT/watcher.py" "$WATCHER" ||
  fail "bundled watcher does not match source"
/usr/bin/python3 -c \
  "import ast; ast.parse(open('$WATCHER').read()); print('PASS: Python 3.9 parse')"
[[ -x "$PYTHON_BIN" ]] || fail "shared OCR runtime is missing; run first-time setup"
"$PYTHON_BIN" -c \
  "import Quartz, Vision, AppKit; print('PASS: OCR runtime imports')"
echo "PASS: valid universal macOS bundle"

cleanup

echo
echo "=== Invalid configuration rejection ==="
INVALID_PROJECT="$TEST_ROOT/invalid-region"
mkdir -p "$INVALID_PROJECT"
if "$PYTHON_BIN" "$WATCHER" \
  --project "$INVALID_PROJECT" --region "bad-value" >/dev/null 2>&1; then
  fail "watcher accepted a malformed region"
fi
[[ ! -e "$INVALID_PROJECT/.screen-context/daemon.pid" ]] ||
  fail "malformed region created a daemon PID"
echo "PASS: malformed region rejected"

echo
echo "=== Simultaneous app starts ==="
CONCURRENT_PROJECT="$TEST_ROOT/concurrent-start"
CONCURRENT_RESULT_A="$CONCURRENT_PROJECT/result-a"
CONCURRENT_RESULT_B="$CONCURRENT_PROJECT/result-b"
CONCURRENT_QUIT_A="$CONCURRENT_PROJECT/quit-a"
CONCURRENT_QUIT_B="$CONCURRENT_PROJECT/quit-b"
mkdir -p "$CONCURRENT_PROJECT"
open -n "$APP" --args \
  --sac-test-project "$CONCURRENT_PROJECT" \
  --sac-test-interval 30 \
  --sac-test-pin Finder \
  --sac-test-start-delay 1.5 \
  --sac-test-result-file "$CONCURRENT_RESULT_A" \
  --sac-test-stop-file "$CONCURRENT_QUIT_A"
sleep 0.2
open -n "$APP" --args \
  --sac-test-project "$CONCURRENT_PROJECT" \
  --sac-test-interval 30 \
  --sac-test-pin Finder \
  --sac-test-result-file "$CONCURRENT_RESULT_B" \
  --sac-test-stop-file "$CONCURRENT_QUIT_B"
wait_for_nonempty_file "$CONCURRENT_RESULT_A" 8 ||
  fail "first concurrent app produced no result"
wait_for_nonempty_file "$CONCURRENT_RESULT_B" 8 ||
  fail "second concurrent app produced no result"
STARTED_COUNT="$(
  grep -h -c '^started$' "$CONCURRENT_RESULT_A" "$CONCURRENT_RESULT_B" |
    awk '{sum += $1} END {print sum + 0}'
)"
FAILED_COUNT="$(
  grep -h -c '^start-failed:' "$CONCURRENT_RESULT_A" "$CONCURRENT_RESULT_B" |
    awk '{sum += $1} END {print sum + 0}'
)"
[[ "$STARTED_COUNT" == "1" && "$FAILED_COUNT" == "1" ]] || {
  cat "$CONCURRENT_RESULT_A" "$CONCURRENT_RESULT_B"
  fail "simultaneous starts did not produce exactly one watcher owner"
}
CONCURRENT_PID="$(cat "$CONCURRENT_PROJECT/.screen-context/daemon.pid")"
kill -0 "$CONCURRENT_PID" 2>/dev/null ||
  fail "the winning simultaneous watcher is not alive"
CONCURRENT_WATCHERS="$(
  { pgrep -f "$WATCHER --project $CONCURRENT_PROJECT" 2>/dev/null || true; } |
    wc -l | tr -d ' '
)"
[[ "$CONCURRENT_WATCHERS" == "1" ]] ||
  fail "simultaneous starts left $CONCURRENT_WATCHERS watcher processes"
: >"$CONCURRENT_QUIT_A"
: >"$CONCURRENT_QUIT_B"
for _ in {1..60}; do
  [[ "$(app_process_count)" == "0" ]] && break
  sleep 0.25
done
[[ "$(app_process_count)" == "0" ]] ||
  fail "simultaneous-start app instances did not quit"
if kill -0 "$CONCURRENT_PID" 2>/dev/null; then
  fail "simultaneous-start watcher survived both app quits"
fi
wait_for_absence "$CONCURRENT_PROJECT/.screen-context/daemon.pid" 5 ||
  fail "simultaneous-start test left daemon.pid behind"
echo "PASS: simultaneous app starts produce one visible, owned watcher"

echo
echo "=== Active-window capture ==="
start_capture_mode active-window 1
verify_capture active-window yes
stop_current_app

echo
echo "=== Pinned-app capture and project lock ==="
open -a Finder "$HOME"
start_capture_mode pinned-finder 30 --sac-test-pin Finder
verify_capture pinned-finder yes
PINNED_PID="$(cat "$CURRENT_PROJECT/.screen-context/daemon.pid")"
if "$PYTHON_BIN" "$WATCHER" \
  --project "$CURRENT_PROJECT" --interval 1 --pin-app Finder \
  >>"$CURRENT_PROJECT/.screen-context/duplicate.log" 2>&1; then
  fail "a second watcher was allowed to own the same project"
fi
[[ "$(cat "$CURRENT_PROJECT/.screen-context/daemon.pid")" == "$PINNED_PID" ]] ||
  fail "duplicate watcher changed the live PID"
echo "PASS: duplicate watcher rejected without disturbing the live watcher"

DUPLICATE_RESULT="$CURRENT_PROJECT/.duplicate-app-result"
DUPLICATE_QUIT="$CURRENT_PROJECT/.duplicate-app-quit"
rm -f "$DUPLICATE_RESULT" "$DUPLICATE_QUIT"
open -n "$APP" --args \
  --sac-test-project "$CURRENT_PROJECT" \
  --sac-test-interval 1 \
  --sac-test-pin Finder \
  --sac-test-stop-file "$DUPLICATE_QUIT" \
  --sac-test-result-file "$DUPLICATE_RESULT"
wait_for_file_contains "$DUPLICATE_RESULT" '^start-failed:' 8 ||
  fail "a second app instance did not reject the already-watched project"
grep -Eq 'already being watched|live watcher' "$DUPLICATE_RESULT" ||
  fail "second app failed for an unexpected reason"
[[ "$(cat "$CURRENT_PROJECT/.screen-context/daemon.pid")" == "$PINNED_PID" ]] ||
  fail "second app hid or replaced the original watcher PID"
kill -0 "$PINNED_PID" 2>/dev/null ||
  fail "second app disturbed the original watcher"
: >"$DUPLICATE_QUIT"
for _ in {1..40}; do
  [[ "$(app_process_count)" -le 1 ]] && break
  sleep 0.25
done
[[ "$(app_process_count)" -le 1 ]] ||
  fail "duplicate app instance did not quit"
echo "PASS: a second app cannot hide an existing project watcher"

echo
echo "=== Claude hook isolation ==="
[[ -x "$HOOK" ]] || fail "Claude hook is not installed"
grep -q "# screen-as-context: project injector v5" "$HOOK" ||
  fail "Claude hook was not upgraded to project injector v5"

HOOK_A="$TEST_ROOT/hook-a.json"
HOOK_B="$TEST_ROOT/hook-b.json"
hook_call "$CURRENT_PROJECT" "release-session-a" "$HOOK_A"
hook_call "$CURRENT_PROJECT" "release-session-b" "$HOOK_B"
assert_hook_context "$HOOK_A" "$CURRENT_PROJECT"
assert_hook_context "$HOOK_B" "$CURRENT_PROJECT"
assert_both_hooks_received_ocr \
  "$HOOK_A" "$HOOK_B" "$CURRENT_PROJECT/.screen-context/ocr.log"
[[ -f "$CURRENT_PROJECT/.screen-context/.hook-cursors/release-session-a" ]]
[[ -f "$CURRENT_PROJECT/.screen-context/.hook-cursors/release-session-b" ]]
echo "PASS: independent Claude sessions keep independent cursors"

OCR_LOG="$CURRENT_PROJECT/.screen-context/ocr.log"
OCR_HOLD="$CURRENT_PROJECT/.screen-context/ocr.log.release-test-hold"
if [[ -f "$OCR_LOG" ]]; then mv "$OCR_LOG" "$OCR_HOLD"; fi
hook_call "$CURRENT_PROJECT" "release-session-no-ocr" "$TEST_ROOT/hook-no-ocr.json"
if [[ -f "$OCR_HOLD" ]]; then mv "$OCR_HOLD" "$OCR_LOG"; fi
assert_hook_context "$TEST_ROOT/hook-no-ocr.json" "$CURRENT_PROJECT"
echo "PASS: hook still shares the screenshot when no OCR diff log exists"

UNRELATED="$TEST_ROOT/unrelated-project"
mkdir -p "$UNRELATED"
hook_call "$UNRELATED" "release-unrelated" "$TEST_ROOT/hook-unrelated.out"
[[ ! -s "$TEST_ROOT/hook-unrelated.out" ]] ||
  fail "hook leaked context into an unrelated project"

FAKE="$TEST_ROOT/fake-pid-project"
mkdir -p "$FAKE/.screen-context"
printf '%s\n' "$$" >"$FAKE/.screen-context/daemon.pid"
hook_call "$FAKE" "release-fake" "$TEST_ROOT/hook-fake.out"
[[ ! -s "$TEST_ROOT/hook-fake.out" ]] ||
  fail "hook trusted an unrelated live PID"

PREFIX_PROJECT="${CURRENT_PROJECT%-finder}"
mkdir -p "$PREFIX_PROJECT/.screen-context"
printf '%s\n' "$PINNED_PID" >"$PREFIX_PROJECT/.screen-context/daemon.pid"
hook_call "$PREFIX_PROJECT" "release-prefix" "$TEST_ROOT/hook-prefix.out"
[[ ! -s "$TEST_ROOT/hook-prefix.out" ]] ||
  fail "hook confused a project with a longer path sharing the same prefix"
cp "$ROOT/wctl" "$PREFIX_PROJECT/wctl"
chmod +x "$PREFIX_PROJECT/wctl"
if "$PREFIX_PROJECT/wctl" status >"$TEST_ROOT/wctl-prefix.out" 2>&1; then
  fail "wctl accepted a watcher from a longer project path"
fi
grep -q "refusing" "$TEST_ROOT/wctl-prefix.out" ||
  fail "wctl prefix rejection did not fail closed"
echo "PASS: unrelated, fake-PID, and path-prefix projects receive no context"
stop_current_app

echo
echo "=== OCR failure and stalled-capture UI ==="
start_capture_mode forced-ocr-failure 0.5 \
  --sac-test-pin Finder \
  --sac-test-force-ocr-failure
FAILED_WATCHER_PID="$(cat "$CURRENT_PROJECT/.screen-context/daemon.pid")"
wait_for_file_contains "$CURRENT_RESULT_FILE" '^runtime-error:' 20 || {
  tail -30 "$CURRENT_PROJECT/.screen-context/daemon.log" 2>/dev/null || true
  fail "the app did not surface a forced OCR stall"
}
grep -q "No fresh capture arrived" "$CURRENT_RESULT_FILE" ||
  fail "stalled capture surfaced the wrong user-facing error"
grep -q "Vision OCR failed: forced release-test failure" \
  "$CURRENT_PROJECT/.screen-context/daemon.log" ||
  fail "forced OCR failure was not logged"
if kill -0 "$FAILED_WATCHER_PID" 2>/dev/null; then
  fail "stalled capture UI left the watcher alive"
fi
wait_for_absence "$CURRENT_PROJECT/.screen-context/daemon.pid" 5 ||
  fail "stalled capture UI left daemon.pid behind"
echo "PASS: OCR failure clears watching state, surfaces an error, and stops capture"
quit_current_app

echo
echo "=== Fixed-region capture ==="
start_capture_mode fixed-region 1 --sac-test-region 100,100,600,400
verify_capture fixed-region no
grep -q "Region 600×400" \
  "$CURRENT_PROJECT/.screen-context/CONTEXT.md" ||
  fail "region metadata is missing from CONTEXT.md"
WIDTH="$(sips -g pixelWidth "$CURRENT_PROJECT/.screen-context/latest.png" |
  awk '/pixelWidth/ {print $2}')"
HEIGHT="$(sips -g pixelHeight "$CURRENT_PROJECT/.screen-context/latest.png" |
  awk '/pixelHeight/ {print $2}')"
if ! {
  [[ "$WIDTH" == "600" && "$HEIGHT" == "400" ]] ||
    [[ "$WIDTH" == "1200" && "$HEIGHT" == "800" ]]
}; then
  fail "region PNG is ${WIDTH}×${HEIGHT}; expected 600×400 points at 1× or 2× display scale"
fi
echo "PASS: region metadata and PNG dimensions (${WIDTH}×${HEIGHT} pixels)"
stop_current_app

echo
echo "ALL RELEASE TESTS PASSED"
echo "Test artifacts: $TEST_ROOT"
