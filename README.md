# desk-console

把閒置智慧型手機或平板固定放在桌邊，變身成一台專屬的 **Windows 桌面控制台**：點按按鈕即可快速啟動電腦上的程式、捷徑、網頁或資料夾，透過電腦端本機網頁編輯器拖曳編排按鈕並即時同步至手機畫面，同時內建即時系統與 NVIDIA 顯卡數據監測、三頁左右滑動（快速啟動／數據監測／時鐘狀態與夜間調暗）、本機唯讀 AI Session 狀態小卡、Antigravity 額度顯示、按鈕資料夾（群組）、自定義按鈕 icon 圖片，以及 AI 權限請求批核（通知、單鍵拒絕與受控條件式遠端允許）。

**目前版本：Protocol v0.9（包 4 階段 B 方案 B2）**（向下相容 v0.2–v0.8 與舊版 `config.yaml`）。

### 功能亮點

- **快速啟動白名單**：4×3 深色玻璃擬態按鈕格，支援 `launch`／`url`／`folder` 動作，手機端只傳送 `action_id`。
- **本機網頁編輯器**：`http://localhost:8765/admin` 拖曳排序、即時同步手機、自動備份與原子寫入。
- **即時數據監測**：CPU／記憶體／網路／運行時間，選配 NVIDIA GPU 使用率、VRAM 與溫度。
- **Antigravity 額度顯示（v0.5）**：電腦端於背景執行緒透過 `agy usage --json`（`shell=False`、10 秒逾時）取得 Claude 與 Gemini 額度並快取 3 分鐘，失敗時保留舊資料並標示更新時間，手機端支援 30 秒冷卻手動重整；`ai_sessions` 保留 Codex 唯讀偵測。
- **按鈕資料夾／群組（v0.6）**：頂層資料夾按鈕點入 4×3 子格（最多 11 顆子按鈕＋右下角固定「上一頁」），深度限一層，編輯器可於預覽中點入資料夾拖曳排序並即時同步，向下相容舊版 `config.yaml`。
- **自定義按鈕 icon 圖片（v0.7）**：支援上傳 PNG／JPG／WebP（magic-bytes 檢查、`≤ 512 KB`、`≤ 1024×1024`），由系統產生隨機檔名存於本機 `pc-agent/icons/`（已進 `.gitignore`），區網 Bearer 認證搭配雙層快取（記憶體＋磁碟），載入失敗自動 fallback 回 Emoji，刪除或替換時自動清理孤立圖檔。
- **AI 權限請求批核（v0.8 / v0.8.1 階段 A → v0.9 階段 B 方案 B2：受控條件式遠端 Allow＋顯眼化遮罩）**：
  - **底層安全與自動橋接（方案 A+C 混合）**：提供雙層驗證之 localhost 中繼 API（`loopback`＋`approvals.relay_token`）、128-bit 隨機 `approval_ref`、單次決定防重、雙端規範化 `content_sha256` 驗簽、60 秒逾時自動失效退回電腦端、斷線 fail-closed，以及全事件本機 `pc-agent/audit/approvals.jsonl` 稽核紀錄（已進 `.gitignore`）。`pc-agent/orca_watcher.py` 採純 Python 背景唯讀觀察者（僅在 `connected_clients > 0` 時每 1 秒唯讀輪詢 `orca orchestration inbox --full --json`，啟動基準線防重播歷史、異常退避 2s→30s、只讀不寫）；`pc-agent/relay_bridge.py`（`forward`／`wait`／`resolve`）搭配 `source_approval_id` 跨路徑去重，由 coordinator 以真實身分執行 `orca orchestration deny`／`approve`（絕不偽造 `--from`）。
  - **階段 B 方案 B2 受控條件式 Allow**：
    - **開放資格**：僅對 `kind` 為 `command` 或 `file_edit`、前後端皆獨立複驗通過 `content_complete == true`、且本機 `approvals.allow_enabled` 為 `true`（預設啟用，可隨時改 `false` 一鍵退回 Deny-only）的請求開放 Allow；凡 `content_complete == false` 或其他類型一律強制鎖死 Allow，只留 Deny。
    - **雙重 `content_complete` Fail-Closed 判定**：(1) 空白／長度／省略號門檻（非空、不可達 `2,000` Unicode 字元上限、結尾不可含 `\u2026` `…`）；(2) `file_edit` Unified Diff Hunk 行數核對（須含有效 `@@ -a,b +c,d @@` 標頭且每個 hunk 的實際刪除／新增／上下文行數精確吻合標頭計數，支援多 hunk 檔名分隔格式；任一截斷或異常一律鎖死 Allow）。
    - **兩階段誠實確認與 CAS 防偽造**：手機送出 Allow 先進入中間態 `allow_requested`（60 秒執行緩衝），由 coordinator 執行真實 `orca orchestration approve` 後回報 `/resolved(allowed)` 才廣播 `allowed`（1.5s 自動關閉）；失敗或逾時誠實轉 `delivery_failed`（`allow_failed`），絕不假裝已允許；`/resolved(allowed)` 強制僅可從 `allow_requested` 轉入（否則 `409 Conflict`＋`allow_blocked` 稽核）。
  - **手機端防誤觸與顯眼化遮罩**：內容可捲動時須**捲動至底端**才解鎖 Allow（短內容自動解鎖），且須**長按 1.5 秒**才送出 Allow（提前放開取消不送；Deny 維持單擊急煞）；斷線、`≤ 3s` 倒數、逾時或雙端 `content_sha256` 不符立即鎖死並中止長按；新增外框呼吸燈（青藍／琥珀／紅警示）、放大標題與 `COMMAND`／`FILE EDIT`／佇列徽章、倒數 15s／10s 變色警示、結果與逾時自動關閉（`allowed`／`denied` 1.5s、`already_resolved` 0.6s、失敗類 2.0s、`expired` 3.0s）、一次性 `approval_displayed` 顯示起算 TTL（不扣排隊時間）與 `welcome.pending_approval_refs` 重連對帳（全程零 `BackdropFilter`、零新增第三方依賴）。

