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
- [ ] Resume a local or remote thread.
- [ ] Show `AGENTS.md` status and diff.
- [ ] Push and pull `AGENTS.md` with backups.
- [ ] Detect conflicts using a stored common base.
- [ ] Diagnose Codex and SSH compatibility.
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

