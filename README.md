# sync-codex

`sync-codex` 是 local-first 的 macOS CLI 與 loopback Web dashboard，用來統一索引多台 Mac 的 Codex 對話、在原始裝置 resume thread，並安全同步 global `AGENTS.md`。

Phase 0 使用 Swift Package Manager、Foundation、CryptoKit、Git 與系統 SSH，不依賴第三方套件。工具只讀取 Codex session JSONL，絕不寫入 Codex 私有 SQLite。

## 快速開始

```bash
swift build
swift test
swift run sync-codex init
swift run sync-codex index refresh
swift run sync-codex doctor
```

建置、測試並 staged 安裝 executable 與 dashboard resource bundle 到 `~/bin`，同時產生涵蓋兩者的 SHA-256 sidecar：

```bash
scripts/install.sh
scripts/package-release.sh
```

`package-release.sh` 會在 `dist/` 產生標示 macOS CPU 架構的 `.tar.gz`、archive SHA-256 sidecar，以及內含的 checksummed prebuilt installer，供 MacBook 直接驗證與安裝。

完整步驟請見：

- [操作手冊](docs/operations-manual.md)
- [Phase 0 進度](docs/phase0-progress.md)
- [待辦清單](docs/todo.md)
- [技術架構](docs/architecture.md)

## 主要命令

```text
sync-codex init
sync-codex config status
sync-codex config upgrade
sync-codex devices rename --from OLD_NAME --to NEW_NAME
sync-codex index refresh
sync-codex threads
sync-codex threads --active
sync-codex threads --archived
sync-codex threads search --query TEXT
sync-codex threads groups
sync-codex projects status
sync-codex projects sync --project PROJECT_ID --from SOURCE --to TARGET
sync-codex projects relocate --from OLD_PATH --to NEW_PATH
sync-codex projects list
sync-codex resume THREAD_ID --check
sync-codex resume THREAD_ID
sync-codex handoff THREAD_ID --to DEVICE
sync-codex handoff list
sync-codex agents status
sync-codex agents diff --from DEVICE --to DEVICE
sync-codex agents sync --from DEVICE --to DEVICE
sync-codex agents backups list --device DEVICE
sync-codex agents profiles list
sync-codex agents profiles activate --device DEVICE
sync-codex daemon once
sync-codex daemon install
sync-codex dashboard snapshot
sync-codex dashboard serve
sync-codex notifications status
sync-codex pairing status
sync-codex pairing list
sync-codex doctor
```

手機友善 dashboard 預設只監聽本機 loopback，不會自動開啟瀏覽器：

```bash
sync-codex dashboard serve
# http://127.0.0.1:8420
```

可選的 iPhone 通知使用 ntfy 的 HTTPS JSON API；Tailscale 手機存取仍由 loopback dashboard 經 Tailscale Serve 代理，並在遠端 API 上疊加可撤銷的 capability token。設定與配對指令請見[操作手冊](docs/operations-manual.md)。