本專案採 **MIT 授權**開源，手機端使用 **Flutter** 開發（目前優先驗證 Android，保留日後擴充至 iOS／平板／桌面端的彈性），搭配 Windows 端 **Python（FastAPI）** 輕量服務與零建置原生 HTML/CSS/JS 網頁編輯器（`admin/`），透過純區網 WebSocket 即時通訊。

> **開發驗證機範例**：本專案以台灣版 **vivo Y27 5G**（Android 13 / Funtouch OS 13、6.64 吋 LCD）作為開發與實機驗證機範例，但任何支援 Android 的舊手機或平板皆可使用。

---

## 整體架構

```text
┌───────────────────────────┐   Wi-Fi 區網 / WebSocket    ┌───────────────────────────┐
│   手機端 App (Flutter)     │ ◄─────────────────────────► │  Windows 電腦端服務        │
│   - 橫放、全螢幕、前景常亮  │   ws://<host>:8765/ws       │  (pc-agent / FastAPI)     │
│   - 三頁滑動：啟動/監測/時鐘│   JSON 文字訊息 + Token 驗證 │  - 讀取 config.yaml 白名單 │
│   - 深色玻璃擬態 4×3 按鈕格│   Protocol v0.9             │  - 執行 launch/url/folder │
│   - 即時監測、電量與夜間調暗│                             │  - psutil + nvidia-smi 監測│
│   - 額度顯示與 Codex 唯讀卡│                             │  - agy 額度與 Codex 狀態   │
│   - AI 權限批核(條件式Allow)│                             │  - /api/approvals 中繼 API │
│   - 僅傳送 action_id       │                             │  - 僅限本機 /admin 編輯器  │
└───────────────────────────┘                             └─────────────▲─────────────┘
                                                                        │ localhost only
                                                                        │ /admin + /api/* (+ relay_token)
                                                          ┌─────────────┴─────────────┐
                                                          │  本機管理介面與中繼協作    │
                                                          │  - 網頁編輯器 (admin/)     │
                                                          │  - Orca Coordinator 中繼  │
                                                          └───────────────────────────┘
```

**核心設計原則**：手機端只負責顯示與觸控，永遠不傳送檔案路徑、網址或系統指令；所有可執行動作皆集中定義於電腦端 `pc-agent/config.yaml` 白名單，透過本機網頁編輯器修改按鈕後可即時同步至手機，不需重新編譯 App。

---

## 目前里程碑狀態

