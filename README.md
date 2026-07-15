# sync-codex

`sync-codex` 是 local-first 的 macOS CLI，用來統一索引多台 Mac 的 Codex 對話、在原始裝置 resume thread，並安全同步 global `AGENTS.md`。

Phase 0 使用 Swift Package Manager、Foundation、CryptoKit、Git 與系統 SSH，不依賴第三方套件。工具只讀取 Codex session JSONL，絕不寫入 Codex 私有 SQLite。

## 快速開始

```bash
swift build
swift test
swift run sync-codex init
swift run sync-codex index refresh
swift run sync-codex doctor
```

完整步驟請見：

- [操作手冊](docs/operations-manual.md)
- [Phase 0 進度](docs/phase0-progress.md)
- [待辦清單](docs/todo.md)
- [技術架構](docs/architecture.md)

## 主要命令

```text
sync-codex init
sync-codex index refresh
sync-codex threads
sync-codex resume THREAD_ID
sync-codex agents status
sync-codex agents diff --from DEVICE --to DEVICE
sync-codex agents sync --from DEVICE --to DEVICE
sync-codex doctor
```

