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

Install the release binary on each Mac at a stable absolute path:

```bash
swift build -c release
mkdir -p ~/bin
cp .build/release/sync-codex ~/bin/sync-codex
~/bin/sync-codex --version
```

Set each device's `executable` to the resulting absolute path, such as `/Users/your-user/bin/sync-codex`. Build separately on each Mac if their CPU architectures differ.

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
      "codexExecutable": "codex",
      "kind": "local",
      "name": "mac-mini"
    },
    {
      "codexHome": "~/.codex",
      "executable": "/absolute/path/to/sync-codex",
      "codexExecutable": "codex",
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

## Synchronize AGENTS.md

Check whether each device has a global `AGENTS.md` and compare content hashes:

```bash
swift run sync-codex agents status
```

Review the exact difference before the first synchronization:

```bash
swift run sync-codex agents diff --from mac-mini --to macbook
```

If both existing files differ and have never been synchronized, choose the authoritative source explicitly:

```bash
swift run sync-codex agents sync --from mac-mini --to macbook --force
```

After the common base is established, `--force` is normally unnecessary:

```bash
swift run sync-codex agents sync --from mac-mini --to macbook
```

`agents push` and `agents pull` are aliases for `agents sync`; `--from` and `--to` always define the direction. If both sides changed in separate sections, the tool merges them and converges both devices. Overlapping changes do not overwrite either side; inspect the reported `.conflict.md` file.

Every replaced destination is copied first to:

```text
~/.codex/.sync-codex-backups/AGENTS-YYYYMMDD-HHMMSS-SSS.md
```

## Resume a conversation

Refresh the index before selecting a recently updated thread:

```bash
swift run sync-codex index refresh
swift run sync-codex threads --query your-project
```

Preview where and how a thread will resume:

```bash
swift run sync-codex resume THREAD_ID --dry-run
```

Resume interactively on its owning Mac:

```bash
swift run sync-codex resume THREAD_ID
```

For a remote device, the CLI opens an interactive SSH session and runs `codex resume` inside the recorded working directory. Add a new prompt with `--prompt "continue with the tests"`.

Phase 0 deliberately resumes on the owning host. It does not copy an active session JSONL to another Mac.

## Diagnose the setup

Run all local and remote compatibility checks:

```bash
swift run sync-codex doctor
swift run sync-codex doctor --json
```

The report checks:

- SSH reachability for remote devices.
- Codex CLI availability and version.
- Remote `sync-codex` scanner availability and version.
- Codex sessions directory availability.
- Drift between the installed Codex version and indexed session metadata.