| 里程碑 | 內容 | 狀態 |
|---|---|---|
| **M0 骨架** | `pc-agent` 區網 WebSocket 服務、首次啟動自動產生 `config.yaml` 與隨機 token、常數時間 token 驗證；手機端設定頁、設定保存與指數退避自動重連（上限 30 秒） | **已完成** |
| **M1 快速啟動** | 伺服器下發按鈕清單、4×3 按鈕格、支援 `launch`（`.exe`／`.lnk`／`.url` 捷徑）／`url`（`http(s)://` 與 `steam://` 等安全協定）／`folder` 白名單動作、即時執行回饋與 1 秒防誤觸 | **已完成** |
| **M1.5 網頁編輯器、即時同步與深色玻璃擬態美化** | 僅限本機的 `admin/` 網頁編輯器（4×3 拖曳排序、新增／編輯／刪除按鈕、Emoji 選擇器、本機檔案／資料夾瀏覽、自動備份與原子寫入）、`buttons_updated` 即時推播同步、手機端深色玻璃擬態（`dark_glass`）介面與主題強調色下發；協定升級至 v0.3 | **已完成** |
| **M2 數據監測** | `pc-agent` 以 `psutil` 每秒推送 CPU／記憶體／網路上傳下載速率／系統運行時間，並選配透過 `nvidia-smi` 讀取 NVIDIA GPU 使用率、VRAM 與溫度（無 NVIDIA 顯卡時自動隱藏不報錯）；App 端採深色玻璃擬態、零 `BackdropFilter` 設計，提供即時卡片與 60 秒 sparkline 走勢圖 | **已完成** |
| **M3 體驗打磨** | 三頁 `PageView` 左右滑動與底部指示點（快速啟動／數據監測／時鐘與狀態）、時鐘與狀態頁（大時鐘＋日期＋電腦連線狀態＋手機電量與充電狀態）、夜間調暗手動切換與設定持久化（透過 Android 原生視窗亮度調整）、以及斷線自動重連 | **已完成** |
| **AI Session 唯讀狀態（Phase 3 第一項）** | 協定升級至 v0.4：`pc-agent` 每 5 秒以**本機唯讀／程序與狀態偵測**方式彙整本機 AI Agent 執行狀態，嚴格白名單去敏後推播 `ai_sessions` 至手機端數據監測頁顯示；v0.5 起保留 Codex 唯讀狀態偵測 | **已完成（v0.4）** |
| **包 1：Antigravity 額度顯示** | 協定升級至 v0.5：`pc-agent` 於背景執行緒呼叫本機 `agy usage --json`（`shell=False`、10 秒逾時，不阻塞每秒 `metrics` 推播），顯示 Claude 與 Gemini 額度並快取 3 分鐘；呼叫失敗時保留上次成功資料並標示更新時間；手機端可手動重整（30 秒冷卻）；`ai_sessions` 保留 Codex 唯讀偵測 | **已完成（v0.5）** |
| **包 2：按鈕資料夾／群組** | 協定升級至 v0.6：頂層資料夾按鈕點入 4×3 子格（最多 11 顆子按鈕＋右下角固定「上一頁」）、資料夾深度限一層；編輯器預覽可點入資料夾拖曳排序並即時同步手機；向下相容舊版 `config.yaml`；安全邊界維持白名單 `action_id` | **已完成（v0.6）** |
| **包 3：自定義按鈕 icon 圖片** | 協定升級至 v0.7：編輯器上傳 PNG／JPG／WebP（`≤ 512 KB`、`≤ 1024×1024`），純標準函式庫 magic-bytes 驗證並由系統產生隨機檔名，存放於本機 `pc-agent/icons/`（已列入 `.gitignore`）；區網手機以 Bearer token 驗證讀取並採雙層快取（記憶體＋磁碟），載入失敗自動 fallback 回 Emoji；刪除或替換按鈕時自動清理孤立圖檔 | **已完成（v0.7）** |
| **包 4（階段 A）：AI 權限請求批核（通知＋Deny-only）** | 協定升級至 v0.8：新增雙層驗證之 localhost 中繼 API（`loopback`＋`approvals.relay_token`）、128-bit 隨機 `approval_ref`、單次決定防重、雙端規範化 `content_sha256` 驗簽、60 秒逾時自動失效退回電腦端、斷線 fail-closed、手機全螢幕批核覆蓋層（僅提供 Deny，不開放 Allow），以及本機 `pc-agent/audit/approvals.jsonl` 稽核紀錄（已列入 `.gitignore`） | **已完成（v0.8）** |
| **v0.8.1：批核自動轉交橋接與遮罩體驗升級（方案 A+C 混合）** | 維持 Protocol v0.8 向下相容與嚴格 Deny-only：`pc-agent/orca_watcher.py` 背景唯讀觀察者（僅於 `connected_clients > 0` 每 1 秒輪詢、啟動基準線、2s→30s 退避）＋`pc-agent/relay_bridge.py`（`forward`／`wait`／`resolve`、`source_approval_id` 跨路徑去重、兩階段 `deny_requested`＋60s 執行緩衝＋CAS `/resolved` `409` 防覆寫）；App 端補齊自動關閉倒數、多筆佇列提示、一次性 `approval_displayed` 顯示起算 TTL 與 `welcome.pending_approval_refs` 重連對帳 | **已完成（v0.8.1）** |
| **包 4（階段 B，方案 B2）：受控條件式遠端 Allow＋顯眼化遮罩** | 協定升級至 v0.9（向下相容 v0.2–v0.8）：前後端獨立雙重 `content_complete` fail-closed 判定（空白／2,000 字元上限／`\u2026` 省略號＋`file_edit` Unified Diff `@@` hunk 行數精確核對）；僅對 `allow_enabled == true` 且完整之 `command`／`file_edit` 開放 `["allow", "deny"]`；兩階段誠實 `allow_requested`（60s 執行緩衝＋`/resolved(allowed)` 僅允許從 `allow_requested` 轉入防偽造）；App 端捲到底解鎖＋長按 1.5s Allow、外框呼吸燈、`COMMAND`／`FILE EDIT`／佇列徽章與倒數 15s／10s 變色警示 | **已完成（v0.9）** |
| **Phase 2** | Tauri 桌面殼（`desktop/`）、手機與電腦開機自啟、QR Code 配對、天氣、媒體／音量控制 | 規劃中 |

### 已知限制（Known Limitations）

- **額度與 AI Session 偵測**：
  - **Claude 與 Gemini 額度**現已可透過電腦端本機官方 `agy usage --json` CLI 讀取並顯示於手機數據監測頁（需電腦已安裝並登入 Antigravity CLI）。
  - `ai_sessions` 維持**本機程序／rollout 唯讀偵測**，絕不逆向或直接呼叫各廠商雲端 API；目前保留並穩定偵測 **Codex** 本機工作階段。
- **系統監測與連線邊界**：
  - 系統溫度目前僅透過 `nvidia-smi` 讀取 NVIDIA GPU 溫度，不讀取 CPU 溫度（避免引入系統驅動或管理員權限依賴）。
  - 區網 WebSocket 採明文 `ws://`，跨網遠端存取須改走 Tailscale 等私人加密網路，不可對外開放 Port Forwarding。
