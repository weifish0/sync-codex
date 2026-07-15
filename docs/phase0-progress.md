# Phase 0 Progress

Last updated: 2026-07-15

## Goal

Validate that two Macs can expose a unified, read-only Codex thread index, resume a thread on its owning host, and synchronize global `AGENTS.md` with backups and explicit conflict handling.

## Product invariants

- Never write to Codex's private SQLite database.
- Treat Codex session JSONL as read-only source data.
- Keep one active owner for each thread.
- Back up an `AGENTS.md` destination before replacing it.
- Refuse automatic overwrite when both sides changed since their common base.
- Keep transport replaceable because Codex remote-control and app-server interfaces are experimental.

## Progress

- [x] Initialize Git repository.
- [x] Create buildable SwiftPM CLI and core library.
- [x] Document Phase 0 scope and invariants.
- [x] Scan local Codex session metadata.
- [x] Scan a second Mac over SSH by invoking its installed `sync-codex` scanner.
- [x] Build and query a unified thread index.
- [x] Resume a local or remote thread on its owning device.
- [x] Show `AGENTS.md` status and diff.
- [x] Push, pull, or sync `AGENTS.md` with timestamped backups.
- [x] Detect conflicts using a stored common base and attempt a three-way merge.
- [x] Diagnose Codex, scanner, session storage, version drift, and SSH compatibility.
- [ ] Complete unit and integration tests.
- [ ] Validate the two-Mac setup manually.

## Deferred after Phase 0

- iPhone-native application and push notifications.
- Live multi-writer conversation synchronization.
- Public cloud accounts or hosted relay service.
- Automatic repository or dirty working-tree transfer.
- Direct writes or imports into Codex private storage.

## Known risks

- Codex session JSONL is not currently treated as a stable public import API.
- Remote resume requires SSH access and Codex installed on the destination Mac.
- Project paths may differ across devices; Phase 0 resumes on the owning host to avoid unsafe path guessing.

## Current command surface

- `sync-codex init`
- `sync-codex scan`
- `sync-codex index refresh`
- `sync-codex threads`
- `sync-codex agents status`
- `sync-codex agents diff`
- `sync-codex agents sync`
- `sync-codex resume`
- `sync-codex doctor`

## AGENTS.md conflict behavior

- Identical files establish or refresh the common base.
- A missing destination can receive the source without `--force`.
- Different existing files with no common base require an explicit `--force` choice.
- If only the source changed after a sync, the destination is updated safely.
- If only the destination changed, the command refuses to overwrite it and asks the user to reverse direction.
- If both changed, Git's three-way merge combines non-overlapping edits and writes the merged result to both devices.
- Overlapping edits leave both files untouched and save a conflict preview under the configured state directory.
