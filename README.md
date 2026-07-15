# sync-codex

`sync-codex` is a local-first Phase 0 prototype for indexing Codex conversations across Macs, resuming them on the correct host, and synchronizing `AGENTS.md` safely.

The prototype is a dependency-free Swift command-line tool for macOS. It reads Codex session files but never writes to Codex's private SQLite database.

## Build

```bash
swift build
swift test
swift run sync-codex --version
```

See [the operations manual](docs/operations-manual.md) and [Phase 0 progress](docs/phase0-progress.md).