- **AI 權限請求批核（v0.8 / v0.8.1 / v0.9 階段 B 方案 B2）**：
  - 批核僅涵蓋 **Orca orchestration worker**（不涵蓋一般手動對話、bot 聊天室或獨立 Codex TUI／exec）。
  - 背景觀察者每 1 秒唯讀偵測（僅在手機連線時啟用）；若電腦端在 1 秒內快速處理完畢，手機不跳遮罩屬設計行為。
  - **大型檔案修改 diff 截斷鎖死 Allow**：Orca 會於 `2,000` 字元處截斷 `summary.detail`（加 `\u2026` 省略號），故大型檔案修改會被前後端雙重 `content_complete` 判定為 `false`，**強制鎖死 Allow、只留 Deny**，須回電腦端確認放行。
  - **60s／61s 執行緩衝邊界**：手機送出 Deny 或 Allow 後，因需等待 LLM coordinator 喚醒並執行真實 Orca CLI（實測單筆約 30–46 秒），若偶發雙筆同時湧入或 LLM 延遲超過 **60 秒**執行緩衝（如實測曾出現 61 秒），後端會依 fail-closed 原則先記為 `delivery_failed`（絕不假裝已執行），即使後續 CLI 送達 worker 亦誠實退回電腦端確認。
  - **Orca 全域 Coordinator Approve 開關與安全約束**：遠端 Allow 需由使用者於 Orca 手動開啟全域設定「允許協調者核准工作者權限」（預設關閉，該設定對所有支援 coordinator 生效）；若未開啟或將 `approvals.allow_enabled` 設為 `false`，系統自動維持 Deny-only。使用遠端 Allow 時，coordinator **僅可**在收到 `desk-console` 手機明確 Allow 決定、且 `content_complete == true` 並有對應 `pc-agent/audit/approvals.jsonl` 稽核紀錄時執行 `orca orchestration approve`，絕不自行判斷放行、絕不偽造 `--from`。

> **關於桌面殼（`desktop/`）**：網頁版編輯器 `http://localhost:8765/admin` 已提供完整的本機圖形化編輯與即時同步體驗；後續規劃以 Tauri 封裝同一份 `admin/` 介面提供獨立視窗與系統匣圖示。

---

## 專案目錄結構

```text
desk-console/
├── admin/                               # 電腦端網頁編輯器（零建置原生 HTML/CSS/JS）
│   ├── index.html                       # 4×3 所見即所得編輯器與本機檔案瀏覽視窗
│   ├── styles.css                       # 深色玻璃擬態介面樣式
│   └── app.js                           # 拖曳排序、表單驗證、/api/buttons 與 /api/browse 整合
├── app/                                 # Flutter 手機端 App（Android 先行，保留跨平台）
│   ├── android/                         # 已內建 Android 平台骨架與 MainActivity.kt 原生橋接
│   ├── android_reference/               # 原生橋接參考檔與重建 Android 骨架說明
│   ├── lib/                             # Flutter UI、WebSocket 客戶端、完整性複驗工具與設定保存
│   ├── test/                            # Flutter 單元與 Widget 測試（含階段 B2 遮罩與完整性測試）
│   └── pubspec.yaml                     # Dart / Flutter 套件設定
├── pc-agent/                            # Windows Python 電腦端服務
│   ├── agent.py                         # 主程式（FastAPI + WebSocket v0.9 + localhost 管理與批核中繼 API）
│   ├── actions.py                       # 白名單動作執行器（.exe/.lnk/.url、安全協定網址、資料夾）
│   ├── metrics.py                       # psutil 系統監測與選配 nvidia-smi GPU 採集器
│   ├── ai_sessions.py                   # 純唯讀本機 AI Session 狀態採集與白名單去敏器（保留 Codex）
│   ├── agy_usage.py                     # 本機 `agy usage --json` 額度採集、快取與冷卻控制（v0.5）
│   ├── icons.py                         # 自訂按鈕 icon 驗證、隨機檔名儲存與孤立檔清理（v0.7）
│   ├── approvals.py                     # AI 權限批核狀態機（兩階段 allow/deny_requested、雙重完整性複驗、CAS、排隊顯示 TTL）與稽核（v0.8–v0.9）
│   ├── orca_watcher.py                  # 純 Python 背景唯讀 Orca Inbox 觀察者（僅有連線時 1s 輪詢、基準線、退避）（v0.8.1 / v0.9）
│   ├── relay_bridge.py                  # 本機批核橋接 CLI（forward / wait / resolve，支援 allow/deny 跨路徑去重）（v0.8.1 / v0.9）
│   ├── config.example.yaml              # 設定檔範本（安全可提交，含 approvals.allow_enabled 預設與通用佔位設定）
│   ├── requirements.txt                 # Python 相依套件（含 FastAPI、uvicorn、PyYAML、psutil）
│   ├── tests/fixtures/                  # 去敏後的測試樣本資料
│   ├── test_agent.py                    # 單元、WebSocket、監測、AI Session、資料夾與管理 API 安全測試
│   ├── test_agy_usage.py                # Antigravity 額度採集測試
│   ├── test_icons.py                    # 自訂 icon 上傳／讀取／清理安全測試
│   ├── test_approvals.py                # AI 權限批核階段 A/B2 狀態機、完整性複驗、緩衝窗、CAS、排隊顯示 TTL 與稽核測試
│   ├── test_orca_watcher.py             # 背景唯讀 Orca Inbox 觀察者基準線、分類、去重、暫停與退避測試
│   └── test_relay_bridge.py             # 本機批核橋接 CLI 單元與子行程端到端測試
├── shared/
│   └── protocol.md                      # WebSocket + JSON 與管理／批核中繼 API 協定規格（v0.9）
├── LICENSE                              # MIT 授權條款
├── .gitignore                           # 排除 config.yaml、backups/、icons/、audit/、虛擬環境、建置產物與日誌
└── README.md                            # 本說明文件
```

