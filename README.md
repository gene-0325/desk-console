# desk-console

把閒置智慧型手機或平板固定放在桌邊，變身成一台專屬的 **Windows 桌面控制台**：點按按鈕即可快速啟動電腦上的程式、捷徑、網頁或資料夾，並可透過電腦端本機網頁編輯器拖曳編排按鈕、即時同步至手機畫面，同時預留即時系統數據監測與時鐘面板。

本專案採 **MIT 授權**開源，手機端使用 **Flutter** 開發（目前優先驗證 Android，保留日後擴充至 iOS／平板／桌面端的彈性），搭配 Windows 端 **Python（FastAPI）** 輕量服務與零建置原生 HTML/CSS/JS 網頁編輯器（`admin/`），透過純區網 WebSocket 即時通訊。

> **開發驗證機範例**：本專案以台灣版 **vivo Y27 5G**（Android 13 / Funtouch OS 13、6.64 吋 LCD）作為開發與實機驗證機範例，但任何支援 Android 的舊手機或平板皆可使用。

---

## 整體架構

```text
┌───────────────────────────┐   Wi-Fi 區網 / WebSocket    ┌───────────────────────────┐
│   手機端 App (Flutter)     │ ◄─────────────────────────► │  Windows 電腦端服務        │
│   - 橫放、全螢幕、前景常亮  │   ws://<host>:8765/ws       │  (pc-agent / FastAPI)     │
│   - 深色玻璃擬態 4×3 按鈕格│   JSON 文字訊息 + Token 驗證 │  - 讀取 config.yaml 白名單 │
│   - 即時接收 buttons_updated│                             │  - 執行 launch/url/folder │
│   - 僅傳送 action_id       │                             │  - 僅限本機 /admin 編輯器  │
└───────────────────────────┘                             └─────────────▲─────────────┘
                                                                        │ localhost only
                                                                        │ http://localhost:8765/admin
                                                          ┌─────────────┴─────────────┐
                                                          │  電腦端網頁編輯器 (admin/) │
                                                          │  - 4×3 所見即所得拖曳排序  │
                                                          │  - 本機檔案瀏覽與即時同步  │
                                                          └───────────────────────────┘
```

**核心設計原則**：手機端只負責顯示與觸控，永遠不傳送檔案路徑、網址或系統指令；所有可執行動作皆集中定義於電腦端 `pc-agent/config.yaml` 白名單，透過本機網頁編輯器修改按鈕後可即時同步至手機，不需重新編譯 App。

---

## 目前里程碑狀態

| 里程碑 | 內容 | 狀態 |
|---|---|---|
| **M0 骨架** | `pc-agent` 區網 WebSocket 服務、首次啟動自動產生 `config.yaml` 與隨機 token、常數時間 token 驗證；手機端設定頁、設定保存與指數退避自動重連（上限 30 秒） | **已完成** |
| **M1 快速啟動** | 伺服器下發按鈕清單、4×3 按鈕格、支援 `launch`（`.exe`／`.lnk`／`.url` 捷徑）／`url`（`http(s)://` 與 `steam://` 等安全協定）／`folder` 白名單動作、即時執行回饋與 1 秒防誤觸 | **已完成** |
| **M1.5 網頁編輯器、即時同步與深色玻璃擬態美化** | 僅限本機的 `admin/` 網頁編輯器（4×3 拖曳排序、新增／編輯／刪除按鈕、Emoji 選擇器、本機檔案／資料夾瀏覽、自動備份與原子寫入）、`buttons_updated` 即時推播同步、手機端深色玻璃擬態（`dark_glass`）介面與主題強調色下發；協定升級至 v0.3 | **已完成（網頁編輯器與即時同步）** |
| **M2 數據監測** | `psutil` 每秒推送 CPU／記憶體／網路速率／運行時間、監測頁與 60 秒迷你走勢圖（`metrics` 協定已於 `shared/protocol.md` 預留） | 規劃中 |
| **M3 體驗打磨** | 三頁左右滑動（快速啟動／數據監測／時鐘狀態頁）、夜間調暗模式 | 規劃中 |
| **Phase 2** | Tauri 桌面殼（`desktop/`）、手機與電腦開機自啟、QR Code 配對、天氣、媒體／音量控制、GPU／溫度監測 | 規劃中 |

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
│   ├── lib/                             # Flutter UI、WebSocket 客戶端與設定保存
│   ├── test/                            # Flutter 單元與 Widget 測試
│   └── pubspec.yaml                     # Dart / Flutter 套件設定
├── pc-agent/                            # Windows Python 電腦端服務
│   ├── agent.py                         # 主程式（FastAPI + WebSocket + localhost 管理 API）
│   ├── actions.py                       # 白名單動作執行器（.exe/.lnk/.url、安全協定網址、資料夾）
│   ├── config.example.yaml              # 設定檔範本（安全可提交，使用通用佔位設定）
│   ├── requirements.txt                 # Python 相依套件
│   └── test_agent.py                    # 單元、WebSocket 與管理 API 安全測試
├── shared/
│   └── protocol.md                      # WebSocket + JSON 與管理 API 協定規格（v0.3）
├── LICENSE                              # MIT 授權條款
├── .gitignore                           # 排除 config.yaml、pc-agent/backups/、虛擬環境與建置產物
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
- 需要新增或調整按鈕時，直接開啟本機網頁編輯器 **`http://localhost:8765/admin`** 即可圖形化編輯並即時同步手機，不需手動改 YAML 或重啟服務。

