# sync-codex 操作手冊

Phase 0 採 Hub-and-spoke 模式：選一台經常在線的 Mac 作為 Hub，建議使用 Mac mini。所有 index、common base 與同步狀態都由 Hub 管理；MacBook 只需安裝 scanner binary 並開放 SSH。

## 1. 系統需求

- macOS 13 或更新版本。
- Swift 6 toolchain，或已建置的 `sync-codex` binary。
- 每台 Mac 都安裝 Codex CLI。
- Hub 可以用 SSH key 免密碼連入另一台 Mac。
- Git CLI 可用；AGENTS 三方合併使用 `git merge-file`。

## 2. 在兩台 Mac 安裝

在 Mac mini 與 MacBook 各自進入此 repository，執行安裝腳本：

```bash
scripts/install.sh
~/bin/sync-codex --version
```

腳本預設先執行 `swift test` 與 release build，再 staged 安裝 `~/bin/sync-codex` 與相鄰的 `sync-codex_SyncCodexCore.bundle/`，並寫出 `~/bin/sync-codex.sha256`。Bundle replacement 失敗會回復上一版；binary 仍以最後一次 rename 完成替換。自訂安裝目錄可使用 `--prefix DIRECTORY`；只有已另外跑過測試時才建議加 `--skip-tests`。

產生可隨 binary 與 resource bundle 一起傳輸的 checksum manifest：

```bash
swift build -c release
scripts/checksum.sh \
  .build/release/sync-codex \
  .build/release/sync-codex.sha256
```

目標 Mac 在安裝 prebuilt binary 前可強制驗證 sidecar：

```bash
scripts/install.sh \
  --binary /PATH/TO/sync-codex \
  --checksum /PATH/TO/sync-codex.sha256
```

Prebuilt binary 預設從相鄰的 `sync-codex_SyncCodexCore.bundle/` 讀取 resources；若 bundle 放在其他位置，加 `--resources /PATH/TO/sync-codex_SyncCodexCore.bundle`。Manifest 必須同時包含 binary、`index.html`、`styles.css` 與 `app.js` digest。任何 checksum 不符時都不會碰觸既有安裝；來源中的 resource symlink 也會拒絕。

若兩台 Mac 的 CPU 架構不同，請分別建置，不要直接複製 binary。

若 MacBook 沒有 repository 或 Swift toolchain，可在建置 Mac 產生一個 CPU-specific transfer archive：

```bash
scripts/package-release.sh
# dist/sync-codex-VERSION-macos-arm64.tar.gz
# dist/sync-codex-VERSION-macos-arm64.tar.gz.sha256
```

封裝前會驗證 release binary 的 code signature、版本與 Mach-O architecture，archive 內包含 binary、dashboard bundle、逐檔 checksum、原子 installer 與安裝說明。同名 archive 預設不覆蓋；確定要替換時加 `--force`。把 archive 與外層 sidecar 一起傳到相同架構的 MacBook，然後：

```bash
shasum -a 256 -c sync-codex-*.tar.gz.sha256
tar -xzf sync-codex-*.tar.gz
cd sync-codex-*-macos-*
./install-prebuilt.sh
~/bin/sync-codex --version
```

目前 workspace 已準備 `dist/sync-codex-0.1.0-phase0-macos-arm64.tar.gz`；只有 MacBook 同為 Apple Silicon／arm64 時才能直接使用。Intel Mac 必須在 x86_64 toolchain 重新封裝。

確認 Codex 的絕對路徑：

```bash
which codex
```

SSH 的 non-interactive PATH 可能與 Terminal 不同，因此 remote device 的 `executable` 與 `codexExecutable` 建議都填絕對路徑。

## 3. 設定 MacBook SSH

在 MacBook 的「系統設定 → 一般 → 共享」開啟「遠端登入」，再從 Hub 測試：

```bash
ssh YOUR_USER@YOUR_MACBOOK.local true
```

Phase 0 使用 `BatchMode=yes`；如果上述命令仍要求輸入密碼，請先設定 SSH key：

```bash
ssh-keygen -t ed25519
ssh-copy-id YOUR_USER@YOUR_MACBOOK.local
```