---

## 安裝與配對指南

### 第一步：安裝並啟動電腦端 `pc-agent`（Windows）

#### 環境需求
- Windows 10 / 11
- **Python 3.12（建議）**，相容 **Python 3.11+**

#### 1. 建立虛擬環境並安裝套件

在 PowerShell 進入專案的 `pc-agent/` 目錄：

```powershell
cd pc-agent
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -r requirements.txt
```

#### 2. 啟動服務（首次啟動會自動產生設定檔與隨機 Token）

```powershell
python agent.py
```

- 若 `pc-agent/config.yaml` 尚未存在，程式會自動以 `config.example.yaml` 建立 `config.yaml`，並於 `server.token` 生成一組**高強度隨機配對 token**。
- 啟動後終端機會印出偵測到的本機**區網 IPv4**（服務綁定 `0.0.0.0`）、**Port（預設 `8765`）**與**配對 token**，供手機端直接輸入配對。
- 動作支援清單：
  - **`launch`**：啟動執行檔（`.exe`／`.bat`／`.cmd`）與 Windows 捷徑（`.lnk`／`.url`），可附帶命令列參數（`string[]`，以 `shell=False` 安全執行），亦會自動清理貼上路徑時帶入的前後雙引號。
  - **`url`**：開啟網頁（`http://`、`https://`）或本機應用程式安全協定網址（例如 `steam://rungameid/...`、`discord://...` 等，同時封鎖 `javascript:`、`file:`、`data:` 等危險協定）。
  - **`folder`**：以檔案總管開啟指定的本機資料夾。
- 系統監測與選配 GPU 支援：
  - 透過 `psutil`（已列於 `pc-agent/requirements.txt`）每秒採集整體 CPU、記憶體、網路上傳／下載速率與系統運行時間，僅在有已驗證手機連線時推播。
  - 若電腦裝有 NVIDIA 顯卡且系統 `PATH` 可執行 `nvidia-smi`，會自動附帶 GPU 名稱、使用率、VRAM 用量與 GPU 溫度；若無 NVIDIA 顯卡或 `nvidia-smi` 不存在，會靜默省略 GPU 欄位且不報錯。
  - 本機 AI Session 狀態（`ai_sessions`）採純唯讀／程序與狀態偵測模式每 5 秒推播，僅傳送去敏後的代理名稱、簡短工作區名稱（basename）、狀態與最後活動時間，絕不讀取或傳輸提示詞、對話內容、API 金鑰或完整本機路徑；v0.5 起保留 Codex 唯讀狀態。
- Antigravity 額度顯示（`agy_usage`，v0.5）：
  - 若電腦已安裝 Antigravity CLI（`agy`），`pc-agent` 會於背景執行緒以 `shell=False`、10 秒逾時呼叫 `agy usage --json` 取得 Claude 與 Gemini 額度，不阻塞每秒 `metrics` 推播。
  - 結果快取 3 分鐘；呼叫失敗時保留上次成功資料並附上最後更新時間；手機端可手動重整（30 秒冷卻）。
  - 未安裝 `agy` 時僅顯示無法取得狀態，不影響其他功能。
- AI 權限請求批核（v0.8 / v0.8.1 / v0.9 階段 B 方案 B2，受控條件式遠端 Allow）：
  - 首次啟動若設定檔尚未包含 `approvals.relay_token`，`pc-agent` 會自動產生隨機本機中繼憑證並寫入本機 `config.yaml`（絕不印出於日誌或回傳至區網）；`approvals.allow_enabled` 預設為 `true`（可隨時設為 `false` 一鍵切回 Deny-only）。
  - 提供雙層驗證之 localhost 中繼 API（`/api/approvals*`，強制 `loopback`＋`approvals.relay_token`）、128-bit 隨機 `approval_ref`、單次決定防重、雙端規範化 `content_sha256` 驗簽、前後端雙重 `content_complete` fail-closed 判定（空白／2,000 字元上限／`\u2026` 省略號＋`file_edit` Unified Diff `@@` hunk 行數核對）、60 秒逾時自動失效退回電腦端與斷線 fail-closed；所有事件逐筆寫入本機 `pc-agent/audit/approvals.jsonl`（橋接狀態存於 `pc-agent/audit/relay_bridge_state.json`，整個 `pc-agent/audit/` 已列入 `.gitignore`）。
  - `python agent.py` 預設啟用純 Python 唯讀背景觀察者 `orca_watcher.py`（僅在 `connected_clients > 0` 時每 1 秒輪詢 `orca orchestration inbox --full --json`，只讀不寫、啟動基準線防重播歷史、異常退避 2s→30s）；Coordinator 透過 `relay_bridge.py`（`forward`／`wait`／`resolve`）與 `source_approval_id` 跨路徑去重，手機送出 Deny／Allow 後以真實身分執行 `orca orchestration deny`／`approve`（兩階段 `deny_requested`／`allow_requested`＋60 秒執行緩衝＋CAS `/resolved` `409` 防覆寫與 `allowed` 來源不變式，失敗誠實轉 `delivery_failed`）。
  - **啟用遠端 Allow 須知**：須由使用者於 Orca 手動開啟全域設定「允許協調者核准工作者權限」（預設關閉，對所有支援 coordinator 生效）；coordinator 僅能在收到 `desk-console` 手機明確 Allow 決定、且 `content_complete == true` 並有對應 `approvals.jsonl` 稽核紀錄時執行 `orca orchestration approve`，絕不自行放行、絕不偽造 `--from`。
