# 待辦清單

最後更新：2026-07-18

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

- [x] 提供 `install` script、binary/dashboard bundle SHA-256 manifest 與 prebuilt verification。
- [x] 加入 backward-compatible config migration、dry-run schema upgrade、確認與私人備份。
- [x] 為 SSH scan、remote AGENTS read/write 加入可替換 transport、stdin 與 device pinning integration tests。
- [x] 為 index 加入 active/archive 狀態、mtime+size cache 與增量掃描。
- [x] 支援 device rename，遷移 config、index、path mappings、handoffs、scan cache 與 AGENTS pair state。
- [x] 加入 macOS advisory Hub lock，避免多 process 同時更新 index、AGENTS common base 或 device migration。
- [x] 為 index 增加 `--timeout`、per-device error isolation 與 failed device previous-thread preservation。
- [x] 提供 local/SSH AGENTS backup list、stale-safe restore 與 confirmed prune commands。

## Phase 1 候選功能

- [x] Mac mini daemon cycle/status、長迴圈與 dry-run/confirmed LaunchAgent service 管理。
- [x] 手機友善的 loopback-only local Web dashboard、read-only snapshot/search API 與 responsive browser QA。
- [x] Thread user/assistant 全文搜尋、private incremental cache、SSH isolation 與 canonical project grouping。
- [x] iPhone notification：完成、需要審批、發生錯誤。
- [x] Project path mapping 與 repo readiness check。
- [x] 安全 handoff bundle；目的地建立可追溯 fork。
- [x] Work／Personal AGENTS profiles、per-device overlay、stale-safe activation 與 rename migration。
- [x] Tailscale-aware pairing 與 mTLS/capability token。

## Project Sync：跨裝置 Git 專案同步

### Phase 1A：Read-only Project Doctor

- [x] 從 Codex thread 的 `cwd` 與設定的 project roots 自動發現 Git repositories。
- [x] 以 normalized Git remote URL 建立 project identity，避免只依賴資料夾名稱。
- [x] 收集每台 Mac 的 repository path、remote、branch、HEAD、upstream 與 fetch 時間。
- [x] 比較兩台 Mac 的 ahead／behind、不同 branch、diverged commits 與 remote mismatch。
- [x] 顯示 clean、modified、staged、untracked、stash、detached HEAD 等 working tree 狀態。
- [x] 支援 project status table 與 JSON 輸出。
- [x] Remote Git snapshot 透過現有 SSH transport 取得，不修改遠端 repository。

### Phase 1B：Safe Clone and Update

- [x] 當目標 Mac 缺少 project 時，從 canonical remote 產生 clone plan。
- [x] Clone 前確認 SSH／Git credentials、目標 clone root 與目的地路徑。
- [x] Clone 後 checkout 與來源一致的 branch，重新掃描驗證 commit。
- [x] 對 clean 且 behind 的 repository 支援 fetch＋fast-forward。
- [x] 預設只產生 dry-run plan，使用 `--apply` 才執行會改變狀態的動作。
- [x] 儲存各 device 的 project path mapping。
- [x] 單一 remote device offline 時保留其他 project snapshot 並顯示錯誤。

### Project Sync 安全界線

- [x] Push、checkout、建立 upstream 前要求明確確認。
- [x] Dirty working tree、diverged branch、remote mismatch 時阻止自動同步。
- [x] 永不自動執行 `git reset --hard`、`git clean`、force push、merge 或 rebase。
- [x] Clone 後不自動執行 install、setup 或 repository script。
- [x] Mac mini 有尚未 push 的 commits 時，clone 前明確提示不可取得完整版本。

### Phase 1C：Resume Readiness

- [x] Codex thread resume 前檢查目標 Mac 是否有對應 project。
- [x] 確認 thread 所需 commit 在目標 repository 可用。
- [x] 目標缺少 project 時提供 clone-and-resume 流程。
- [x] Project 不一致或 dirty 時阻止錯誤環境 resume，並提供原 owning host 作為替代。

### Phase 1D：未 push commits 的移交

- [x] 評估並實作以 SSH `git bundle` 傳輸尚未 push 的 commits，不傳未提交內容。
- [x] 支援 bundle checksum／prerequisite 驗證、專用 ref fetch、handoff branch 與傳輸後重新掃描。
- [x] 將 selective rollout transfer、Codex 原生 `thread/fork` 與 bundle 組合成可追溯的 project handoff。

## 暫不規劃

- 同一 Codex thread 多端同時寫入。
- 直接同步 Codex SQLite 或整個 `~/.codex`。
- 自動傳輸未提交的 workspace 內容。
- 未經額外加密就把對話上傳公開雲端。
