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

Scanner 同時枚舉 `sessions/` 與可選的 `archived_sessions/`，把 archive 狀態放入 `ThreadRecord`。Incremental cache 以絕對 path、size、mtime 與 archive flag 判斷是否可重用 parsed record；目前檔案集合會完整重建 cache，所以刪除、改名與 active→archive move 不會留下 stale thread。Cache 無法解碼或版本不同時安全退回 full parse。

Full-text adapter 只抽取 `event_msg` user/agent messages 與 `response_item.message` 的 input/output text，排除 tool results 與 session metadata。Local/remote 各自保存 `600` 的 incremental text cache；SSH request 以 stdin 傳送該 device 的 indexed records，remote 只回傳 match metadata/snippets，Hub 並會固定 device name、驗證 thread ID 屬於 request。Project grouping 優先使用 normalized remote identity，fallback 才使用 mapping 後 cwd。

Index refresh 對每個 device 建立獨立成功／issue 結果；SSH command 有可設定 timeout。失敗 device 從上一版 index 保留其 records，成功 devices 使用本次 scan，最後在單一 Hub lock 內寫出收斂後 index。這讓 transient offline 不會阻止其他裝置更新，也不會誤刪已知 remote threads。

Thread index 也保存 session 建立時的 Git branch、commit hash 與 repository URL。Resume readiness 使用這些固定 metadata 驗證環境，不以目前 branch HEAD 猜測 thread 所需版本。

## Project Doctor 資料流

```text
index thread cwd ─┐
                  ├─ local Git read-only scan ─┐
config roots ─────┘                            │
                                               ├─ ProjectStatusReport
remote cwd/roots ─ SSH → projects scan --json ┘
```

Repository discovery 會由 thread cwd 向上找 Git root，也會遞迴掃描 device 的 `projectRoots`。Snapshot 只執行 `rev-parse`、`status`、`remote`、`rev-list`、`reflog` 等讀取命令，不執行 fetch、checkout 或其他 repository 寫入。Project identity 優先使用去除 transport、credentials 與 `.git` suffix 的 normalized remote URL；沒有 remote 時才使用完整 repository path。

## Safe clone／fast-forward 資料流

```text
projects status snapshot
        ↓
canonical remote + source branch/HEAD
        ↓
target preflight: root / destination / ls-remote
        ↓
dry-run plan ── --apply --confirm ── clone matching branch
                                      ↓
                              rescan + identity/HEAD verify
```

Clone plan 預設完全不寫入。Apply 前 canonical remote branch HEAD 必須與來源 snapshot 完全一致，因此尚未 push 或 stale 的來源 commit 不會被錯誤宣稱可以移交。Local 與 SSH target 使用相同 preflight、clone 與 post-clone verification；失敗時不執行 install、setup 或 repository script。

既有 repository 只有在 identity 與 branch 一致、working tree 與 stash 都為空、target 沒有 ahead commits 且確定 behind 時才產生 fast-forward plan。Dry-run 不 fetch；apply 先 fetch 指定 canonical branch 到 `FETCH_HEAD`，重新核對 remote HEAD、原 target HEAD 與 commit ancestry，才以明確確認過的 checkout 更新 branch。流程不呼叫 merge、rebase、reset、clean 或 push，完成後重新掃描 identity、branch、HEAD 與 clean state。

## Resume readiness 資料流

```text
thread owner + cwd + git metadata
              ↓
owning-device Project Doctor snapshot
              ↓
identity / branch / clean state / git cat-file commit check
              ↓
 ready ───────────────→ codex resume on owning host
 missing project ─────→ clone dry-run / --apply --confirm / recheck / resume
 mismatch or dirty ───→ block + owning-host alternative
```

Direct resume 仍維持 single-owner；`--on` 指向其他 device 時不會假裝該 device 擁有 session，而是阻擋並回報原 owning host。Commit availability 在 local target 直接使用 read-only Git，在 SSH target 透過 remote `projects commit-check` 執行。

## Project handoff 資料流