macOS 沒有 `ssh-copy-id` 時，可手動把 Hub 的 `~/.ssh/id_ed25519.pub` 加到 MacBook 的 `~/.ssh/authorized_keys`。

## 4. 在 Hub 建立設定

```bash
~/bin/sync-codex init
```

這會建立 `.sync-codex/config.json`。依照 [config.example.json](../config.example.json) 加入 MacBook；結果大致如下：

```json
{
  "devices": [
    {
      "codexExecutable": "/ABSOLUTE/PATH/TO/codex",
      "codexHome": "~/.codex",
      "executable": "/Users/YOUR_MINI_USER/bin/sync-codex",
      "kind": "local",
      "name": "mac-mini",
      "projectRoots": ["~/Developer"]
    },
    {
      "codexExecutable": "/ABSOLUTE/PATH/TO/codex",
      "codexHome": "~/.codex",
      "executable": "/Users/YOUR_BOOK_USER/bin/sync-codex",
      "host": "YOUR_BOOK_USER@YOUR_MACBOOK.local",
      "kind": "ssh",
      "name": "macbook",
      "projectRoots": ["~/Developer"]
    }
  ],
  "schemaVersion": 1,
  "stateDirectory": ".sync-codex"
}
```

裝置名稱必須唯一，而且之後會用在 `--from`、`--to` 與 `--device`。

### Config schema 升級

新版 binary 可以讀取前一版 schema，但不會在一般命令中偷偷改寫設定。先查看 migration plan：

```bash
~/bin/sync-codex config status
~/bin/sync-codex config upgrade --json
```

確認版本與 backup 路徑後才執行：

```bash
~/bin/sync-codex config upgrade --apply --confirm
```

Apply 會先確認 config 自 plan 產生後沒有變更，再將原始 bytes 備份到 `.sync-codex/config-backups/`，權限設為 `600`，最後寫入並重新載入驗證。相同 schema 再執行是 no-op；未知的未來 schema 會拒絕讀取，避免新欄位被舊 binary 靜默丟失。

### 重新命名 device

Device name 同時存在於 config、thread index、project path mappings、handoff records、scan cache 與 AGENTS pair identifier，不能只手動改一個 JSON 欄位。先產生完整 migration plan：

```bash
~/bin/sync-codex devices rename \
  --from macbook \
  --to work-laptop
```

確認受影響筆數、AGENTS state moves、cache 與 backup directory 後執行：

```bash
~/bin/sync-codex devices rename \
  --from macbook \
  --to work-laptop \
  --apply --confirm
```

Plan 會記錄 config 與每個受影響 state file 的 SHA-256；apply 前重新計算，內容、檔案集合或目的地 collision 有變化就拒絕 stale plan。寫入前所有原始檔會備份到 `.sync-codex/device-renames/`，附 `manifest.json` 與完成 record，權限為 `600`。若 migration 中途失敗，工具會以備份 best-effort rollback，並保留 backup directory 供檢查。

## 5. 執行健康檢查

```bash
~/bin/sync-codex doctor
```

理想結果為 `Overall: healthy`。報告會檢查：

- 本機或 SSH 是否可達。
- Codex CLI 是否存在與版本。
- Remote `sync-codex` scanner 是否可執行。
- `~/.codex/sessions` 是否可掃描。
- 安裝的 Codex 版本是否與最新 index metadata 不同。

需要機器可讀結果時：

```bash
~/bin/sync-codex doctor --json
```

### 常駐 daemon 與 LaunchAgent

先手動執行單一 cycle，確認 index refresh 與 status record：

```bash
~/bin/sync-codex daemon once --timeout 15
~/bin/sync-codex daemon status
~/bin/sync-codex daemon status --json
```

Status 保存在 `.sync-codex/daemon-status.json`（`600`），包含 PID/version、cycle、最後起訖時間、下次排程、indexed thread count、成功 devices 與 per-device issues。直接前景常駐可使用：

```bash
~/bin/sync-codex daemon run --interval 300 --timeout 15
```

