# Tether

A minimal macOS floating widget that keeps your active AI coding agent sessions in view—pure signal, no output, no input—so you can work across native harnesses without context-switching fatigue.

## Why

When running multiple sessions across **Claude**, **Codex**, and **Antigravity**, the hardest part isn't the code—it's remembering what's running, what's waiting for you, and avoiding endless window-hopping.

Tether acts as an **Agent Session Todo List** pinned to the edge of your screen:

- **Signal-only**: Shows active count, `Waiting` (🟡) vs `Working` (🟢) status, and nothing else.
- **Native harness support**: Reads local session state from Claude, Codex, and Antigravity without replacing their native desktop apps.
- **Todo-style closure**: Click `✓` to mark a session done and hide it (it resurfaces automatically if new activity arrives).
- **WIP limit nudge**: Highlights the active count when you exceed 3 concurrent sessions.
- **Quick focus**: Click any row to bring its native desktop app to the front.
- **Floating & lightweight**: Frosted-glass macOS widget, draggable from the header, collapsible to a compact pill.

## Build & Run

Requires macOS with Command Line Tools (`swiftc`). No Xcode project needed.

```bash
chmod +x build.sh
./build.sh
open Tether.app
```

## How It Reads Session State

- **Codex**: `~/.codex/state_5.sqlite` (`threads` table) + rollout `.jsonl` event state (`task_complete` / `task_started`)
- **Antigravity**: `~/.gemini/antigravity/brain/<id>/.system_generated/logs/transcript.jsonl`
- **Claude Magpie**: `~/Library/Application Support/Claude-Magpie-3p/claude-code-sessions/*/*/local_*.json` + `~/.claude-magpie-desktop/projects/<encoded-cwd>/<cliSessionId>.jsonl`
- **Claude CLI**: `~/.claude/projects/<project>/*.jsonl`
- **Todo state**: Persisted locally in `~/.tether/dismissed.json`