- 需要新增或調整按鈕時，直接開啟本機網頁編輯器 **`http://localhost:8765/admin`** 即可圖形化編輯並即時同步手機，不需手動改 YAML 或重啟服務。

> 注意：`pc-agent/config.yaml`（含 `server.token` 與 `approvals.relay_token`）、自動產生的 `pc-agent/backups/` 備份目錄、`pc-agent/icons/` 自訂圖片目錄與 `pc-agent/audit/` 稽核日誌目錄皆已列入 `.gitignore`，請勿手動強制提交到 Git。

> 執行測試：於 `pc-agent/` 虛擬環境啟用狀態下執行 `python -m pytest`。

#### 3. 設定 Windows 防火牆（僅允許私人網路）

首次在區網內讓手機連線時，需允許 Windows 防火牆放行 **私人網路（Private）** 的 TCP Port `8765` 連入：

- 啟動 `agent.py` 時，若 Windows 跳出防火牆提示，請僅勾選**「私人網路」**並允許存取；或
- 以系統管理員身分在 PowerShell 執行：

```powershell
New-NetFirewallRule -DisplayName "desk-console pc-agent (LAN)" -Direction Inbound -Protocol TCP -LocalPort 8765 -Profile Private -Action Allow
```

#### 4. 路由器 DHCP 保留（建議）

建議在 Wi-Fi 路由器管理介面中，為這台 Windows 電腦設定 **DHCP 靜態保留（IP Reservation）**，避免電腦重開機後區網 IP 變動而導致手機無法自動重連。

---

### 第二步：使用電腦端網頁編輯器

在 `pc-agent` 運行狀態下，於**同一台 Windows 電腦**的瀏覽器開啟：

```text
http://localhost:8765/admin
```

#### 主要功能
- **所見即所得 4×3 預覽與拖曳排序**：左側即時模擬手機橫放的深色玻璃擬態（`dark_glass`）4×3 面板，支援滑鼠拖曳調整按鈕順序、點選既有格子編輯／刪除，或點選空格新增按鈕。
- **深色玻璃擬態主題強調色**：上方主題列可調整主題風格（預設 `dark_glass`）與強調色（含精選色票與自訂 `#RRGGBB` 色碼），即時反映於預覽與手機畫面。
- **完整按鈕屬性編輯**：可設定唯一按鈕 ID、顯示名稱、內建常用 Emoji 快速選擇器、按鈕底色、動作類型（`launch`／`url`／`folder`）以及 `launch` 專屬的命令列參數（每行一個參數，安全以 `string[]` 傳遞）。
- **本機檔案／資料夾瀏覽器**：當動作類型為 `launch` 或 `folder` 時，點擊「瀏覽本機…」即可直接瀏覽本機磁碟與目錄挑選 `.exe`、`.lnk`、`.url` 或目標資料夾，同時保留手動貼上路徑與 `steam://` 等協定網址輸入框。
- **按鈕資料夾／群組（v0.6）**：可新增資料夾類型的頂層按鈕；在預覽中點入資料夾即可編輯其 4×3 子格（最多 11 顆子按鈕，右下角固定為「上一頁」），並支援拖曳排序與即時同步。資料夾深度限一層，子按鈕同樣只透過白名單 `action_id` 執行；舊版不含資料夾的 `config.yaml` 可直接沿用。
- **自定義按鈕 icon 圖片（v0.7）**：在按鈕表單上傳 PNG／JPG／WebP 圖片（≤ 512 KB、≤ 1024×1024 像素）。`pc-agent` 以純標準函式庫檢查檔頭（magic bytes）與尺寸，並以系統產生的隨機檔名存放於本機 `pc-agent/icons/`（已列入 `.gitignore`）。手機端以 Bearer token 驗證下載並快取圖片，載入失敗自動 fallback 回 Emoji；刪除或替換按鈕圖片後，不再被引用的圖檔會在儲存時自動清理。
- **自動備份與即時推播同步**：點擊「儲存並同步手機」（或按 `Ctrl+S`）後，`pc-agent` 會驗證設定、將舊版 `config.yaml` 自動備份至 `pc-agent/backups/`、採原子寫入更新設定檔（完整保留既有 `server.token`），並透過 WebSocket 即時推播 `buttons_updated` 給所有已連線手機，手機畫面免斷線重連即原地更新。

