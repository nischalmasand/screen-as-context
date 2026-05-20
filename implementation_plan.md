# Implementation Plan — Automatic Cursor Rule Generator

We want to make the "Secret Helper" experience completely automatic for **Cursor** and other AI agents (like me!). Today, a Claude Code user gets automatic screen context via a shell hook. For Cursor and agents, we can achieve this same zero-touch magic by automatically maintaining a `.cursorrules` file at the root of the watched project.

## User Review Required

> [!IMPORTANT]
> - **File Modification**: The app will automatically write a `.cursorrules` file in the root of the project you are watching.
> - **Coexistence**: If you already have a `.cursorrules` file, the app will **not** overwrite it. Instead, it will cleanly append/insert its block at the bottom, and cleanly remove it when you click **Stop watching**.
> - **Self-Cleaning**: When the watcher daemon exits cleanly, it will automatically strip its rule block from your `.cursorrules` file so your repository stays clean.

## Proposed Changes

We will modify the Python capture daemon (`watcher.py`) so that the block management is handled natively by the daemon (which owns the start/stop lifecycle).

### [Component] Python Capture Daemon

#### [MODIFY] [watcher.py](file:///Users/nischal.masand/Desktop/Work/Experiments/screen%20as%20context/Mac%20working%20files/watcher.py)
* Add a helper to write the Cursor rule block into the project's `.cursorrules` file when starting.
* Add a helper to cleanly strip the Cursor rule block from `.cursorrules` when stopping (in `cleanup_pid_files`).

##### The Cursor Rule Block
```markdown
# >>> SCREEN AS CONTEXT RULE START >>>
# This block is automatically managed by the Screen as Context app. Do not edit.
# If .screen-context/CONTEXT.md exists and has a fresh timestamp, always read it
# to get the real-time visual and OCR context of the user's active window/IDE.
# <<< SCREEN AS CONTEXT RULE END <<<
```

---

## Step-by-Step Implementation Code

### 1. Modifying `write_pid_files()` in `watcher.py`
We will append or insert this block into `.cursorrules` in the project root:
```python
CURSORRULES = ROOT / ".cursorrules"

RULE_START = "# >>> SCREEN AS CONTEXT RULE START >>>"
RULE_END = "# <<< SCREEN AS CONTEXT RULE END <<<"

RULE_BLOCK = f"""{RULE_START}
# This block is automatically managed by the Screen as Context app. Do not edit.
# Whenever the user asks questions or issues instructions:
# If '.screen-context/CONTEXT.md' exists, always read it in the background
# to get the real-time visual and text context of the user's active window/IDE.
{RULE_END}
"""

def manage_cursorrules_install() -> None:
    try:
        content = ""
        if CURSORRULES.exists():
            content = CURSORRULES.read_text(encoding="utf-8", errors="replace")
        
        # If our rule is already there, do nothing
        if RULE_START in content:
            return
            
        # Append the rule block to the file
        new_content = content
        if new_content and not new_content.endswith("\n"):
            new_content += "\n"
        new_content += RULE_BLOCK
        CURSORRULES.write_text(new_content, encoding="utf-8")
        log("installed Cursor rule block into .cursorrules")
    except Exception as e:
        log(f"failed to manage .cursorrules install: {e}")
```

### 2. Modifying `cleanup_pid_files()` in `watcher.py`
We will strip the block upon cleanup:
```python
def manage_cursorrules_uninstall() -> None:
    try:
        if not CURSORRULES.exists():
            return
        content = CURSORRULES.read_text(encoding="utf-8", errors="replace")
        if RULE_START not in content:
            return
            
        # Strip the block cleanly
        lines = content.splitlines()
        new_lines = []
        in_block = False
        for line in lines:
            if line.strip() == RULE_START:
                in_block = True
                continue
            if line.strip() == RULE_END:
                in_block = False
                continue
            if not in_block:
                new_lines.append(line)
                
        # Write back or delete if now empty
        if not new_lines or (len(new_lines) == 1 and new_lines[0].strip() == ""):
            CURSORRULES.unlink(missing_ok=True)
            log("removed empty .cursorrules file")
        else:
            new_content = "\n".join(new_lines)
            if new_content.strip() == "":
                CURSORRULES.unlink(missing_ok=True)
                log("removed empty .cursorrules file")
            else:
                if not new_content.endswith("\n"):
                    new_content += "\n"
                CURSORRULES.write_text(new_content, encoding="utf-8")
                log("removed Cursor rule block from .cursorrules")
    except Exception as e:
        log(f"failed to manage .cursorrules uninstall: {e}")
```

---

## Verification Plan

### Automated/Manual Verification
1. **Start Watcher**: Verify that a `.cursorrules` file is created at the project root and contains the correct rule block.
2. **Stop Watcher**: Verify that the `.cursorrules` file is cleaned up (deleted if it was created by us, or has the block stripped if it already existed).
3. **Cursor Testing**: Open Cursor in the project, start the watcher, ask Cursor: *"What is on my screen right now?"* without using the `@` mention, and verify it reads `.screen-context/CONTEXT.md` automatically and answers correctly.