```text
source clean branch: upstream..HEAD
              ↓ git bundle create + verify + SHA-256
       local bytes / SSH stdout
              ↓ --apply --confirm
target recheck identity / branch / HEAD / clean / stash / prerequisite
              ↓ fetch to refs/sync-codex/handoffs/ID
     new sync-codex/handoff/ID branch
              ↓ rescan + required commit verification
single source rollout ─ local read / SSH export
              ↓ target temporary 600 file
Codex app-server thread/fork(path, target cwd)
              ↓ persisted-session verification
       Hub handoff record
```

Bundle 只包含來源 upstream 之後、已 commit 但尚未 push 的 objects；未提交檔案不會進入 bundle。目標不更新既有 canonical branch，而是 fetch 到專用 ref 後建立可追蹤的新 branch。Codex 對話也不以檔案複製冒充既有 thread：目標 app-server 從選定的單一 rollout 建立原生 fork，回傳新的 thread ID 與 `forkedFromId`。Rollout 暫存目錄為 `700`、檔案為 `600`，完成後刪除。

Handoff record 在目標寫入前以 `started` 保存，之後更新為 `projectApplied`、`forked` 或 `failed`。因此 bundle checksum、來源與目標 commit、handoff ref/branch、來源／目的 thread IDs 與錯誤可以由 Hub 稽核。安全邊界不允許自動 merge、rebase、reset、clean、push、未提交內容同步或整個 Codex home/SQLite 同步。

## AGENTS 同步資料流

```text
source AGENTS ─┐
               ├─ hash + common base → safe copy / git merge-file
target AGENTS ─┘                              │
                                             ├─ clean → backup + write
                                             └─ conflict → preview only
```

Remote read 由 remote CLI 回傳 JSON snapshot；remote write 透過 SSH stdin 傳送內容。Common base 使用兩個 device names 排序後的 SHA-256 identifier，保存在 Hub state directory。

AGENTS backup management 使用相同 local/SSH adapter。List 回傳 name/mtime/size/SHA-256；restore 與 prune plan 在 apply 時完整重算以阻擋 stale state。Restore 委派既有 `AgentFileStore.write`，所以覆蓋前仍會保存當前檔案；prune 只刪除經過名稱限制且在 backup directory 列舉出的明確檔案。

AGENTS profiles 是獨立於 config schema 的 private Hub state。Profile 保存 base content，device assignment 保存 profile name 與 optional overlay；render 以明確 HTML comment 分隔 overlay。Set/assign plan 綁定 profile state SHA-256；activation plan 同時綁定 profile state 與目標 `AGENTS.md` exists/hash。Apply 在 Hub lock 內重查兩者，local/SSH 寫入仍委派同一個 backup adapter。Device rename 將 assignment 視為受影響 state，納入 fingerprint、backup、rollback 與 collision check。

SSH scanner 與 AGENTS transport 都可在測試中替換 executable。Remote thread 回傳的 `device` 欄位不被信任，Hub 會固定改成 config 中實際連線的 device name；AGENTS 寫入內容只走 stdin，不出現在 remote command arguments。

## State layout

```text
.sync-codex/
├── config.json
├── config-backups/
│   └── config-vOLD-HASH.json
├── device-renames/
│   └── OLD-to-NEW-HASH/
│       ├── manifest.json
│       └── record.json
├── index.json
├── project-paths.json
├── agent-profiles.json
├── handoffs/
│   └── HANDOFF_ID.json
├── scan-cache/
│   └── DEVICE.json
├── search-cache/
│   └── DEVICE.json
├── daemon-status.json
├── notification-config.json
├── notifications/
│   └── EVENT_ID.json
├── pairing.json
├── launchd-backups/
│   └── com.sync-codex.hub-HASH.plist
└── agents/
    ├── PAIR_ID.base.md
    └── PAIR_ID.conflict.md

~/.codex/.sync-codex-backups/
└── AGENTS-TIMESTAMP-ID.md
```

State directory 為 `700`，其中檔案與 backups 為 `600`。`.sync-codex/` 已加入 `.gitignore`。

