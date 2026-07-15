# sync-codex 操作手冊

Phase 0 採 Hub-and-spoke 模式：選一台經常在線的 Mac 作為 Hub，建議使用 Mac mini。所有 index、common base 與同步狀態都由 Hub 管理；MacBook 只需安裝 scanner binary 並開放 SSH。

## 1. 系統需求

- macOS 13 或更新版本。
- Swift 6 toolchain，或已建置的 `sync-codex` binary。
- 每台 Mac 都安裝 Codex CLI。
- Hub 可以用 SSH key 免密碼連入另一台 Mac。
- Git CLI 可用；AGENTS 三方合併使用 `git merge-file`。

## 2. 在兩台 Mac 安裝

在 Mac mini 與 MacBook 各自進入此 repository：

```bash
swift test
swift build -c release
mkdir -p ~/bin
cp .build/release/sync-codex ~/bin/sync-codex
~/bin/sync-codex --version
```

若兩台 Mac 的 CPU 架構不同，請分別建置，不要直接複製 binary。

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
      "name": "mac-mini"
    },
    {
      "codexExecutable": "/ABSOLUTE/PATH/TO/codex",
      "codexHome": "~/.codex",
      "executable": "/Users/YOUR_BOOK_USER/bin/sync-codex",
      "host": "YOUR_BOOK_USER@YOUR_MACBOOK.local",
      "kind": "ssh",
      "name": "macbook"
    }
  ],
  "schemaVersion": 1,
  "stateDirectory": ".sync-codex"
}
```

裝置名稱必須唯一，而且之後會用在 `--from`、`--to` 與 `--device`。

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

## 6. 建立與搜尋對話索引

```bash
~/bin/sync-codex index refresh
~/bin/sync-codex threads
```

常用篩選：

```bash
~/bin/sync-codex threads --device macbook
~/bin/sync-codex threads --query PROJECT_NAME
~/bin/sync-codex threads --json
```

Index 只保存 thread metadata、第一則使用者訊息產生的標題、cwd、branch、裝置與時間；不複製或改寫原始 session。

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