#### 本機管理安全說明
- `/admin` 頁面以及 `/api/buttons`、`/api/browse`、`/api/icons` 管理 API **強制僅允許 `localhost`（`127.0.0.1`／`::1`）連入**；任何來自區網其他裝置的請求皆會直接回傳 HTTP `403 Forbidden`。
- 批核中繼端點 `/api/approvals`、`/api/approvals/{approval_ref}` 與 `/api/approvals/{approval_ref}/resolved` 強制採**雙層驗證**：除了限定 `localhost`（非 loopback 一律 `403`）外，還須於 `X-Relay-Token` 或 `Authorization: Bearer` 帶入與 `approvals.relay_token` 相符之憑證（常數時間比對，缺少或錯誤一律 `401`）。
- 按鈕圖片讀取端點 `/icons/<檔名>` 對區網裝置要求 `Authorization: Bearer <token>`（常數時間比對），未授權回傳 HTTP `401`；檔名僅接受系統產生的格式，拒絕任何路徑分隔符或 `..`。
- 管理與中繼 API 永遠不會回傳或覆寫 `server.token` 與 `approvals.relay_token`。

---

### 第三步：建置並安裝手機端 Flutter App（`app/`）

#### 環境需求
- **Flutter SDK** 與 **Android SDK**（請先執行 `flutter doctor` 確認 Android 工具鏈與授權條款均正常）
- 一台與電腦連上**同一個 Wi-Fi 區網**的 Android 手機（開啟「開發人員選項」與「USB 偵錯」）

> **已內建 Android 骨架與原生橋接**：`app/android/` 已包含完整 Android 專案骨架與 `MainActivity.kt`（實作 `desk_console/device_control` MethodChannel，提供橫放感測器鎖定、全螢幕沉浸模式、前景常亮 `FLAG_KEEP_SCREEN_ON`、電池電量查詢 `getBatteryStatus` 與夜間調暗 `setNightDim`），無需重新執行 `flutter create` 即可直接建置或執行。若您日後想以自訂 `--org` 重新產生 Android 骨架，可參考 [app/android_reference/README.md](app/android_reference/README.md)。

#### 1. 安裝套件、靜態檢查、測試與建置／執行

於 `app/` 目錄執行：

```powershell
cd app
flutter pub get
flutter analyze
flutter test
```

- **直接透過 USB 執行至手機**：

```powershell
flutter run
```

- **或打包安裝用 Debug APK**：

```powershell
flutter build apk --debug
```

產出的 APK 位於 `app/build/app/outputs/flutter-apk/app-debug.apk`（已在 `.gitignore` 中排除，不會被提交）。

#### 2. 手機配對與自動重連

1. 開啟 App 後進入設定頁（長按畫面或點選右上角設定圖示）。
2. 依序填入 `pc-agent` 終端機顯示的：
   - **電腦區網 IP**（例如 `192.168.1.100`）
   - **Port**（預設 `8765`）
   - **配對 Token**
3. 點選儲存後 App 即會自動連線：
   - **設定保存**：IP／Port 透過 `shared_preferences` 保存，Token 透過 `flutter_secure_storage` 加密保存，重開 App 無須重複填寫。
   - **斷線自動重連**：電腦重啟或 Wi-Fi 暫時中斷時，App 會自動以指數退避（最長間隔 30 秒）重試連線，恢復連線後自動同步最新按鈕與主題。
4. 狀態列顯示為「已連線」後，畫面支援三頁 `PageView` 左右滑動與底部指示點切換：
   - **第 1 頁（快速啟動）**：深色玻璃擬態（零 `BackdropFilter`）4×3 按鈕格；點按按鈕即時收到執行回饋並具備 1 秒防誤觸保護；點按資料夾按鈕進入子格，右下角「上一頁」返回；設有自訂圖片的按鈕顯示圖片，載入失敗自動改顯示 Emoji。
   - **第 2 頁（數據監測）**：每秒更新 CPU／記憶體／網路速率／系統運行時間與 60 秒 sparkline 走勢圖，偵測到 NVIDIA 顯卡時自動顯示 GPU 與溫度卡片，並於下方顯示 Antigravity 額度卡片（Claude 與 Gemini 額度，支援 30 秒冷卻手動重整）與本機唯讀 Codex AI Session 狀態小卡。
   - **第 3 頁（時鐘與狀態）**：大型數位時鐘、日期、電腦連線狀態，以及手機即時電量與充電狀態；夜間調暗模式可於設定頁手動切換並自動持久化。
   - **全螢幕 AI 權限批核通知覆蓋層（v0.9 階段 B 方案 B2）**：當受監管的 Orca orchestration worker 觸發權限請求時，手機會即時彈出高對比顯眼化遮罩（暫停夜間調暗、外框青藍／琥珀／紅呼吸燈、放大標題與 `COMMAND`／`FILE EDIT`／佇列徽章、倒數 15s／10s 變色警示），支援雙向捲動檢視完整請求內容、單擊急煞拒絕（Deny）與受控條件式允許（Allow）。手機端同步重算 `content_sha256` 驗簽並獨立複驗 `content_complete`：僅當請求具 `allow` 資格且內容完整時開放 Allow，內容可捲動時須**捲動至底端**解鎖並**長按 1.5 秒**才送出（提前放開取消）；支援結果與逾時自動關閉（`allowed`／`denied` 1.5s、`already_resolved` 0.6s、失敗類 2.0s、`expired` 3.0s）、一次性 `approval_displayed` 顯示起算 TTL 與 `welcome.pending_approval_refs` 重連對帳；驗簽失敗、斷線、`≤ 3s` 倒數或逾時立即鎖死按鈕並中止長按，fail-closed 退回電腦端處理。