LaunchAgent 預設只產生 plist plan，不寫入或載入：

```bash
~/bin/sync-codex daemon install \
  --executable ~/bin/sync-codex \
  --interval 300 \
  --timeout 15
```

確認 absolute executable/config、logs 與 plist 路徑後安裝；加 `--load` 才同時執行 `launchctl bootstrap` 與 `kickstart`：

```bash
~/bin/sync-codex daemon install \
  --executable ~/bin/sync-codex \
  --interval 300 \
  --timeout 15 \
  --apply --confirm --load
```

既有不同 plist 會先備份到 `.sync-codex/launchd-backups/`；內容完全相同時是 no-op。移除也先 dry-run，apply 時先 `bootout`、備份 plist，再刪除原檔：

```bash
~/bin/sync-codex daemon uninstall
~/bin/sync-codex daemon uninstall --apply --confirm
```

### Local Web dashboard

先以 CLI 檢查 dashboard 使用的同一份 read model：

```bash
~/bin/sync-codex dashboard snapshot
~/bin/sync-codex dashboard snapshot --json
```

啟動手機友善的 local dashboard：

```bash
~/bin/sync-codex dashboard serve
# http://127.0.0.1:8420
```

也可指定未被占用的 port 與跨裝置搜尋 timeout：

```bash
~/bin/sync-codex dashboard serve --port 8842 --timeout 10
```

Server 固定只 bind `127.0.0.1`，不直接接受 LAN/Tailscale socket，也不會自動開啟瀏覽器。HTTP surface 只提供 GET：靜態 UI、`/healthz`、`/api/snapshot` 與 `/api/search?q=...`；並加上 CSP、`no-store`、frame 與 content-type 防護。Refresh 只重新讀取現有 index，不會觸發 scan 或其他寫入；若要取得新 threads，先讓 daemon 完成 cycle 或手動執行 `index refresh`。全文搜尋沿用既有 local/SSH isolation 與 private incremental cache。

Dashboard 的 desktop/mobile 視覺規格保存在 `docs/design/dashboard-concept-*.png`；實際 UI 是 SwiftPM bundled 的 semantic HTML、CSS 與 vanilla JavaScript，不把 thread 內容烘焙進圖片。

### iPhone notifications（ntfy）

先把 ntfy access token 放入權限 `600` 的獨立檔案；不要把 token 寫在 command arguments、repo 或 topic 名稱。使用長且不可猜的私人 topic，並以自有／受信任的 HTTPS ntfy server 為優先：

```bash
~/bin/sync-codex notifications configure \
  --server https://ntfy.example.com \
  --topic LONG_PRIVATE_TOPIC \
  --token-file ~/.config/sync-codex/ntfy-token

~/bin/sync-codex notifications configure \
  --server https://ntfy.example.com \
  --topic LONG_PRIVATE_TOPIC \
  --token-file ~/.config/sync-codex/ntfy-token \
  --apply --confirm

~/bin/sync-codex notifications test --kind completed
~/bin/sync-codex notifications test --kind completed --apply --confirm
~/bin/sync-codex notifications status
~/bin/sync-codex notifications list
```

