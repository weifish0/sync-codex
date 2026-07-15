# Phase 0 技術架構

## 組成

`sync-codex` 是 dependency-free SwiftPM package，包含：

- `SyncCodexCLI`：參數解析、文字／JSON 輸出、interactive resume。
- `SyncCodexCore`：session scanner、thread index、SSH transport、AGENTS sync、doctor。
- `SyncCodexCoreTests`：使用暫存目錄驗證 parser、備份、同步與 resume plan。

## Thread 資料流

```text
Hub CLI
  ├─ local device → ~/.codex/sessions/**/*.jsonl
  └─ ssh device   → remote sync-codex scan --json
                         ↓
               normalized ThreadRecord[]
                         ↓
              .sync-codex/index.json
                         ↓
             threads / resume / doctor
```

Scanner 只讀取每個 JSONL 的 `session_meta` 與第一個 `event_msg.user_message`。Thread 仍由原始 Mac 擁有；resume 不進行 session import。

## AGENTS 同步資料流

```text
source AGENTS ─┐
               ├─ hash + common base → safe copy / git merge-file
target AGENTS ─┘                              │
                                             ├─ clean → backup + write
                                             └─ conflict → preview only
```

Remote read 由 remote CLI 回傳 JSON snapshot；remote write 透過 SSH stdin 傳送內容。Common base 使用兩個 device names 排序後的 SHA-256 identifier，保存在 Hub state directory。

## State layout

```text
.sync-codex/
├── config.json
├── index.json
└── agents/
    ├── PAIR_ID.base.md
    └── PAIR_ID.conflict.md

~/.codex/.sync-codex-backups/
└── AGENTS-TIMESTAMP-ID.md
```

State directory 為 `700`，其中檔案與 backups 為 `600`。`.sync-codex/` 已加入 `.gitignore`。

## 相容性邊界

- 只依賴目前可觀察到的 JSONL event shape，不依賴 SQLite schema。
- Remote scanner 與 Codex 路徑由 config 指定，不假設 interactive shell PATH。
- `doctor` 比較 installed Codex version 與最新 indexed session version。
- Codex 格式改變時，應在 adapter/parser 層處理，不讓變更擴散到 CLI 與 sync model。

## Phase 0 一致性模型

- Thread：single-owner，跨裝置只能 remote resume。
- Index：Hub 產生的 read model，可隨時由來源重建。
- AGENTS：每一對 devices 維護一份 common base。
- 同步：單次 process 內盡力收斂；尚未實作跨 process lock 或 transaction coordinator。

