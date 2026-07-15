# Phase 0 進度

最後更新：2026-07-15

## 目前狀態

Phase 0 程式實作已完成。本機建置、8 個自動化測試、真實 Codex session 掃描、index refresh、doctor 與 resume dry-run 均已通過；尚待使用者將 binary 安裝到 MacBook 後完成真實雙 Mac 驗收。

## 目標

驗證兩台 Mac 能提供統一、唯讀的 Codex thread 索引，在 thread 的原始裝置恢復工作，並以備份與明確衝突處理同步 global `AGENTS.md`。

## 已完成

- [x] 初始化 Git repository。
- [x] 建立可建置、可測試的 SwiftPM CLI 與 core library。
- [x] 掃描本機 Codex session metadata。
- [x] 透過 SSH 呼叫另一台 Mac 的 scanner。
- [x] 建立、儲存、搜尋跨裝置 thread index。
- [x] 依 thread owner 在本機或遠端執行 `codex resume`。
- [x] 顯示各裝置 `AGENTS.md` hash 與 unified diff。
- [x] 支援 push、pull、sync 與寫入前備份。
- [x] 保存 common base 並進行三方合併。
- [x] 發生重疊衝突時保持兩端不變並產生 conflict preview。
- [x] 檢查 SSH、Codex、scanner、session storage 與版本 drift。
- [x] 將 config、index、common base、conflict preview、backup 設為私人權限。
- [x] 完成 8 個 unit/integration tests。
- [x] 使用本機真實資料索引 9 個 Codex threads。

## 尚待驗收

- [ ] 將 release binary 安裝到 MacBook。
- [ ] 從 Hub Mac 以 non-interactive SSH 執行 MacBook scanner。
- [ ] 建立包含 Mac mini 與 MacBook 的真實 unified index。
- [ ] 完成首次 `AGENTS.md` diff 與同步。
- [ ] 從 Hub 對 MacBook thread 執行一次真實 remote resume。

以上步驟需要 MacBook 的 SSH hostname、帳號與 binary 路徑，因此保留為操作驗收，不影響 Phase 0 程式完成度。

## 安全原則

- 不寫入 Codex 私有 SQLite。
- Codex session JSONL 永遠視為唯讀來源。
- 每個 thread 保留單一 owning host。
- 替換 `AGENTS.md` 前一定建立 timestamped backup。
- 沒有 common base 的兩份不同檔案，不允許自動覆蓋。
- 兩端同時修改時使用三方合併；重疊衝突不寫回任何一端。
- SSH 使用 `BatchMode=yes`，不在 command line 傳送 AGENTS 內容。

## 測試結果

```text
swift test
8 tests passed
```

涵蓋 session parsing、configuration round-trip、本機與遠端 resume plan、備份權限、首次同步保護，以及雙端非重疊修改的三方合併。

## 延後到 Phase 1 之後

- iPhone 原生 App 與 push notification。
- 同一 thread 的多端即時共同寫入。
- 公開 SaaS 帳號與 hosted relay。
- Repository 或 dirty working tree 自動移交。
- 寫入或匯入 Codex 私有 storage。
