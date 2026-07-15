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

Initialize a local configuration:

```bash
swift run sync-codex init
```

Scan only the current Mac without creating an index:

```bash
swift run sync-codex scan
swift run sync-codex scan --json
```

Edit `.sync-codex/config.json` and add the second Mac. The remote Mac must have `sync-codex` available in the non-interactive SSH `PATH`; otherwise set `executable` to its absolute binary path.

```json
{
  "devices": [
    {
      "codexHome": "~/.codex",
      "executable": "sync-codex",
      "kind": "local",
      "name": "mac-mini"
    },
    {
      "codexHome": "~/.codex",
      "executable": "/absolute/path/to/sync-codex",
      "host": "your-user@macbook.local",
      "kind": "ssh",
      "name": "macbook"
    }
  ],
  "schemaVersion": 1,
  "stateDirectory": ".sync-codex"
}
```

Refresh and query the unified index:

```bash
swift run sync-codex index refresh
swift run sync-codex threads
swift run sync-codex threads --device macbook
swift run sync-codex threads --query project-name
```

SSH runs with `BatchMode=yes`, so configure key authentication before adding the device:

```bash
ssh your-user@macbook.local true
```