> 注意：`pc-agent/config.yaml` 與自動產生的 `pc-agent/backups/` 備份目錄皆已列入 `.gitignore`，請勿手動強制提交到 Git。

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
- **自動備份與即時推播同步**：點擊「儲存並同步手機」（或按 `Ctrl+S`）後，`pc-agent` 會驗證設定、將舊版 `config.yaml` 自動備份至 `pc-agent/backups/`、採原子寫入更新設定檔（完整保留既有 `server.token`），並透過 WebSocket 即時推播 `buttons_updated` 給所有已連線手機，手機畫面免斷線重連即原地更新。

#### 本機管理安全說明
- `/admin` 頁面以及 `/api/buttons`、`/api/browse` 管理 API **強制僅允許 `localhost`（`127.0.0.1`／`::1`）連入**；任何來自區網其他裝置的請求皆會直接回傳 HTTP `403 Forbidden`。
- 管理 API 永遠不會回傳或覆寫 `server.token`。

---

### 第三步：建置並安裝手機端 Flutter App（`app/`）

#### 環境需求
- **Flutter SDK** 與 **Android SDK**（請先執行 `flutter doctor` 確認 Android 工具鏈與授權條款均正常）
- 一台與電腦連上**同一個 Wi-Fi 區網**的 Android 手機（開啟「開發人員選項」與「USB 偵錯」）

> **已內建 Android 骨架與原生橋接**：`app/android/` 已包含完整 Android 專案骨架與 `MainActivity.kt`（實作 `desk_console/device_control` MethodChannel，提供橫放感測器鎖定、全螢幕沉浸模式與前景常亮 `FLAG_KEEP_SCREEN_ON`），無需重新執行 `flutter create` 即可直接建置或執行。若您日後想以自訂 `--org` 重新產生 Android 骨架，可參考 [app/android_reference/README.md](app/android_reference/README.md)。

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
4. 狀態列顯示為「已連線」後，畫面會載入電腦端設定的深色玻璃擬態 4×3 快速啟動按鈕；點按按鈕即可即時收到執行結果回饋，並具備 1 秒防誤觸保護。

#### 3. Funtouch OS（與其他 Android 系統）電池白名單提醒

若使用 **vivo Y27 5G（Funtouch OS）** 或其他背景電源控管較嚴格的 Android 裝置長時間放桌邊常駐顯示，請務必於系統設定完成以下項目，避免系統在背景將 App 回收：

- 將本 App 加入**電池最佳化白名單**（設定 → 電池 → 背景耗電管理 → 允許高背景耗電／不限制）。
- 在系統管理中允許本 App **自啟動**與**背景執行**。
- **供電建議**：若長期置於桌邊作為常亮面板，建議搭配定時插座讓電量維持在約 40%–80% 區間，避免長期 100% 滿電插著加速電池老化；若發現電池膨脹請立即停用。

---

## 通訊協定

完整的 WebSocket + JSON 與本機管理 API 協定規格（Protocol v0.3，包含 `hello`、`welcome`、`buttons_updated`、`theme`、`action`、`action_result`、`ping`／`pong`、錯誤碼、`/api/buttons`、`/api/browse` 與 M2 預留的 `metrics`）請參閱 [shared/protocol.md](shared/protocol.md)。歡迎社群依此協定開發其他平台的客戶端或電腦端代理程式。

---

## 安全提醒

- **僅限區網（LAN）使用**：本服務使用未加密的 `ws://` WebSocket，設計上僅供受信任的家庭／辦公室區網使用。
- **管理介面與 API 僅允許 `localhost`**：`/admin` 與 `/api/*` 強制只接受本機回環連線，不開放區網遠端管理。
- **嚴禁設定路由器 Port Forwarding**：絕對不要將 Port `8765` 轉發或暴露到公開網際網路。
- **不要提交 `config.yaml` 或 token**：切勿將含配對 token 或個人本機路徑的 `pc-agent/config.yaml` 或 `pc-agent/backups/` 備份檔提交至任何 Git repository。
- **白名單安全邊界**：手機端只能傳送 `action_id`，無法要求電腦執行任意指令或開啟未授權路徑。
- **遠端需求建議走 Tailscale**：若日後需要從外部網路連線操作，請透過 **Tailscale** 等私人加密 VPN 網路連回區網電腦，不需修改本協定或開放公網連接埠。

---

## 授權條款

本專案以 [MIT License](LICENSE) 釋出。
