# 待辦清單

最後更新：2026-07-15

## Phase 0 真實雙 Mac 驗收

- [ ] 在 MacBook 建置並安裝 release binary。
- [ ] 設定 Mac mini → MacBook SSH key authentication。
- [ ] 將 MacBook 加入 Hub 的 `.sync-codex/config.json`。
- [ ] `doctor` 顯示兩個 devices 都 healthy。
- [ ] `index refresh` 能看見兩台 Mac 的 threads。
- [ ] 對 global AGENTS 執行第一次 diff 與 force sync。
- [ ] 在兩端各修改不同段落，確認三方合併後內容一致。
- [ ] 對 MacBook thread 執行 remote resume。

## Phase 0 後續強化

- [ ] 提供 `install` script 與 binary checksum。
- [ ] 加入 config migration 與 schema upgrade command。
- [ ] 為 SSH scan、remote AGENTS read/write 加入可替換的 transport integration tests。
- [ ] 為 index 加入 archive 狀態與增量掃描，避免每次重讀所有 JSONL。
- [ ] 支援裝置 rename，同時遷移 AGENTS common base。
- [ ] 加入 lock，避免兩個 Hub process 同時更新 index 或 common base。
- [ ] 增加 `--timeout` 與 per-device error isolation；單一 remote offline 時仍保留其他裝置結果。
- [ ] 提供 backup list、restore、prune commands。

## Phase 1 候選功能

- [ ] Mac mini 常駐 daemon 與 launchd service。
- [ ] 手機友善的 local Web dashboard。
- [ ] Thread 全文搜尋與 project grouping。
- [ ] iPhone notification：完成、需要審批、發生錯誤。
- [ ] Project path mapping 與 repo readiness check。
- [ ] 安全 handoff bundle；目的地建立可追溯 fork。
- [ ] Work／Personal AGENTS profiles 與 device overlay。
- [ ] Tailscale-aware pairing 與 mTLS/capability token。

## 暫不規劃

- 同一 Codex thread 多端同時寫入。
- 直接同步 Codex SQLite 或整個 `~/.codex`。
- 自動傳輸未提交的 workspace 內容。
- 未經額外加密就把對話上傳公開雲端。