#### 3. Funtouch OS（與其他 Android 系統）電池白名單提醒

若使用 **vivo Y27 5G（Funtouch OS）** 或其他背景電源控管較嚴格的 Android 裝置長時間放桌邊常駐顯示，請務必於系統設定完成以下項目，避免系統在背景將 App 回收：

- 將本 App 加入**電池最佳化白名單**（設定 → 電池 → 背景耗電管理 → 允許高背景耗電／不限制）。
- 在系統管理中允許本 App **自啟動**與**背景執行**。
- **供電建議**：若長期置於桌邊作為常亮面板，建議搭配定時插座讓電量維持在約 40%–80% 區間，避免長期 100% 滿電插著加速電池老化；若發現電池膨脹請立即停用。

---

## 測試與驗證基線

目前 v0.9 版本的驗證基線如下（提交前皆須全數通過）：

| 項目 | 指令 | 基線結果 |
|---|---|---|
| 電腦端單元與整合測試 | `python -m pytest`（於 `pc-agent/` 虛擬環境中執行） | **77 passed** |
| 網頁編輯器語法檢查 | `node --check admin/app.js` | **0 errors**（無錯誤） |
| Flutter 靜態分析 | `flutter analyze`（於 `app/`） | **No issues found**（0 issues） |
| Flutter 單元與 Widget 測試 | `flutter test`（於 `app/`） | **124 passed** |

---

## 通訊協定

完整的 WebSocket + JSON 與本機管理／批核中繼 API 協定規格（Protocol v0.9，包含 `hello`、`welcome`（含 `pending_approval_refs`）、`buttons_updated`、`theme`、`action`、`action_result`、`ping`／`pong`、`metrics`、`ai_sessions`、`agy_usage`、`refresh_agy_usage`、`agy_usage_refresh_result`、`approval_request`、`approval_displayed`、`approval_decision`、`approval_result`、`approval_resolved`、雙重 `content_complete` 判定與方案 B2 Allow 狀態機、資料夾按鈕與 `icon_image` 欄位、錯誤碼、`/api/buttons`、`/api/browse`、`/api/icons`、`/api/approvals*` 與 `/icons/<檔名>`）請參閱 [shared/protocol.md](shared/protocol.md)。歡迎社群依此協定開發其他平台的客戶端或電腦端代理程式。

---

## 安全提醒

- **僅限區網（LAN）使用**：本服務使用未加密的 `ws://` WebSocket，設計上僅供受信任的家庭／辦公室區網使用。
- **管理與中繼 API 僅允許 `localhost`**：`/admin` 與 `/api/*` 強制只接受本機回環連線，不開放區網遠端管理；`/api/approvals*` 更額外要求 `approvals.relay_token` 驗證。
- **嚴禁設定路由器 Port Forwarding**：絕對不要將 Port `8765` 轉發或暴露到公開網際網路。
- **不要提交 `config.yaml`、token、稽核日誌或個人圖片**：切勿將含配對／中繼 token 或個人本機路徑的 `pc-agent/config.yaml`、`pc-agent/backups/` 備份檔、`pc-agent/icons/` 上傳圖片或 `pc-agent/audit/` 稽核日誌（含 `approvals.jsonl` 與 `relay_bridge_state.json`）提交至任何 Git repository。
- **白名單與 Fail-Closed 安全邊界**：快速啟動手機端只能傳送 `action_id`，無法要求電腦執行任意指令或開啟未授權路徑；AI 批核階段 B（方案 B2）僅對完整且符合條件之 `command`／`file_edit` 開放需「捲到底＋長按 1.5s」的受控 Allow（可透過 `approvals.allow_enabled: false` 一鍵切回 Deny-only），任何截斷、hunk 不符、斷線、逾時、驗簽失敗或異常一律 fail-closed 退回電腦端，絕不自動放行。
- **Orca 全域核准開關與身分約束**：遠端 Allow 需使用者手動於 Orca 開啟全域「允許協調者核准工作者權限」設定（對所有支援 coordinator 生效）；coordinator 嚴禁在無手機明確 Allow 決定、無 `content_complete == true` 或無對應 `approvals.jsonl` 稽核紀錄時執行 `orca orchestration approve`，且絕不偽造 `--from`。
- **遠端需求建議走 Tailscale**：若日後需要從外部網路連線操作，請透過 **Tailscale** 等私人加密 VPN 網路連回區網電腦，不需修改本協定或開放公網連接埠。

---

## 授權條款

本專案以 [MIT License](LICENSE) 釋出。