Config schema 讀取支援明確列出的舊版本，並在記憶體內轉成 current model；一般命令不會因此寫回。`config upgrade` 以來源 SHA-256 綁定 dry-run plan，apply 前檢查 stale write，先保存原始 bytes 再寫入 current schema。Future schema 一律 fail closed。

Device rename 是 Hub state migration，不是單一 config edit。Plan 指紋涵蓋 index、path mappings、相關 handoff records、local scan cache 與以 device pair hash 命名的 AGENTS base/conflict；任何 stale content 或 destination collision 都會阻止 apply。Apply 先建立逐檔 private backup manifest，config 最後寫入；中途失敗以原始 bytes best-effort rollback。

`hub.lock` 使用 macOS `flock` advisory exclusive/non-blocking lock，file descriptor 存活期間涵蓋 index scan+save、AGENTS read/merge/write+common-base，以及 device rename migration。競爭者 fail closed；process crash 或正常結束時 kernel 會釋放 lock，不依賴易殘留的 PID marker。

Daemon 每個 cycle 呼叫同一個 timeout/per-device-isolated index refresh，並原子寫入 private status；長迴圈只負責 interval scheduling，不繞過 Hub lock。LaunchAgent plist 固定 absolute executable/config、stdout/stderr 與 interval/timeout，XML 值會 escape。Install/uninstall 都先產生 plan、要求確認、檢查 stale bytes 並備份既有 plist；`--load` 才操作使用者 `gui/UID` launchd domain。

Local dashboard 是 index、path mapping、handoff records 與 daemon status 上方的 read-only projection。`DashboardService` 只輸出 UI 需要的 thread/project/device/handoff 欄位，不回傳 `sourceFile` 或整份 rollout；全文內容僅透過既有 `ThreadSearchService` 產生有限 snippets。同步 BSD socket server 固定 bind IPv4 loopback，路由 allowlist 只接受 GET，靜態 HTML/CSS/JS 由 SwiftPM resource bundle 提供。Browser 的 Refresh 重新載入 snapshot，不繞過 daemon/index 的寫入流程。

Notification delivery 是預設停用的 ntfy-compatible HTTPS adapter。設定 plan 綁定既有 config bytes 與外部 token file hash；state 不保存 bearer token。Event 先以 private outbox record 持久化，再由 curl JSON POST 傳送；token 只存在 private temporary config，payload 走 stdin。Automatic events 涵蓋 daemon cycle、confirmed apply、approval plan 與 CLI error，而 transport failure 不改變原操作結果。

Tailscale integration 不改變 dashboard loopback bind。`tailscale status --json` 提供 online/DNS discovery，Serve plan 綁定現有 `serve status --json` fingerprint，apply 明確確認後才代理指定 port。Pairing credential 使用 256-bit secure random token，Hub 只保存 SHA-256、scope、expiry 與 revocation。Tailscale Serve 注入 identity header 的 API request 還必須通過 `dashboard.read` Bearer capability；local loopback request 維持原本的 local-first 行為。Browser pairing token 由 URL fragment 進入 session storage，不出現在 request target。

## 相容性邊界

- 只依賴目前可觀察到的 JSONL event shape，不依賴 SQLite schema。
- Remote scanner 與 Codex 路徑由 config 指定，不假設 interactive shell PATH。
- `doctor` 比較 installed Codex version 與最新 indexed session version。
- Codex 格式改變時，應在 adapter/parser 層處理，不讓變更擴散到 CLI 與 sync model。

## Phase 0 一致性模型

- Thread：single-owner，跨裝置只能 remote resume。
- Index：Hub 產生的 read model，可隨時由來源重建。
- Project path mapping：Hub 保存舊路徑到新路徑的 device-scoped 對照；不改寫 Codex session。
- Project status：即時產生的 read-only snapshot；單一 device 掃描失敗會保留為 issue，不丟棄其他 device 結果。
- AGENTS：每一對 devices 維護一份 common base。
- 同步：index、AGENTS common base 與 device migration 使用跨 process Hub lock；跨多台主機仍是可驗證、可備份的 best-effort transaction，沒有分散式 transaction coordinator。
