# Operations Manual

This manual will be updated as each Phase 0 command becomes available.

## Requirements

- macOS 13 or later.
- Swift 6 toolchain or a prebuilt `sync-codex` binary.
- Codex CLI installed on every participating Mac.
- SSH key authentication between Macs for remote indexing and resume.

## Build the prototype

```bash
swift build
swift test
swift run sync-codex --version
```

## Safety model

The tool reads Codex session JSONL and maintains its own state under `.sync-codex/`. It does not update Codex's SQLite catalog. `AGENTS.md` writes will create timestamped backups before replacement.

## Commands

The finalized command reference and two-Mac setup walkthrough will be added as implementation progresses.