設定檔只保存 token file path，不複製 bearer token；dry-run plan 在記憶體中以 token SHA-256 阻擋 stale apply。實際傳送時 token 放進暫存 `600` curl config、payload 走 stdin，兩者都不出現在 process arguments；暫存目錄傳送後刪除。Outbox 會保存 pending／delivered／failed、attempt count 與去敏錯誤，可用 `notifications retry EVENT_ID --apply --confirm` 重試。ntfy 的 topic 本身不是存取控制；使用 public server 前應閱讀 [ntfy publish security 說明](https://docs.ntfy.sh/publish/)。

啟用後，daemon cycle 會通知完成或錯誤；confirmed `--apply` 完成、需要 review 的 dry-run plan，以及 CLI 錯誤也會依 `--events` 選項通知。通知傳送失敗不會回滾或掩蓋原本的 sync 結果。

### Tailscale dashboard pairing

Tailscale CLI 與登入狀態就緒後，先檢查 tailnet identity，再對 loopback dashboard 產生 Serve plan：

```bash
~/bin/sync-codex pairing status
~/bin/sync-codex pairing serve --port 8420
~/bin/sync-codex pairing serve --port 8420 --apply --confirm
```

另開一個 process 維持 `dashboard serve --port 8420`。`pairing serve` 只執行 `tailscale serve --bg 8420`，不把 Swift server 改成非 loopback bind；初次啟用時依 [Tailscale Serve 文件](https://tailscale.com/docs/features/tailscale-serve)完成 HTTPS／Serve consent，並用 tailnet ACL 限制可連線帳號。

為 iPhone 建立 30 天、只含 `dashboard.read` scope 的 capability：

```bash
~/bin/sync-codex pairing create --label "Wei's iPhone" --ttl 2592000
~/bin/sync-codex pairing create --label "Wei's iPhone" --ttl 2592000 --apply --confirm
```

明文 token 只顯示一次；Hub state 只保存 SHA-256。把輸出的 `#capability=scx_...` fragment 接在 `pairing status` 顯示的 HTTPS DNS URL 後，用 iPhone Safari 開啟。Fragment 不會送到 HTTP request；dashboard JavaScript 將 token 放入該分頁的 `sessionStorage`、清除 address bar fragment，並只在 API request 使用 Bearer header。

Tailscale Serve 會注入受 tailnet 保護的 `Tailscale-User-Login` identity header。看到該 header 的 `/api/*` request 必須同時持有有效 capability；直接 loopback 存取維持無 token。靜態 assets 與 health check 不含 thread 資料。列出或撤銷 token：

```bash
~/bin/sync-codex pairing list
~/bin/sync-codex pairing revoke TOKEN_ID
~/bin/sync-codex pairing revoke TOKEN_ID --apply --confirm
```

## 6. 建立與搜尋對話索引

```bash
~/bin/sync-codex index refresh
~/bin/sync-codex threads
```

Remote SSH 預設 15 秒 timeout，可依網路調整並取得 machine-readable refresh report：

```bash
~/bin/sync-codex index refresh --timeout 5
~/bin/sync-codex index refresh --timeout 5 --json
```

每台 device 獨立 refresh。單一 remote timeout、offline 或回傳無效資料時，其他 devices 仍會更新；失敗 device 若存在上一版 index，會保留其 threads 並在 issue 中標示 preserved count，避免一次網路故障把既有索引清空。

常用篩選：

```bash
~/bin/sync-codex threads --device macbook
~/bin/sync-codex threads --query PROJECT_NAME
~/bin/sync-codex threads --active
~/bin/sync-codex threads --archived
~/bin/sync-codex threads --json
```

Index 只保存 thread metadata、第一則使用者訊息產生的標題、cwd、Git branch/commit/repository URL、active/archive 狀態、裝置與時間；不複製或改寫原始 session。Scanner 同時讀取 `sessions/` 與存在時的 `archived_sessions/`。

`index refresh` 以 path、file size、mtime 與 archive 狀態維護 per-device cache；未變更的 JSONL 直接重用已解析 metadata，移除或搬入 archive 的檔案會在下一次 refresh 收斂。Local cache 位於 `.sync-codex/scan-cache/`，remote cache 位於該 device 的 Codex home 下 `.sync-codex/scan-cache.json`，兩者權限皆為 `600`。診斷單一 scanner 的 cache 命中可使用：

```bash
~/bin/sync-codex scan \
  --codex-home ~/.codex \
  --cache /tmp/sync-codex-scan-cache.json \
  --stats
```

### Thread 全文搜尋與 project grouping

全文搜尋會比對 title、cwd，以及 session 中明確的 user/assistant message；不索引 tool output、function arguments、session instructions 或 SQLite：

```bash
~/bin/sync-codex threads search --query "bundle verification"
~/bin/sync-codex threads search --query "登入流程" --device macbook
~/bin/sync-codex threads search \
  --query "migration" \
  --project github.com/OWNER/REPOSITORY \
  --json
```

結果依 title 與 message occurrence 加權排序，最多顯示三段 snippet，並標示 device、archive status 與 canonical project。每台 device 獨立搜尋；remote timeout 或格式錯誤會成為 issue，其他 device 結果仍保留。Local extracted text cache 位於 Hub `.sync-codex/search-cache/DEVICE.json`；remote cache 留在 remote Codex home 的 `.sync-codex/search-cache.json`。兩者皆為 `600`，且只在 source file size/mtime 改變時重建。Remote 完整對話不會集中複製到 Hub，只回傳命中的 snippets。

依 normalized Git remote URL 分組；沒有 remote metadata 時使用 device-scoped path mapping 後的 cwd：

```bash
~/bin/sync-codex threads groups
~/bin/sync-codex threads groups --device macbook --json
```

## 7. Resume 對話

先預覽實際執行位置與命令：

```bash
~/bin/sync-codex resume THREAD_ID --dry-run
```

確認後執行：

```bash
~/bin/sync-codex resume THREAD_ID
```

需要同時送出下一則 prompt：

```bash
~/bin/sync-codex resume THREAD_ID --prompt "繼續完成測試"
```

本機 thread 會在記錄的 cwd 執行。MacBook thread 會開啟 interactive SSH，切到 MacBook 上的原始 cwd，再執行 `codex resume`。

### Resume readiness 與 clone-and-resume

每次真正 resume 前都會先檢查 owning device 的 project identity、branch、working tree、stash，以及 session metadata 記錄的 commit 是否仍存在。可先單獨查看文字或 JSON 報告：

升級到支援 readiness 的版本後，先執行一次 `index refresh`，讓舊 index 補入 session 的 commit hash 與 repository URL。

```bash
~/bin/sync-codex resume THREAD_ID --check
~/bin/sync-codex resume THREAD_ID --check --json
```

Repository HEAD 可以比 thread 建立時更新，但 required commit 必須仍可由 `git cat-file` 取得。Project identity 或 branch 不同、dirty working tree、非空 stash、commit 缺失與 remote scan error 都會阻止 resume。

Thread session 仍由 index 中的 owning device 擁有。以下命令只會產生 blocked report，並顯示原 owning host 的替代命令，不會在錯誤裝置執行同一 thread ID：

```bash
~/bin/sync-codex resume THREAD_ID --on OTHER_DEVICE --check
```

若 owning device 缺少 project，可從另一台 device 產生 clone-and-resume dry-run：

```bash
~/bin/sync-codex resume THREAD_ID --project-from SOURCE_DEVICE
```

預設 clone destination 是 mapping 解析後的 thread cwd，確保 clone 後能在相同位置 resume。也可指定其他目的地；若它與 thread cwd 不同，clone 後的第二次 readiness check 會要求先建立 `projects relocate` mapping，不會直接 resume。

確認 clone preflight 後才執行：

```bash
~/bin/sync-codex resume THREAD_ID \
  --project-from SOURCE_DEVICE \
  --apply --confirm
```

流程會 clone、驗證 identity/branch/HEAD、重新執行完整 readiness check，全部 ready 後才啟動 Codex。若 clone 成功但第二次檢查仍失敗，repository 會保留供檢查，Codex 不會啟動。

### 專案資料夾改名或搬移

Codex session 保存的是建立 thread 當下的固定 `cwd`。如果資料夾改名或搬到其他位置，先建立舊路徑到新路徑的 mapping：

```bash
~/bin/sync-codex projects relocate \
  --from "/Users/YOU/Developer/old-project" \
  --to "/Users/YOU/Projects/new-project"
```

預設會套用到設定中唯一的 local device；若有多台同類裝置，或要設定 remote Mac，請加上 `--device DEVICE_NAME`。目的地是本機時會先確認資料夾存在。mapping 同時套用到其下所有子目錄，因此 thread 原本位於 `old-project/Sources/App` 時會從 `new-project/Sources/App` resume。

查看或移除 mapping：

```bash
~/bin/sync-codex projects list
~/bin/sync-codex projects remove \
  --from "/Users/YOU/Developer/old-project"
```

資料保存在 `.sync-codex/project-paths.json`，不會修改 Codex session JSONL 或私有 SQLite。`threads` 會顯示解析後的新路徑，且 `--query` 可以用新路徑搜尋。之後再次搬移時可以加入「目前位置 → 新位置」的 mapping；解析時會安全串接多次搬移記錄。

### 檢查 Git 專案狀態

先執行 `index refresh`，再建立跨裝置 Git snapshot：

```bash
~/bin/sync-codex index refresh
~/bin/sync-codex projects status
~/bin/sync-codex projects status --device macbook
~/bin/sync-codex projects status --json
```

工具會從 indexed thread 的 `cwd` 向上尋找 repository，並遞迴掃描各 device 在 config 設定的 `projectRoots`。表格包含 normalized project identity、branch 或 detached HEAD、相對 upstream 的 ahead／behind，以及 staged、modified、untracked、conflicted、stash 狀態。跨裝置 comparison 會指出不同 branch、可證明的 ahead 或 diverged commit histories，以及相同 repository 名稱使用不同 canonical remote 的情況。JSON 另外包含完整 HEAD、remote URL、upstream、commit frontier、最後一次 `FETCH_HEAD` 修改時間與掃描時間。

Project Doctor 不會自動 fetch，因此 ahead／behind 是依本機目前保存的 upstream ref 計算，`fetchedAt` 也只是最近一次既有 fetch 的時間。Remote snapshot 透過 SSH 執行相同版本的 `sync-codex projects scan`；單一 remote offline 時，報告仍保留其他 device 的 snapshot，並在該 device 下顯示 issue。

### 安全建立缺少的專案

從 `projects status` 複製 normalized project identity，先產生 dry-run plan：

```bash
~/bin/sync-codex projects sync \
  --project github.com/OWNER/REPOSITORY \
  --from mac-mini \
  --to macbook
```

若 target config 只有一個 `projectRoots`，目的地預設為該 root 加上 repository 名稱；否則必須明確指定：

```bash
~/bin/sync-codex projects sync \
  --project github.com/OWNER/REPOSITORY \
  --from mac-mini \
  --to macbook \
  --destination "~/Developer/REPOSITORY"
```

Plan 會透過本機 Git 或 SSH 確認 clone root 存在且可寫、目的地不存在、canonical remote credentials 可用、branch 存在，並要求 remote branch HEAD 與來源 HEAD 完全一致。來源有尚未 push 的 commits 時會顯示警告並阻止 apply，因為一般 clone 無法取得那些 commits。

確認 plan 的 remote、branch、commit 與目的地後，才同時加入兩個寫入旗標：

```bash
~/bin/sync-codex projects sync \
  --project github.com/OWNER/REPOSITORY \
  --from mac-mini \
  --to macbook \
  --apply --confirm
```

若 target 缺少 repository，這會 clone 並 checkout 與來源相同的 branch，隨即重新掃描 destination，驗證 normalized identity、branch 與 HEAD。工具不會執行 package install、setup script 或 repository 內的其他命令。

若 target 已有同 identity、同 branch 的 repository，只有以下條件全部成立才會產生 fast-forward plan：

- working tree 沒有 staged、modified、untracked 或 conflicted files。
- stash 為空，且不是 detached HEAD。
- target 沒有 ahead commits，並已知 behind upstream。
- canonical remote branch HEAD 與來源 HEAD 相同。
- target HEAD 是預期 HEAD 的 ancestor。

Dry-run 只執行 read-only preflight 與 `ls-remote`，不會 fetch。加入 `--apply --confirm` 後才 fetch 指定 branch 到 `FETCH_HEAD`，再次驗證所有條件，再更新 checkout 並重新掃描。Dirty、diverged、branch mismatch、remote mismatch、HEAD race 或未 push commit 都會阻止更新。此流程不執行 `git merge`、rebase、reset、clean 或 push。

### 移交尚未 push 的 commits 與 Codex thread

一般 `projects sync` 刻意不會取得尚未 push 的 commit。若來源 thread 確實依賴這些 commit，可先產生 project handoff dry-run：

```bash
~/bin/sync-codex handoff THREAD_ID --to macbook
```

Plan 只在以下條件全部成立時允許 apply：來源與目標是不同 device；兩端 working tree 都 clean 且 stash 為空；來源是 attached branch、相對 upstream 只有 ahead 沒有 behind；目標已有相同 canonical project、位於相同 branch，且 HEAD 正好等於來源記錄的 upstream HEAD；thread metadata 的 required commit 是來源 HEAD 的 ancestor。

確認來源／目標路徑、commit 範圍與新 branch 後執行：

```bash
~/bin/sync-codex handoff THREAD_ID --to macbook --apply --confirm
```

流程會：

1. 在來源建立只含 `upstream..HEAD` 的 `git bundle`，驗證 advertised branch HEAD 並計算 SHA-256。
2. 經 SSH 傳輸 bundle；目標重新驗證 identity、原 HEAD、clean/stash、checksum、bundle prerequisite 與 advertised HEAD。
3. Fetch 到 `refs/sync-codex/handoffs/HANDOFF_ID`，建立並 checkout `sync-codex/handoff/HANDOFF_ID`，重新掃描 branch、HEAD、clean state 與 required commit。
4. 只傳來源 thread 的單一 rollout JSONL 到目標暫存 `600` 檔，呼叫目標 Codex app-server 的原生 `thread/fork`，並以目標 repository 作為新 cwd。
5. 驗證新 thread 已由目標 Codex 持久化，並在 Hub 保存來源／目的 thread IDs、fork lineage、bundle hash、commit 與 branch。

此功能不複製 SQLite、整個 `~/.codex`、未提交 workspace 內容，也不執行 merge、rebase、reset、clean、push、install 或 repository script。任何目標寫入前都需要 `--apply --confirm`；失敗會留下可查詢的 record，已建立的 handoff branch/ref 會保留供人工檢查，不會自動刪除或回滾。

查看追蹤記錄：

```bash
~/bin/sync-codex handoff list
~/bin/sync-codex handoff show HANDOFF_ID
~/bin/sync-codex handoff list --json
```

## 8. 第一次同步 AGENTS.md

先檢查狀態與差異：

```bash
~/bin/sync-codex agents status
~/bin/sync-codex agents diff --from mac-mini --to macbook
```

如果兩端檔案原本不同，工具因為還沒有 common base，會拒絕直接覆蓋。確認 Mac mini 是正確來源後才執行：

```bash
~/bin/sync-codex agents sync --from mac-mini --to macbook --force
```

若應以 MacBook 為準，交換 `--from` 與 `--to`。

## 9. 日常同步

建立 common base 後，通常不再使用 `--force`：

```bash
~/bin/sync-codex agents sync --from mac-mini --to macbook
```

同步行為：

- 只有來源修改：安全複製到目的地。
- 只有目的地修改：拒絕覆蓋，提示交換方向。
- 兩邊修改不同段落：三方合併後寫回兩端，使內容一致。
- 兩邊修改同一段：不寫回任何一端，只建立 conflict preview。

`agents push` 與 `agents pull` 是 `agents sync` 的別名，實際方向一律由 `--from`、`--to` 決定。

`index refresh`、完整 AGENTS sync transaction 與 device rename 會取得 `.sync-codex/hub.lock` 的 non-blocking advisory lock。若另一個 Hub process 正在更新相同 state directory，命令會立即停止並指出 lock/operation，不會等待後交錯寫入；前一個 process 結束後 lock 由作業系統自動釋放。

### Work／Personal profiles 與 device overlay

Profile 是 Hub 保存的 global `AGENTS.md` base；assignment 決定每台 device 使用哪個 profile，並可在 base 後附加只屬於該 device 的 overlay。先用檔案建立或更新 profile，預設只顯示 plan：

```bash
~/bin/sync-codex agents profiles set \
  --name work \
  --file ~/Documents/agents-work.md

~/bin/sync-codex agents profiles set \
  --name work \
  --file ~/Documents/agents-work.md \
  --apply --confirm
```

將 `work` 指派給 MacBook，並附加該機器專用規則；不提供 `--overlay-file` 代表這次 assignment 沒有 overlay，也可用來清除舊 overlay：

```bash
~/bin/sync-codex agents profiles assign \
  --device macbook \
  --profile work \
  --overlay-file ~/Documents/agents-macbook.md

~/bin/sync-codex agents profiles assign \
  --device macbook \
  --profile work \
  --overlay-file ~/Documents/agents-macbook.md \
  --apply --confirm
```

同樣可建立 `personal` 並指派給其他 device。啟用前先列出 assignment 並查看確切 render：

```bash
~/bin/sync-codex agents profiles list
~/bin/sync-codex agents profiles render --device macbook
~/bin/sync-codex agents profiles activate --device macbook
```

確認 profile、device、rendered hash 與目前 target hash 後才寫入：

```bash
~/bin/sync-codex agents profiles activate \
  --device macbook \
  --apply --confirm
```

Profile state 位於 `.sync-codex/agent-profiles.json`（`600`），不修改 config schema。Set、assign 與 activate 都持有 Hub lock；apply 會重查 state SHA-256。Activate 也會重讀 local/SSH 目標 hash，若 plan 之後任一側變更就拒絕，實際寫入委派既有 AGENTS adapter，因此覆蓋前仍建立 timestamped backup，remote content 只走 SSH stdin。Device rename 會連同 assignment 一起備份與遷移。

## 10. 衝突與復原

重疊衝突會回報類似路徑：

```text
.sync-codex/agents/PAIR_ID.conflict.md
```

開啟檔案處理 `<<<<<<<`、`=======`、`>>>>>>>` 標記，再把完成版本放到想作為來源的 Mac，重新執行一次帶 `--force` 的 sync。

每次替換既有 AGENTS 前，原檔會備份到：

```text
~/.codex/.sync-codex-backups/AGENTS-YYYYMMDD-HHMMSS-SSS-ID.md
```

從 Hub 列出任一 local/SSH device 的 backup：

```bash
~/bin/sync-codex agents backups list --device macbook
~/bin/sync-codex agents backups list --device macbook --json
```

Restore 預設只產生包含 backup/current SHA-256 的 plan；apply 前會重驗兩者未變，restore 時仍會先把目前 `AGENTS.md` 建立一份新 backup：

```bash
~/bin/sync-codex agents backups restore \
  --device macbook \
  --backup AGENTS-TIMESTAMP-ID.md

~/bin/sync-codex agents backups restore \
  --device macbook \
  --backup AGENTS-TIMESTAMP-ID.md \
  --apply --confirm
```

Prune 依 mtime 保留最新 N 份，先 dry-run 列出每個將刪除的 name/hash，再明確確認：

```bash
~/bin/sync-codex agents backups prune --device macbook --keep 20
~/bin/sync-codex agents backups prune --device macbook --keep 20 --apply --confirm
```

手動還原前先查看檔案並再次備份目前版本：

```bash
ls -lt ~/.codex/.sync-codex-backups
cp ~/.codex/AGENTS.md ~/.codex/AGENTS.before-manual-restore.md
cp ~/.codex/.sync-codex-backups/SELECTED_BACKUP.md ~/.codex/AGENTS.md
```

## 11. 建議日常流程

```bash
~/bin/sync-codex doctor
~/bin/sync-codex index refresh
~/bin/sync-codex agents status
~/bin/sync-codex agents sync --from mac-mini --to macbook
~/bin/sync-codex threads --query PROJECT_NAME
```

## 12. 安全與限制

- `.sync-codex/` 權限為 `700`，其中 config、index、base 與 conflict 檔案為 `600`。
- AGENTS 內容透過 SSH stdin 傳送，不放在 command line。
- Phase 0 不同步整個 `~/.codex`，不寫入 Codex SQLite。
- Phase 0 不把 thread 搬到另一台 Mac，而是在 owning host resume。
- Project-level `AGENTS.md` 建議繼續交由各 repository 的 Git 管理；本功能目前同步 global `~/.codex/AGENTS.md`。
- Codex JSONL 與 remote interfaces 可能隨版本改變；更新 Codex 後先執行 `doctor` 與 `index refresh`。
