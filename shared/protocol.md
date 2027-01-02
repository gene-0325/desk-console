# desk-console 通訊協定規格（Protocol v0.9）

> 狀態：正式實作規範（對應 M0＋M1＋M1.5＋M2＋M3＋Antigravity 額度顯示＋按鈕資料夾＋自定義按鈕 icon 圖片＋包 4 階段 A/B 通知、單鍵拒絕與受控條件式遠端允許，向下相容 v0.2–v0.8）
> 適用對象：`pc-agent/`（Windows Python 服務）、`app/`（Flutter 手機端）、`admin/`（電腦端編輯器介面）與社群第三方相容實作

本文件定義 `desk-console` 手機端（Client）與電腦端服務（Server / `pc-agent`）之間的區網 WebSocket 通訊協定，以及 M1.5 新增之**僅限本機（localhost-only）**管理 HTTP API。核心原則為**「手機只負責顯示與觸控，電腦端負責執行白名單動作與讀取系統數據」**——手機端永遠不傳送可執行檔路徑、系統指令、命令列參數或網址。

---

## 1. 傳輸層（Transport）

| 項目 | 規格 |
|---|---|
| 協定 | WebSocket（純區網 `ws://`，不對外暴露） |
| 端點 URL | `ws://<host>:<port>/ws` |
| 預設 Port | `8765`（可於 `pc-agent/config.yaml` 調整） |
| 訊息格式 | UTF-8 編碼的 JSON 文字訊框（Text Frame）；不使用 Binary Frame |
| 共同必填欄位 | 所有訊息皆須包含 `"type"`（string） |
| 請求對應欄位 | 請求／回覆成對訊息（如 `action`／`action_result`）皆須包含 `"request_id"`（string，建議使用 UUID v4） |

### 向前與向下相容原則

- **v0.9 向下相容 v0.2–v0.8**：
  - `hello.protocol_version` 為 `"0.2"`–`"0.8"` 或省略時，Server 仍允許連線並正常運作。
  - `config.yaml` 中舊格式按鈕省略 `kind`、`children` 或 `icon_image` 時，Server 一律視為一般動作按鈕（`kind: "action"`、使用 `icon` emoji），既有設定不需修改即可照常運作。
  - `welcome.theme` 與 `buttons_updated.theme` 為選配欄位；若未提供，Client 套用內建預設主題（`style: "dark_glass"`, `accent: "#38BDF8"`）。
  - 舊版 Client 若未實作 `buttons_updated`、`metrics`、`ai_sessions`、`agy_usage`、`kind: "folder"` 或 `icon_image`，應依向前相容原則安全忽略，不可中斷連線。
- 接收端遇到未定義的額外欄位時應忽略，不可因此崩潰。
- Client 若收到尚未實作的訊息 `type`，應安全忽略而不中斷連線。

---

## 2. 連線流程總覽

```
Client (Flutter App)                      Server (pc-agent)                 Admin Editor (localhost)
        │                                         │                                    │
        ├────────── WebSocket Connect ───────────►│ (啟動 10 秒驗證逾時計時)              │
        │                                         │                                    │
        ├──── hello { token, app_version, ... } ─►│ (常數時間比對 token)                 │
        │                                         │                                    │
        │   [Token 錯誤或逾時]                     │                                    │
        │◄── Close (code: 4001, "Unauthorized") ──┤ (記錄警告，不印出 secret token)       │
        │                                         │                                    │
        │   [Token 正確]                           │                                    │
        │◄── welcome { ok, buttons, theme } ──────┤ (僅下發顯示中繼資料與主題)            │
        │                                         │                                    │
        ├──── action { request_id, action_id } ──►│ (查 config.yaml 白名單)              │
        │◄── action_result { request_id, ok, ... }┤                                    │
        │                                         │                                    │
        │                                         │◄── PUT /api/buttons (localhost) ───┤
        │                                         │    (驗證 → 備份 → 原子寫檔)          │
        │◄── buttons_updated { buttons, theme } ──┤─── 200 OK { notified_clients } ───►│
        │    (不重連即時重繪 4×3 與主題)           │                                    │
        │                                         │                                    │
        │◄── metrics { cpu, memory, net, gpu? } ──┤ (每秒推送；僅在有連線客戶端時)       │
        │◄── ai_sessions { sessions, note? } ─────┤ (每 5 秒推送；保留 Codex 唯讀偵測)   │
        │◄── agy_usage { ok, fetched_at, groups } ┤ (3 分鐘快取推送；失敗保留上次資料)   │
        │                                         │                                    │
        ├──── refresh_agy_usage { request_id } ──►│ (略過快取；30 秒冷卻限制)            │
        │◄── agy_usage_refresh_result { ok, ... } ┤ (+ 廣播最新 agy_usage)             │
        │                                         │                                    │
        ├──── ping { timestamp } (每 15 秒) ──────►│                                    │
        │◄─── pong { timestamp } ─────────────────┤ (逾時 10 秒 → 斷線並指數退避重連)      │
```

---

## 3. 共用資料結構：主題設定（`theme` — v0.3 新增）

M1.5 導入手機端介面美化與電腦端即時同步主題設定，`welcome`、`buttons_updated` 及管理 API 皆使用相同的 `theme` 物件格式：

```json
{
  "style": "dark_glass",
  "accent": "#38BDF8"
}
```

| 欄位 | 型別 | 必填 | 預設值 | 說明 |
|---|---|---|---|---|
| `style` | string | 否 | `"dark_glass"` | 主題風格代號。目前正式支援 `"dark_glass"`（深色玻璃擬態）；欄位保持字串以向前相容未來新增風格。Client 遇到不認識的 `style` 時應安全降級為 `"dark_glass"`。 |
| `accent` | string | 否 | `"#38BDF8"` | 十六進位強調色碼（`#RRGGBB`），用於按鈕發光邊框、焦點與強調元素。 |

---

## 4. 驗證與握手（Authentication & Handshake）

### 4.1 驗證逾時

WebSocket 連線建立後，Server 必須啟動 **10 秒驗證逾時（Auth Timeout）**。若 Client 未在 10 秒內送出有效的 `hello` 訊息，或在驗證通過前送出其他類型的訊息，Server 必須立即關閉連線（Close Code `4001`，Reason `"Unauthorized"`），且不執行任何動作。

### 4.2 `hello`（Client → Server）

Client 在連線建立後應**立即**發送 `hello` 進行身分驗證：

```json
{
  "type": "hello",
  "token": "<pairing-token>",
  "app_version": "0.7.0",
  "protocol_version": "0.7"
}
```

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `type` | string | 是 | 固定為 `"hello"` |
| `token` | string | 是 | 與電腦端 `config.yaml` 中 `server.token` 相符的配對 token |
| `app_version` | string | 是 | Client App 版本字串（例如 `"0.7.0"`） |
| `protocol_version` | string | 否（接收端預設 `"0.2"`） | Client 支援的協定版本，v0.7 實作建議明確填寫 `"0.7"`（Server 仍相容 `"0.2"`–`"0.6"`） |

### 4.3 Token 驗證規則

- Server **必須使用常數時間比對（Constant-time comparison）** 驗證 `token`（例如 Python 標準函式庫 `hmac.compare_digest`），避免時序攻擊。
- **Token 無效時**：
  - Server 記錄警告日誌（**嚴禁**在日誌中印出設定檔中的真實 secret token 或敏感憑證）。
  - Server **立即關閉 WebSocket 連線**，Close Code 為 **`4001`**，Reason 為 **`"Unauthorized"`**。
  - **不發送 `welcome`**，且絕不執行任何後續動作。
- **Token 有效時**：
  - Server 將此連線標記為已驗證並加入即時推播連線集合，隨即發送 `welcome` 訊息。

### 4.4 `welcome`（Server → Client）

驗證通過後，Server 回覆 `welcome`，下發按鈕顯示清單與選配主題設定：

```json
{
  "type": "welcome",
  "ok": true,
  "server_version": "0.6.0",
  "protocol_version": "0.6",
  "buttons": [
    {
      "id": "browser",
      "kind": "action",
      "label": "瀏覽器",
      "icon": "🌐",
      "color": "#2563EB"
    },
    {
      "id": "folder_work",
      "kind": "folder",
      "label": "工作工具",
      "icon": "📁",
      "color": "#0F766E",
      "children": [
        {
          "id": "editor",
          "kind": "action",
          "label": "VS Code",
          "icon": "💻",
          "color": "#007ACC"
        }
      ]
    }
  ],
  "theme": {
    "style": "dark_glass",
    "accent": "#38BDF8"
  }
}
```

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `type` | string | 是 | 固定為 `"welcome"` |
| `ok` | boolean | 是 | 固定為 `true` |
| `server_version` | string | 是 | Server 版本字串（例如 `"0.7.0"`） |
| `protocol_version` | string | 是 | Server 使用的協定版本（`"0.7"`） |
| `buttons` | array | 是 | 頂層按鈕與資料夾顯示清單；順序即為 App 顯示順序（可為空陣列 `[]`） |
| `theme` | object | 否 | 選配主題物件（見第 3 節）；省略時 Client 採用預設 `dark_glass` / `#38BDF8` |
| `pending_approval_refs` | string[] | 否（v0.8+ 固定提供） | 目前處於活動狀態（`pending` 或 `deny_requested`）的 `approval_ref` 清單，供手機斷線重連時即時對帳並鎖定已結案之殘留批核卡片（無活動批核時為 `[]`） |

#### `buttons[]` 顯示元素結構（WebSocket 專用，v0.7 支援按鈕資料夾與自訂圖片 icon）

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `id` | string | 是 | 唯一識別碼（所有頂層按鈕、資料夾與子按鈕全域不重複；一般動作按鈕與資料夾子按鈕之 `id` 對應 `action.action_id`） |
| `kind` | string | 否（預設 `"action"`） | 按鈕類型：`"action"`（一般白名單快速啟動按鈕）或 `"folder"`（按鈕資料夾，僅限頂層，深度限一層） |
| `label` | string | 是 | 顯示於按鈕或資料夾上的名稱 |
| `icon` | string | 是 | Emoji 或圖示代號字串（例如 `"🌐"`、`"📁"`）；亦作為自訂圖片缺失或載入失敗時的 fallback |
| `icon_image` | string \| null | 否 | v0.7 新增：由系統產生的自訂圖片檔名（嚴格符合 `^icon_[a-f0-9]{16}\.(png\|jpg\|webp)$`，不含任何路徑）；手機端透過 `GET http://<host>:<port>/icons/<icon_image>`（帶 `Authorization: Bearer <token>`）取得並快取，缺失或載入失敗自動 fallback 回 `icon` emoji。 |
| `color` | string | 是 | 十六進位底色碼（例如 `"#2563EB"`） |
| `children` | array | 僅 `kind: "folder"` | 資料夾內子按鈕顯示清單（最多 **11** 顆，對應 4×3 子格扣除右下角固定「上一頁」返回鍵）；子項目僅允許 `kind: "action"`（嚴禁巢狀資料夾），且僅含顯示中繼資料（`id`、`kind`、`label`、`icon`、選填 `icon_image`、`color`）。一般動作按鈕省略此欄位。 |

> **安全規定**：`welcome.buttons`、`buttons_updated.buttons` 與資料夾內 `children[]` **僅能包含顯示中繼資料**（`id`、`kind`、`label`、`icon`、選填安全檔名 `icon_image`、`color`，資料夾另含 `children`）。Server **絕對不可**將本機執行檔路徑、命令列參數（`args`）、資料夾路徑、目標 URL（`target`）或 `token` 透過 WebSocket 傳給 Client。資料夾僅為版面組織，不可被當作 `action_id` 執行。

---

## 5. 即時按鈕與主題同步：`buttons_updated`（Server → Client — v0.3 新增）

當使用者透過電腦端編輯器呼叫 `PUT /api/buttons` 並成功寫入 `config.yaml` 後，`pc-agent` 必須**立即**向所有已通過驗證的連線中 Client 廣播 `buttons_updated`：

```json
{
  "type": "buttons_updated",
  "buttons": [
    {
      "id": "browser",
      "label": "瀏覽器",
      "icon": "🌐",
      "color": "#2563EB"
    }
  ],
  "theme": {
    "style": "dark_glass",
    "accent": "#38BDF8"
  }
}
```

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `type` | string | 是 | 固定為 `"buttons_updated"` |
| `buttons` | array | 是 | 完整的新按鈕與資料夾顯示清單（結構與 `welcome.buttons` 相同，**僅含**顯示中繼資料，資料夾含 `children[]`） |
| `theme` | object | 否 | 更新後的主題設定（見第 3 節）；若省略則保留目前主題或預設主題 |

### Client 處理規範

- 收到 `buttons_updated` 後，Client 應在現有畫面上**原地更新** 4×3 按鈕格與主題樣式，**不可中斷 WebSocket 連線，也不可重載整頁造成明顯閃爍**。
- 若 Client 目前正瀏覽某個資料夾子格：
  - 若該資料夾 `id` 仍存在於最新 `buttons` 中，原地更新資料夾標題與子按鈕，維持在該資料夾內。
  - 若該資料夾已被刪除，安全返回頂層 4×3 畫面，不可崩潰。
- Server 在廣播時若遇到單一 Client 傳送失敗或已斷線，應安全移除該失效連線並繼續推送給其餘已驗證 Client，不得影響其他連線或儲存結果。

---

## 6. 快速啟動動作（Quick Launch Actions — M1）

### 6.1 `action`（Client → Server）

使用者在手機端點按按鈕後，Client 發送 `action` 請求：

```json
{
  "type": "action",
  "request_id": "550e8400-e29b-41d4-a716-446655440000",
  "action_id": "browser"
}
```

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `type` | string | 是 | 固定為 `"action"` |
| `request_id` | string | 是 | 單次請求唯一識別碼（建議 UUID v4），用於對應 `action_result` |
| `action_id` | string | 是 | 對應 `welcome.buttons[].id` 或最新 `buttons_updated.buttons[].id` 的白名單動作編號 |

> **實作建議（防誤觸）**：Client 端應針對同一顆按鈕實作至少 **1 秒防連點（debounce / cooldown）**，避免重複觸發。

### 6.2 `action_result`（Server → Client）

Server 處理完 `action` 後，必須回覆對應相同 `request_id` 的 `action_result`。

#### 成功範例

```json
{
  "type": "action_result",
  "request_id": "550e8400-e29b-41d4-a716-446655440000",
  "action_id": "browser",
  "ok": true,
  "message": "Launched 瀏覽器"
}
```

#### 失敗範例

```json
{
  "type": "action_result",
  "request_id": "550e8400-e29b-41d4-a716-446655440001",
  "action_id": "unknown",
  "ok": false,
  "error_code": "UNKNOWN_ACTION",
  "message": "Unknown action_id: unknown"
}
```

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `type` | string | 是 | 固定為 `"action_result"` |
| `request_id` | string | 是 | 原樣回傳對應 `action` 的 `request_id`（若原請求缺少則可為空字串） |
| `action_id` | string | 是 | 原樣回傳對應 `action` 的 `action_id`（若原請求缺少則可為空字串） |
| `ok` | boolean | 是 | `true` 表示執行成功；`false` 表示失敗 |
| `error_code` | string | 失敗時必填 | 標準錯誤碼（見下表）；成功時省略 |
| `message` | string | 是 | 供使用者檢視或除錯的簡短訊息（不可洩漏敏感本機完整路徑細節） |

### 6.3 標準錯誤碼（`error_code`）

| 錯誤碼 | 說明 |
|---|---|
| `UNKNOWN_ACTION` | `action_id` 不存在於 `config.yaml` 白名單中；Server 不執行任何動作 |
| `INVALID_MESSAGE` | JSON 無法解析、缺少必要欄位（如 `type`、`request_id`、`action_id`），或欄位型別錯誤 |
| `EXECUTION_FAILED` | 動作在白名單中且目標格式正確，但作業系統執行程序／開啟目標失敗（例如權限不足或程序啟動異常） |
| `INVALID_TARGET` | `config.yaml` 中設定的動作類型不支援，或目標路徑／網址不合法、不存在 |
| `UNAUTHORIZED` | 未完成 `hello` 驗證即嘗試傳送受保護請求，或驗證失敗 |

### 6.4 選配訊息：`error`（驗證後的一般格式錯誤）

已完成 `hello` 驗證後，若 Client 傳送無法解析的 JSON、非 JSON 物件或不支援的訊息 `type`，Server 可選配回覆一般錯誤訊息而不中斷連線：

```json
{
  "type": "error",
  "error_code": "INVALID_MESSAGE",
  "message": "Unsupported message type"
}
```

> Client 端依第 1 節向前相容原則，可記錄或安全忽略選配的 `error` 及其他未實作的訊息類型，不影響主連線運作。

### 6.5 白名單執行規則

- `pc-agent` **只允許**執行已定義於電腦端 `config.yaml` 的可執行動作 `action_id`（包含頂層 `kind: "action"` 按鈕，以及頂層 `kind: "folder"` 資料夾下 `children[]` 中的子按鈕）。
- 資料夾本身（`kind: "folder"`）僅用於手機與編輯器的版面分組，**不納入可執行白名單**；若收到以資料夾 `id` 發出的 `action` 請求，Server 必須拒絕並回傳 `ok: false` 與 `error_code: "UNKNOWN_ACTION"`。
- 白名單動作類型僅支援三種：
  - `launch`：啟動指定本機執行檔（`.exe` 採 `shell=False` 搭配預定義 `args` 執行；`.lnk`／`.url`／一般檔案走 `os.startfile()`）。
  - `url`：開啟設定檔中指定的合法 URL（包含 `http://`、`https://` 與既有支援之 `steam://` 等白名單 URI scheme）。
  - `folder`：以檔案總管開啟設定檔中指定的本機資料夾（注意：`action.type == "folder"` 為開啟本機目錄，與按鈕分組 `kind == "folder"` 獨立不衝突）。
- 收到未知 `action_id` 時，**絕不執行任何程式或系統呼叫**，直接回傳 `ok: false` 與 `error_code: "UNKNOWN_ACTION"`。

---

## 7. 心跳機制與斷線重連（Heartbeat）

為及早偵測 Wi-Fi 斷線或電腦端服務重啟，連線驗證通過後採雙向應用層心跳：

### 7.1 `ping`

```json
{
  "type": "ping",
  "timestamp": 1735452000000
}
```

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `type` | string | 是 | 固定為 `"ping"` |
| `timestamp` | integer | 是 | 發送端 Unix 時間戳（毫秒） |

- 發送頻率：每 **15 秒**發送一次（預設由 Client 發送；若 Server 發送 `ping`，Client 亦應回覆 `pong`）。

### 7.2 `pong`

收到 `ping` 後應立即回覆 `pong`，並原樣回傳 `timestamp`：

```json
{
  "type": "pong",
  "timestamp": 1735452000000
}
```

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `type` | string | 是 | 固定為 `"pong"` |
| `timestamp` | integer | 是 | 原樣回傳對應 `ping` 的時間戳（毫秒） |

### 7.3 逾時與自動重連

- **心跳逾時**：發送 `ping` 後若超過 **10 秒**未收到對應 `pong`，判定連線已中斷並主動關閉 WebSocket。
- **自動重連（指數退避）**：非驗證錯誤造成的斷線，Client 應自動重連並採用**指數退避（Exponential Backoff）**，退避間隔上限為 **30 秒**（例如：1s → 2s → 4s → 8s → 16s → 30s → 30s…）。重連成功收到 `welcome` 後重設退避計時器。
- 若收到 Close Code `4001`（`"Unauthorized"`），Client 應向使用者提示 token 錯誤並引導至設定頁修正，避免以錯誤 token 無限重試。

---

## 8. WebSocket 關閉碼（Close Codes）

| Close Code | Reason | 說明 |
|---|---|---|
| `1000` | `"Normal Closure"` | 正常關閉連線（例如 App 退出或使用者手動中斷） |
| `4001` | `"Unauthorized"` | Token 錯誤、驗證逾時（10 秒）或未驗證即傳送非 `hello` 訊息 |

---

## 9. 僅限本機之管理 HTTP API（Localhost-Only Management API — M1.5）

M1.5 在 `pc-agent` 新增電腦端編輯器所需的靜態資源與管理 HTTP API，供瀏覽器（`http://localhost:8765/admin`）及未來 Tauri 桌面殼共用同一套介面。

### 9.1 本機存取強制限制（Security Enforcement）

- 所有管理路由（`/admin`、`/admin/*`、`/api/buttons`、`/api/browse`、`/api/icons`、`/api/icons/*`）**僅允許 loopback 來源連線**（IPv4 `127.0.0.1`、IPv6 `::1` 或測試環境之 `testclient`／`localhost`）。
- 任何來自區網其他裝置或非 loopback IP 的請求，Server **必須拒絕並回傳 HTTP `403 Forbidden`**（不允許繞過或依賴可偽造的 `Host`／`X-Forwarded-For` 標頭放行）。
- **嚴禁洩漏 Token**：所有管理 HTTP API 回應皆**不可**包含 `token` 或 `server.token`；編輯器儲存設定時不得覆寫或清除既有 `server.token`。

### 9.2 端點總覽

| 方法 | 路徑 | 權限 | 說明 |
|---|---|---|---|
| `GET` | `/admin`（及 `/admin/<asset>`） | localhost-only | 提供 `admin/` 靜態編輯器頁面（`index.html`、`styles.css`、`app.js`） |
| `GET` | `/api/buttons` | localhost-only | 讀取完整按鈕設定（含 `action`、`children`、`icon_image`）、主題設定與目前連線手機數 |
| `PUT` | `/api/buttons` | localhost-only | 驗證、備份、原子寫入 `config.yaml`、清理已被移除按鈕／取代之孤立 icon 檔，並推播 `buttons_updated` |
| `GET` | `/api/browse?path=...&mode=file\|folder\|all` | localhost-only | 瀏覽本機磁碟、資料夾與檔案以挑選路徑 |
| `POST` | `/api/icons` | localhost-only | 上傳自訂按鈕圖片（v0.7）：驗證真實檔頭（PNG/JPG/WebP）、大小與像素尺寸，系統產生檔名存入 `pc-agent/icons/` |
| `DELETE` | `/api/icons/{filename}` | localhost-only | 刪除尚未被目前儲存設定引用之暫存自訂 icon 檔（編輯器取消／移除未儲存圖片時用） |
| `GET` | `/icons/{filename}` | loopback 或區網 Bearer token | 讀取已上傳之按鈕 icon 圖片（本機編輯器 loopback 直接預覽；區網手機帶 `Authorization: Bearer <token>` 常數時間驗證，未授權回 `401`） |

### 9.3 `GET /api/buttons`

回傳目前完整按鈕清單、主題設定與已驗證連線數（**絕不回傳 `token`**）：

```json
{
  "buttons": [
    {
      "id": "browser",
      "label": "瀏覽器",
      "icon": "🌐",
      "color": "#2563EB",
      "action": {
        "type": "url",
        "target": "https://www.google.com"
      }
    },
    {
      "id": "editor",
      "label": "VS Code",
      "icon": "💻",
      "color": "#007ACC",
      "action": {
        "type": "launch",
        "target": "C:\\Program Files\\Microsoft VS Code\\Code.exe",
        "args": ["--new-window"]
      }
    }
  ],
  "theme": {
    "style": "dark_glass",
    "accent": "#38BDF8"
  },
  "connected_clients": 1
}
```

### 9.4 `PUT /api/buttons`

#### 請求內容（Request Body）

```json
{
  "buttons": [
    {
      "id": "browser",
      "label": "瀏覽器",
      "icon": "🌐",
      "color": "#2563EB",
      "action": {
        "type": "url",
        "target": "https://www.google.com"
      }
    }
  ],
  "theme": {
    "style": "dark_glass",
    "accent": "#38BDF8"
  }
}
```

- **按鈕與資料夾欄位規則（v0.6）**：
  - `id`：必填、去空白後不可為空；**頂層按鈕、資料夾與所有子按鈕之 `id` 須全域唯一，不可重複**。
  - `kind`：選填（省略時預設 `"action"`，向下相容舊版 `config.yaml` 與舊編輯器請求）；僅允許 `"action"` 或 `"folder"`。
  - `label`：必填、不可為空。
  - `icon`：字串（Emoji 或文字；亦作為圖片 fallback）。
  - `icon_image`：選填字串或 `null`；非空時必須嚴格符合 `^icon_[a-f0-9]{16}\.(png|jpg|webp)$`（拒絕任何含路徑分隔符或 `..` 之字串回傳 HTTP `400`）。若指定檔名於本機 `pc-agent/icons/` 不存在，不阻擋儲存但可寫入 `warnings`，手機端載入失敗會自動 fallback 回 `icon` emoji。
  - `color`：十六進位色碼（如 `#2563EB`）。
  - **當 `kind` 為 `"action"`（或省略）時**：
    - `action` 必填：`action.type` 僅限 `"launch"`、`"url"`、`"folder"`；`action.target` 必填非空字串；`action.args` 選配 `string[]`（僅 `launch` 使用，省略時視為 `[]`）。
    - 不得攜帶非空 `children`。
  - **當 `kind` 為 `"folder"` 時（僅限頂層）**：
    - `children`：選填陣列（省略時視為 `[]`），最多 **11** 顆子按鈕（保留子格右下角固定「上一頁」返回鍵）。
    - `children[]` 內每顆子按鈕皆須符合 `kind: "action"` 規則；**嚴禁於 `children[]` 內放置 `kind: "folder"`（深度限一層）**，違者回傳 HTTP `400` 或 `422`。
    - 資料夾本身不需 `action` 欄位（忽略或不允許攜帶可執行 `action`）。
- **寫入與同步流程**：
  1. 驗證失敗（含重複 id、巢狀資料夾、子按鈕超過 11 顆、無效 `kind` 或缺少 `action`）回傳 HTTP `400` 或 `422` 並附明確錯誤說明，不更動檔案。
  2. 針對所有頂層與資料夾子按鈕之 `launch`／`folder` 檢查目標路徑是否存在；若不存在**不阻擋儲存**，而是寫入回應的 `warnings` 陣列提示使用者。
  3. 保留既有 `server` 區塊（含 `server.token`，統一存於 `server.token`），寫入前先將舊版 `config.yaml` 備份至 `pc-agent/backups/`（檔名含時間戳，保留最近數份）。
  4. 採原子寫入（先寫入暫存檔再取代 `config.yaml`），避免半途失敗造成設定損毀。
  5. **清理不再使用的 icon 檔案**：比對儲存前與儲存後設定中所有被引用（頂層＋資料夾子按鈕）的 `icon_image` 集合；任何原設定引用、但新設定不再引用的 `pc-agent/icons/<filename>` 檔案須自動從本機刪除（忽略已不存在的檔案，不因刪檔失敗中斷儲存）。
  6. 更新記憶體中白名單執行器（索引頂層 `action` 按鈕＋所有資料夾內 `children` 動作按鈕，排除資料夾本身），並立即透過 WebSocket 向所有已驗證 Client 推播 `buttons_updated`。

#### 成功回應（`200 OK`）

```json
{
  "ok": true,
  "buttons": [
    {
      "id": "browser",
      "label": "瀏覽器",
      "icon": "🌐",
      "color": "#2563EB",
      "action": {
        "type": "url",
        "target": "https://www.google.com"
      }
    }
  ],
  "theme": {
    "style": "dark_glass",
    "accent": "#38BDF8"
  },
  "warnings": [
    "Button 'steam': target path does not currently exist"
  ],
  "notified_clients": 1
}
```

### 9.5 `GET /api/browse`

查詢參數：
- `path`（選填，預設 `""`）：要檢視的本機目錄路徑；空字串時在 Windows 上列出可用磁碟機代號（例如 `C:\`、`D:\`）。
- `mode`（選填，預設 `"all"`）：
  - `"file"`：回傳資料夾與檔案（供 `launch` 挑選執行檔）。
  - `"folder"`：僅回傳資料夾（供 `folder` 挑選目錄）。
  - `"all"`：回傳資料夾與檔案。

#### 成功回應（`200 OK`）

```json
{
  "current_path": "C:\\Program Files",
  "parent_path": "C:\\",
  "entries": [
    {
      "name": "ExampleApp",
      "path": "C:\\Program Files\\ExampleApp",
      "is_dir": true,
      "ext": ""
    },
    {
      "name": "app.exe",
      "path": "C:\\Program Files\\app.exe",
      "is_dir": false,
      "ext": ".exe"
    }
  ]
}
```

| 欄位 | 型別 | 說明 |
|---|---|---|
| `current_path` | string | 目前所在目錄路徑（根層級磁碟清單時為 `""`） |
| `parent_path` | string \| null | 上一層目錄路徑（已在根層級或最頂層磁碟清單時為 `null`） |
| `entries` | array | 目錄項目清單，建議資料夾排在檔案之前並依名稱排序 |
| `entries[].name` | string | 檔案或資料夾顯示名稱 |
| `entries[].path` | string | 完整本機路徑 |
| `entries[].is_dir` | boolean | 是否為資料夾（或磁碟根目錄） |
| `entries[].ext` | string | 小寫副檔名（例如 `".exe"`）；資料夾為 `""` |

### 9.6 自訂按鈕 Icon 上傳與讀取（v0.7 新增）

#### `POST /api/icons`（嚴格 localhost-only）

- **權限**：僅允許 loopback 來源，非 loopback 回傳 HTTP `403 Forbidden`。
- **請求格式**：原始二進位圖片內容（`Request.body()`，不依賴 `python-multipart`；前端可直接以 `fetch('/api/icons', { method: 'POST', headers: { 'Content-Type': file.type || 'application/octet-stream' }, body: file })` 送出）。
- **嚴格驗證（不信任副檔名與 `Content-Type`）**：
  1. **檔案大小限制**：不可為空，上限 **512 KB**（`524,288` bytes）；超過回傳 HTTP `413 Payload Too Large`（或 `400`）。
  2. **真實檔案類型（Magic Bytes 驗證）**：僅接受真實格式為 **PNG**（`\x89PNG\r\n\x1a\n` + `IHDR`）、**JPEG**（`\xff\xd8` + 合法 SOF 段）或 **WebP**（`RIFF....WEBP` + `VP8 ` / `VP8L` / `VP8X`）之圖片；偽裝副檔名（例如文字檔或 SVG 改名 `.png`）必須拒絕並回傳 HTTP `400 Bad Request`。
  3. **圖片像素尺寸限制**：寬與高皆須介於 **`1` 至 `1024` 像素**之間（含）；超出或標頭損毀回傳 HTTP `400 Bad Request`。
  4. **系統產生檔名**：嚴禁使用使用者上傳檔名；由系統產生 `icon_<16位隨機小寫hex>.<真實副檔名>`（副檔名僅限 `png`、`jpg`、`webp`），原子寫入 `pc-agent/icons/`（該目錄已加入 `.gitignore`，絕不進 git）。
- **成功回應（`200 OK`）**：

```json
{
  "ok": true,
  "filename": "icon_a1b2c3d4e5f67890.png",
  "url": "/icons/icon_a1b2c3d4e5f67890.png",
  "mime_type": "image/png",
  "width": 256,
  "height": 256,
  "size_bytes": 18432
}
```

#### `DELETE /api/icons/{filename}`（嚴格 localhost-only）

- 僅允許 loopback 來源；`filename` 必須符合 `^icon_[a-f0-9]{16}\.(png|jpg|webp)$`。
- 若該檔案目前仍被已儲存的 `config.yaml` 中任一按鈕引用，回傳 HTTP `409 Conflict` 避免誤刪；否則刪除檔案（若不存在亦安全回傳 `200 OK` `{ "ok": true, "deleted": false }`）。

#### `GET /icons/{filename}`（loopback 直接預覽；區網須 Bearer Token）

- **權限**：
  - Loopback 來源（`127.0.0.1` / `::1` / `testclient`）：允許直接讀取，供本機編輯器 `<img src="/icons/...">` 預覽而無須暴露 token。
  - 非 loopback（區網手機）：必須攜帶標頭 `Authorization: Bearer <token>`，並以常數時間比對（`hmac.compare_digest`）驗證與 `server.token` 相符；缺漏或錯誤回傳 HTTP `401 Unauthorized`。
- **檔名安全**：嚴格匹配 `^icon_[a-f0-9]{16}\.(png|jpg|webp)$`，杜絕路徑遍歷；不合法回 `400`、檔案不存在回 `404`。
- **回應標頭**：對應真實 `Content-Type`（`image/png`、`image/jpeg`、`image/webp`）、`Cache-Control: public, max-age=31536000, immutable`、`X-Content-Type-Options: nosniff`。
- **手機端顯示與快取規範**：
  - App 依目前連線設定組合 `http://<host>:<port>/icons/<icon_image>` 並附上 `Authorization: Bearer <token>` 下載，於記憶體與本機暫存目錄快取（以檔名為鍵）。
  - 圖片缺失（404）、權限錯誤、斷線或解碼失敗時，**必須無縫 fallback 顯示按鈕原本的 `icon` emoji**，絕不可讓按鈕空白或崩潰。

---

## 10. 即時系統監測：`metrics`（Server → Client — M2 / v0.4 正式啟用）

> **Active in M2 (Protocol v0.4)**
> 只要目前有**至少 1 個已通過驗證的 WebSocket Client 連線**，`pc-agent` 即每 **1 秒**主動推播一次 `metrics` 訊息；無任何已驗證連線時應暫停推播（以節省系統資源）。

### 10.1 訊息格式

```json
{
  "type": "metrics",
  "timestamp": 1735539600000,
  "cpu_percent": 24.5,
  "memory_percent": 58.2,
  "memory_used_bytes": 9998696448,
  "memory_total_bytes": 17179869184,
  "net_upload_bps": 125000,
  "net_download_bps": 1480000,
  "uptime_seconds": 86420,
  "gpu": {
    "name": "NVIDIA GeForce RTX 4060",
    "utilization_percent": 18.0,
    "vram_used_bytes": 2147483648,
    "vram_total_bytes": 8589934592,
    "temperature_c": 46.0
  },
  "temperatures": {
    "gpu_c": 46.0
  }
}
```

### 10.2 欄位定義

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `type` | string | 是 | 固定為 `"metrics"` |
| `timestamp` | integer | 是 | 採樣時間戳（Unix 毫秒） |
| `cpu_percent` | number | 是 | 整體 CPU 使用率（`0.0`–`100.0`） |
| `memory_percent` | number | 是 | 記憶體使用率（`0.0`–`100.0`） |
| `memory_used_bytes` | integer | 是 | 已使用記憶體（Bytes） |
| `memory_total_bytes` | integer | 是 | 總記憶體容量（Bytes） |
| `net_upload_bps` | integer / number | 是 | 網路上傳速率（Bytes/sec） |
| `net_download_bps` | integer / number | 是 | 網路下載速率（Bytes/sec） |
| `uptime_seconds` | integer | 是 | 系統開機累計秒數 |
| `gpu` | object \| null | 否 | 選配 NVIDIA 顯卡資訊（透過 `nvidia-smi` 讀取）；若本機無 NVIDIA 顯卡、未安裝 `nvidia-smi` 或讀取失敗／逾時，**必須省略此欄位或設為 `null`，絕不可報錯或中斷推播**。Client 收到缺失或 `null` 時應平順隱藏 GPU 卡片。 |
| `temperatures` | object \| null | 否 | 選配溫度資訊；M2 階段在取得 NVIDIA GPU 溫度時提供 `gpu_c`，`cpu_c` 維持選配／省略。若無任何可用溫度讀數，可省略或設為 `null`，Client 應平順隱藏溫度項目。 |

#### `gpu` 選配物件欄位

| 欄位 | 型別 | 必填（當 `gpu` 存在時） | 說明 |
|---|---|---|---|
| `name` | string | 否 | 顯卡型號名稱（例如 `"NVIDIA GeForce RTX 4060"`） |
| `utilization_percent` | number | 是 | GPU 運算使用率（`0.0`–`100.0`） |
| `vram_used_bytes` | integer | 是 | 已使用顯存（Bytes） |
| `vram_total_bytes` | integer | 是 | 總顯存容量（Bytes） |
| `temperature_c` | number \| null | 否 | GPU 核心溫度（攝氏 °C） |

#### `temperatures` 選配物件欄位

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `gpu_c` | number | 否 | GPU 溫度（攝氏 °C；由 `nvidia-smi` 取得時填寫） |
| `cpu_c` | number | 否 | CPU 溫度（攝氏 °C；M2 維持選配／省略，保留供後續支援） |

---

## 11. 本機 AI Agent 唯讀狀態：`ai_sessions`（Server → Client — v0.4 起啟用，v0.5 保留 Codex）

> **Active in v0.4+ — Strictly Read-Only（純唯讀監看）**
> 本節定義本機可偵測 AI 開發代理（v0.5 起保留 **Codex** 唯讀程序／工作階段偵測；無法透過程序偵測取得之 Claude／Antigravity 卡片由第 12 節 `agy_usage` 額度顯示取代）的**唯讀**執行狀態推播。
> - **嚴格限定為唯讀狀態顯示**：不包含任何 Allow／Deny 核准指令、不發送輸入至 Agent、不執行任何雲端 API 逆向工程。
> - **推播頻率**：只要有至少 1 個已驗證 WebSocket Client 連線，`pc-agent` 每 **5 秒**（或於狀態變更時）推播一次 `ai_sessions`；若本機未偵測到任何 AI Session，應安全回傳空陣列 `"sessions": []` 而不報錯。

### 11.1 訊息格式

```json
{
  "type": "ai_sessions",
  "timestamp": 1735539600000,
  "sessions": [
    {
      "agent": "antigravity",
      "workspace": "phone-desktop-control",
      "state": "working",
      "last_activity_at": "2026-12-30T06:10:00Z",
      "source": "orca"
    }
  ],
  "note": "Read-only local state; quota/reset time unavailable locally without cloud API."
}
```

### 11.2 欄位定義

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `type` | string | 是 | 固定為 `"ai_sessions"` |
| `timestamp` | integer | 是 | 採樣時間戳（Unix 毫秒） |
| `sessions` | array | 是 | 目前偵測到的本機 AI Session 摘要清單（無資料或未安裝相關工具時為 `[]`） |
| `note` | string | 否 | 選配說明文字（例如說明本機無法在無雲端 API 下取得額度／重置時間） |

#### `sessions[]` 元素結構（僅限安全中繼資料）

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `agent` | string | 是 | 代理識別名稱（例如 `"antigravity"`、`"codex"`、`"claude"`） |
| `workspace` | string | 是 | **僅限簡短工作區目錄名稱（basename）**，例如 `"phone-desktop-control"`；**嚴禁傳送完整本機路徑** |
| `state` | string | 是 | 正規化狀態，限定為 `"working"`、`"idle"`、`"waiting"`、`"unknown"` 四種之一 |
| `last_activity_at` | string \| integer \| null | 否 | 最後活動時間（建議 ISO-8601 UTC 字串如 `"2026-12-30T06:10:00Z"`，亦相容 Unix 毫秒整數；無法取得時省略或為 `null`） |
| `source` | string | 是 | 本機資料來源標記（例如 `"orca"`、`"codex_local"`、`"claude_local"`、`"antigravity_local"`） |
| `quota` | object \| null | 否 | 選配額度快照；**僅在可完全透過本機唯讀檔案安全取得（不進行任何雲端 API 逆向工程）時填入**，否則省略或為 `null`。若提供，僅可包含數值型安全欄位（如 `used_percent`、`window_minutes`、`resets_at`）。 |

### 11.3 `ai_sessions` 隱私與安全強制規範

- **嚴禁外洩敏感內容**：`ai_sessions` 透過區網 WebSocket 傳送時，**絕對不可**包含原始提示詞（prompt）、對話紀錄（chat transcripts）、助理回覆內容（assistant messages）、對話標題／預覽摘要、API 金鑰、OAuth／CSRF token、帳號電子郵件或任何包含使用者名稱之完整本機家目錄檔案路徑（例如 `%USERPROFILE%` 底下的任何路徑）。
- **僅限白名單安全欄位**：Server 採集器必須以顯式白名單投影輸出欄位（`agent`、短 `workspace` basename、`state`、`last_activity_at`、`source`，以及選配之純數值本機 `quota`）。
- **純唯讀無控制面**：v0.4 協定不定義任何由 Client 發往 Server 的 AI Agent 操控或核准（Allow／Deny）訊息。

---

## 12. Antigravity 額度顯示：`agy_usage` 與手動重整（v0.5 新增）

> **Active in v0.5**
> `pc-agent` 透過本機已安裝之官方 CLI `agy usage --json` 讀取模型額度並快取於記憶體，取代原本讀不到的 Claude／Antigravity 程序偵測卡片（Codex 程序偵測仍保留於第 11 節 `ai_sessions`）。

### 12.1 執行與快取邊界規則（Server 端強制要求）

1. **安全執行方式**：
   - 使用 `shutil.which("agy")` 尋找執行檔路徑；以 `subprocess.run([agy_path, "usage", "--json"], ...)` list 形式執行，**禁用 `shell=True`**（除非遇到無法直接執行的 Windows shim，且須先回報）。
   - **逾時限制**：單次呼叫 `timeout = 10` 秒。
   - **非阻塞背景執行**：必須於背景執行緒（如 `asyncio.to_thread` 或 `ThreadPoolExecutor`）執行，**絕對不可阻塞事件迴圈或 `metrics` 每秒推播**。
   - 並發防重入：同一時間最多僅執行一次 `agy usage --json`，避免重複觸發塞爆 CLI。
2. **記憶體快取與失敗容錯**：
   - 記憶體快取有效期（TTL）為 **180 秒（3 分鐘）**；僅在有已驗證連線時定期更新，並於 Client 通過 `hello` 驗證後主動推送一次目前快取或初始抓取結果。
   - 若 CLI 未找到、執行失敗、逾時、JSON 解析失敗，或回傳頂層 `status != "SUCCESS"`：
     - **不可崩潰**，不可清空既有的最後成功資料。
     - 將 `ok` 設為 `false`、填入去敏後的簡短 `error` 訊息；若記憶體中已有上次成功資料，保留原本的 `groups` 與 `fetched_at` 並將 `stale` 設為 `true`，讓手機端顯示錯誤提示同時保留舊資料與資料時間。
3. **資料解析與防呆規則**：
   - 資料位於 CLI JSON 輸出的 `data["command"]["data"]["groups"]`。
   - 每個群組包含 `name`、選填 `description` 與 `buckets` 陣列。
   - 每個 bucket 包含 `id`、`name`、`window`、`remaining_fraction`（浮點數 clamp 至 `[0.0, 1.0]`，`remaining_percent` 為 `round(clamped * 100)`）、選填 `reset_time`（ISO 8601 UTC 字串）、選填 `description`。
   - 當 `remaining_fraction == 1` 時，CLI 可能省略 `reset_time` 與 `description`；Server 必須以 `.get()` 防呆輸出 `null`，Client 應顯示「尚未使用／滿額」。
   - **泛用渲染**：Server 與 Client 皆不可寫死特定 group 名稱或 bucket `id`（如 `gemini-weekly`、`gemini-5h`、`3p-weekly`、`3p-5h`），遇到未來新增的未知群組或 bucket 皆須自動依結構渲染。
4. **去敏規定**：
   - `error` 與所有回傳欄位嚴禁包含本機使用者路徑（如 `%USERPROFILE%` 底下的路徑）、`token` 或非必要的 CLI 原始除錯資訊。

### 12.2 `agy_usage`（Server → Client）

#### 成功範例

```json
{
  "type": "agy_usage",
  "ok": true,
  "fetched_at": "2026-12-31T10:42:35Z",
  "stale": false,
  "error": null,
  "cooldown_remaining_seconds": 0,
  "groups": [
    {
      "name": "Gemini Models",
      "description": "Models within this group: Gemini Neon, Gemini Carbon",
      "buckets": [
        {
          "id": "gemini-weekly",
          "name": "Weekly Limit Remaining",
          "window": "weekly",
          "remaining_fraction": 0.5649263,
          "remaining_percent": 56,
          "reset_time": "2027-01-04T17:21:43Z",
          "description": "You have used some of your weekly limit, it will fully refresh in 4 days, 6 hours."
        },
        {
          "id": "gemini-5h",
          "name": "Five Hour Limit Remaining",
          "window": "5h",
          "remaining_fraction": 0.9019287,
          "remaining_percent": 90,
          "reset_time": "2026-12-31T14:50:08Z",
          "description": "You have used some of your 5-hour limit, it will fully refresh in 4 hours, 7 minutes."
        }
      ]
    },
    {
      "name": "Claude and GPT models",
      "description": "Models within this group: Claude Opus 5.5, Claude Sonnet 5.5",
      "buckets": [
        {
          "id": "3p-weekly",
          "name": "Weekly Limit Remaining",
          "window": "weekly",
          "remaining_fraction": 1.0,
          "remaining_percent": 100,
          "reset_time": null,
          "description": null
        },
        {
          "id": "3p-5h",
          "name": "Five Hour Limit Remaining",
          "window": "5h",
          "remaining_fraction": 1.0,
          "remaining_percent": 100,
          "reset_time": null,
          "description": null
        }
      ]
    }
  ]
}
```

#### 失敗但保留上次成功快取範例

```json
{
  "type": "agy_usage",
  "ok": false,
  "fetched_at": "2026-12-31T10:39:35Z",
  "stale": true,
  "error": "agy CLI timed out after 10s",
  "cooldown_remaining_seconds": 28,
  "groups": [
    {
      "name": "Gemini Models",
      "description": "Models within this group: Gemini Neon, Gemini Carbon",
      "buckets": [
        {
          "id": "gemini-weekly",
          "name": "Weekly Limit Remaining",
          "window": "weekly",
          "remaining_fraction": 0.5649263,
          "remaining_percent": 56,
          "reset_time": "2027-01-04T17:21:43Z",
          "description": "You have used some of your weekly limit, it will fully refresh in 4 days, 6 hours."
        }
      ]
    }
  ]
}
```

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `type` | string | 是 | 固定為 `"agy_usage"` |
| `ok` | boolean | 是 | 最新一次查詢是否成功 |
| `fetched_at` | string \| null | 是 | 目前 `groups` 內容所對應之**最後成功抓取時間**（ISO 8601 UTC，例如 `"2026-12-31T10:42:35Z"`）；若從未成功則為 `null` |
| `stale` | boolean | 是 | 若本次失敗但保留上次成功 `groups` 時為 `true`；否則為 `false` |
| `error` | string \| null | 否 | 失敗時的簡短去敏錯誤訊息；成功時為 `null` 或省略 |
| `cooldown_remaining_seconds` | integer | 否 | 手動重整剩餘冷卻秒數（`0`–`30`），預設 `0` |
| `groups` | array | 是 | 額度群組陣列（無資料時為 `[]`） |

#### `groups[]` 與 `buckets[]` 欄位

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `groups[].name` | string | 是 | 群組顯示名稱 |
| `groups[].description` | string \| null | 否 | 選填群組說明 |
| `groups[].buckets` | array | 是 | 該群組之額度 bucket 清單 |
| `buckets[].id` | string | 是 | bucket 識別碼（泛用字串，不可寫死） |
| `buckets[].name` | string | 是 | bucket 顯示名稱 |
| `buckets[].window` | string | 否 | 時間窗標記（如 `"weekly"`、`"5h"`，無則空字串） |
| `buckets[].remaining_fraction` | number | 是 | 剩餘比例（已 clamp 至 `0.0`–`1.0`） |
| `buckets[].remaining_percent` | integer | 是 | 剩餘百分比（`round(remaining_fraction * 100)`，範圍 `0`–`100`） |
| `buckets[].reset_time` | string \| null | 否 | ISO 8601 UTC 重置時間；手機端轉換為相對倒數顯示；滿額或缺失時為 `null` |
| `buckets[].description` | string \| null | 否 | 選填說明文字；滿額或缺失時為 `null` |

### 12.3 手動重新整理：`refresh_agy_usage`（Client → Server）

僅限已通過 `hello` token 驗證之連線可發送：

```json
{
  "type": "refresh_agy_usage",
  "request_id": "550e8400-e29b-41d4-a716-446655440099"
}
```

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `type` | string | 是 | 固定為 `"refresh_agy_usage"` |
| `request_id` | string | 否 | 建議填入 UUID v4，用於對應 `agy_usage_refresh_result` |

- Server 強制套用 **30 秒手動刷新冷卻**（獨立於 3 分鐘自動快取 TTL）。
- 若仍在冷卻中，Server 不得執行 `agy` CLI，直接回傳 `agy_usage_refresh_result`（`ok: false`, `error_code: "COOLDOWN"`, `cooldown_remaining_seconds: <剩餘秒數>`）。
- 若冷卻結束，Server 略過 3 分鐘快取於背景執行緒立即呼叫 `agy usage --json`，完成後廣播最新 `agy_usage` 給所有已驗證連線，並回覆 `agy_usage_refresh_result`。

### 12.4 `agy_usage_refresh_result`（Server → Client）

```json
{
  "type": "agy_usage_refresh_result",
  "request_id": "550e8400-e29b-41d4-a716-446655440099",
  "ok": true,
  "cooldown_remaining_seconds": 30,
  "message": "Usage refreshed"
}
```

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `type` | string | 是 | 固定為 `"agy_usage_refresh_result"` |
| `request_id` | string | 是 | 原樣回傳對應 `refresh_agy_usage` 的 `request_id`（缺失時空字串） |
| `ok` | boolean | 是 | 本次手動重整是否成功取得最新資料 |
| `error_code` | string | 失敗時必填 | `"COOLDOWN"` 或 `"REFRESH_FAILED"` |
| `cooldown_remaining_seconds` | integer | 是 | 剩餘冷卻秒數（`0`–`30`） |
| `message` | string | 是 | 簡短去敏訊息 |

---

## 13. AI 權限請求批核（Phase A Deny-Only → Phase B 方案 B2 受控條件式遠端 Allow — Protocol v0.9 正式實作）

> **狀態：正式實作規範（Protocol v0.9 — 向下相容 v0.8 階段 A，新增階段 B 方案 B2 受控條件式遠端 Allow）**
> 本節定義包 4 **階段 A（通知＋Deny-only）** 與 **階段 B（方案 B2：受控條件式遠端 Allow）** 之通訊協定、雙重條件內容完整性驗證、本機中繼 API、兩階段誠實狀態機、CAS 守衛、雜湊規範、本機稽核紀錄與手機端防誤觸規範。

### 13.1 範圍與安全紅線（強制約束）

1. **嚴格範圍限定**：
   - 僅涵蓋透過 Orca orchestration 派出、具 Dispatch ID 與 escalation approval ID 的受監管 worker；不涵蓋一般手動 Orca 對話、bot 聊天室或獨立 Codex TUI/exec。
   - **禁止偽造身分**：`pc-agent`（包含 `orca_watcher.py` 與 `relay_bridge.py`）絕不得冒充任何 coordinator 的 `--from` handle 呼叫 `orca orchestration approve` 或 `deny`；必須由真正的 **coordinator**（如派工主召）以自身真實身分執行並透過僅限本機（localhost-only）管理 API 與 `pc-agent` 協作中繼。
2. **階段 B 方案 B2：受控條件式遠端 Allow（可一鍵退回 Deny-only）**：
   - `config.yaml` 之 `approvals.allow_enabled`（布林，預設 `true`；設為 `false` 即全域切換回階段 A 嚴格 Deny-only）。
   - **嚴格資格閘門**：僅當同時滿足 `allow_enabled == true`、`kind in ("command", "file_edit")` 且經後端獨立複驗 **`content_complete == true`** 時，該筆請求才下發 `allowed_actions: ["allow", "deny"]`；否則一律鎖死為 `allowed_actions: ["deny"]`。
   - 若請求不具 Allow 資格、或 `allow_enabled == false`，任何 `decision == "allow"`（或非 `"deny"` 決定）後端一律強制拒收並回傳 `outcome: "allow_disabled"`、寫入稽核 `event: "allow_blocked"`。
3. **Fail-Closed 鐵律與雙重條件 `content_complete` 判定（`evaluate_content_completeness`）**：
   - 任何異常、逾時、斷線、token 驗證失敗、hash 不符、內容截斷、diff hunk 行數不吻合、coordinator 離線或 CLI 送不回去，**絕不預設允許、絕不假裝已允許或已拒絕**；未完成之請求僅保留在電腦端等待真人手動處理。
   - **後端獨立複驗（不盲信呼叫端 `content_complete=true`）**：`orca_watcher`、`relay_bridge` 與 `ApprovalStore.create_approval` 共用 `evaluate_content_completeness(kind, title, detail, full_content)`：
     1. **空白／省略號／長度門檻（適用所有類型）**：
        - `title` 或 `full_content` 為空或純空白 → `(false, "empty_content")`。
        - `title`、`detail`（若非 `null`）或 `full_content` 結尾為 `\u2026`（`…`）→ `(false, "ellipsis_truncated")`。
        - `len(title) >= 2000`，或 `detail != null && len(detail) >= 2000`，或 `detail == null && len(full_content) >= 2000` → `(false, "length_cap_reached")`。
     2. **Unified Diff Hunk 行數核對（針對 `kind == "file_edit"`）**：
        - 優先解析 `detail`（若未單獨提供則解析 `full_content`）；找不到任何 `@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@` 標頭 → `(false, "missing_diff_hunk")`。
        - 逐一驗證每個 hunk：`-` 開頭（排除 `--- `）計入 `actual_old`、`+` 開頭（排除 `+++ `）計入 `actual_new`、空白 `" "` 開頭同時計入兩者、`\ No newline at end of file` 略過不計、其他非 diff 行不計入；任一 hunk 不符 `actual_old == old_count && actual_new == new_count` → `(false, "diff_hunk_mismatch")`。
     - 呼叫端傳入 `content_complete=false` 或後端複驗未過，皆強制 `content_complete=false` 與 `allowed_actions=["deny"]`。
4. **完整內容與雙端防竄改校驗（`content_sha256`）**：
   - 推播給手機的請求必須攜帶完整可檢視內容（`full_content`，例如完整待執行指令或檔案變更說明）與 `content_sha256` 校驗碼，不可僅顯示簡短標題。
   - **雙端皆須驗證（不可只靠後端）**：手機端收到 `approval_request` 後必須先依第 13.3 節規範自行重算 `content_sha256` 並與 Server 傳來之值比對；**若驗證失敗，手機端必須立即鎖死所有操作按鈕並顯示醒目警告**（不可開放點擊），並於送出 `approval_decision` 時原樣帶回 `content_sha256` 供後端二次驗證（不符則後端拒收 `outcome: "invalid_hash"` 並寫稽核）。
5. **只綁區網＋既有 Token＋本機中繼呼叫者驗證＋不可猜測 ID＋單次決定**：
   - **本機中繼 API 強制驗證呼叫者身分**：`/api/approvals`、`/api/approvals/{approval_ref}`、`/api/approvals/{approval_ref}/resolved` 除強制 **localhost-only**（非 loopback 一律 `403`）外，**必須驗證專屬本機中繼憑證**（標頭 `X-Relay-Token: <relay_token>` 或 `Authorization: Bearer <relay_token>`，對應 `config.yaml` 之 `approvals.relay_token`，以常數時間 `hmac.compare_digest` 比對；缺少或錯誤一律回傳 HTTP `401 Unauthorized`），杜絕任意本機程式未經授權偽造 POST 批核請求。`approvals.relay_token` 絕不可出現在 `/api/buttons` 回應、WebSocket 訊息、日誌或稽核檔中。
   - `pc-agent` ↔ 手機端僅走既有區網 WebSocket（`hello` 常數時間 `server.token` 驗證）。
   - **不可猜測的 `approval_ref`**：由 `pc-agent` 使用密碼學安全亂數產生（`secrets.token_hex(16)`，128-bit 隨機 32 字元小寫 hex，嚴禁使用遞增序號或可預測值），**且嚴禁將 Orca 原始 `approval_id`（可選傳入為本機 `source_approval_id`）、本機敏感路徑憑證或任何 token 透過 WebSocket 外送給手機端**。Orca 原始 `approval_id` 僅允許留存於電腦本機記憶體、本機稽核檔 `pc-agent/audit/approvals.jsonl` 與本機橋接狀態檔 `pc-agent/audit/relay_bridge_state.json`。
   - **兩階段誠實狀態機與單次決定不可重複（Two-Phase Honest State Machine & One-Shot Invariant）**：每筆 `approval_ref` 最多僅能受理一次手機端決定。手機送出合法 `"deny"` 或 `"allow"` 並通過驗證後，先進入中間態 **`deny_requested`** 或 **`allow_requested`**（**禁止假裝已執行**：不直接標記終態，亦不廣播 `approval_resolved`），待電腦端真正執行 `orca orchestration deny`／`approve` 並呼叫 `/resolved` 回報真實結果後，才進入終態（`allowed` / `denied` / `expired` / `already_resolved` / `delivery_failed`）並廣播 `approval_resolved`。一旦進入中間態或任何終態，後續重複的 `approval_decision` 皆須立即拒絕（`expired` 回 `"expired"`，其餘回 `"already_resolved"`）並寫入本機稽核紀錄。
6. **逾時自動失效（預設 60 秒＋執行緩衝窗 60 秒）**：
   - 單筆批核請求預設存活時間（TTL）為 **`60` 秒**（可於 `config.yaml` 的 `approvals.ttl_seconds` 設定，限定範圍 `30`–`120` 秒）。
   - **三重逾時鎖定（涵蓋 `pending`、`deny_requested` 與 `allow_requested`）**：
     - Server 以單調時鐘（`time.monotonic()`）與 `expires_at` 判定：
       - 若到期時原為 `pending` → 轉終態 `expired`、寫稽核 `event: "expired"`、喚醒等待者、廣播 `approval_resolved`（`outcome: "expired"`）。
       - 若請求由 `pending` 轉入 `deny_requested` 或 `allow_requested`，後端將到期時間延長至 `max(原到期時間, now + 60s)` 作為電腦端執行緩衝窗（防止倒數尾聲才送決定導致競態）；若超過緩衝窗仍未收到 `/resolved`：
         - `deny_requested` → 轉終態 `delivery_failed`（`message`: `"電腦端未於時限內完成拒絕，請直接於電腦端處理"`）、寫稽核 `event: "deny_failed"`、廣播 `approval_resolved(outcome="delivery_failed")`。
         - `allow_requested` → 轉終態 `delivery_failed`（`message`: `"電腦端未於時限內完成允許，請直接於電腦端處理"`）、寫稽核 `event: "allow_failed"`、廣播 `approval_resolved(outcome="delivery_failed")`，**絕不假裝已允許**。
     - 進入終態後收到任何決定一律拒收並寫稽核。
     - Client 以 `expires_at - server_now` 計算相對倒數（抵抗裝置時鐘偏差），並於**剩餘 3 秒**提前鎖定按鈕防網路延遲誤觸。
   - **預設逾時策略**：退回電腦端由真人處理（`auto_deny_on_timeout: false`），不自動放行、亦不擅自中斷 worker。

### 13.2 本機中繼 HTTP API（Coordinator ↔ `pc-agent`，嚴格 localhost-only ＋本機中繼 Token 驗證）

以下端點同時強制兩道防護：
1. **Loopback 限制**：非 loopback 來源一律回傳 HTTP `403 Forbidden`。
2. **呼叫者身分驗證**：必須攜帶 `X-Relay-Token: <relay_token>`（或 `Authorization: Bearer <relay_token>`），以 `hmac.compare_digest` 與 `config.yaml` 中 `approvals.relay_token` 比對；未設定或驗證失敗一律回傳 HTTP `401 Unauthorized`（首次啟動若未設定 `approvals.relay_token`，`pc-agent` 自動以 `secrets.token_urlsafe(32)` 生成寫入本機 `config.yaml`；所有 HTTP 回應與日誌絕不洩漏此 token）。

| 方法 | 路徑 | 權限 | 說明 |
|---|---|---|---|
| `POST` | `/api/approvals` | loopback + `relay_token` | Coordinator（或本機橋接腳本）註冊一筆新的待批核請求；可選帶入 `source_approval_id`（僅存於本機記憶體與本機稽核 `approvals.jsonl`，嚴禁經 WS 外送）與 `detail`；Server 獨立以 `evaluate_content_completeness` 複驗 `content_complete` 並計算 `allowed_actions`（`["allow", "deny"]` 或 `["deny"]`）、產生 32 hex `approval_ref`、計算 `content_sha256`、寫入稽核（`event: "created"`, `outcome: "pending"`）並立即向所有已驗證手機廣播 `approval_request` |
| `GET` | `/api/approvals/{approval_ref}` | loopback + `relay_token` | 查詢該筆請求目前狀態（`pending` / `deny_requested` / `allow_requested` / `allowed` / `denied` / `expired` / `already_resolved` / `delivery_failed`），支援選配 `?wait=1&timeout=25` 長輪詢；**一旦狀態離開 `pending`（進入 `deny_requested`、`allow_requested` 或任何終態）即立即喚醒返回** |
| `POST` | `/api/approvals/{approval_ref}/resolved` | loopback + `relay_token` | Coordinator 回報電腦端已先行處理，或回報執行真實 `orca orchestration approve`／`deny` 後的最終結果（合法 `outcome`：`allowed` / `denied` / `already_resolved` / `delivery_failed` / `expired`）。套用 **CAS 狀態守衛與 `allowed` 來源不變式**（見下節） |

#### `POST /api/approvals` 請求與回應範例

```json
{
  "source": "orca_worker",
  "agent": "antigravity",
  "session_label": "desk-console-worker",
  "dispatch_ref": "ctx_example",
  "source_approval_id": "legacy:antigravity:example-local-only",
  "kind": "command",
  "title": "Run adb install -r",
  "full_content": "adb install -r build/app/outputs/flutter-apk/app-debug.apk",
  "content_complete": true,
  "ttl_seconds": 60
}
```

- `source_approval_id`（選填，string \| null）：僅供電腦本機稽核與跨路徑去重關聯使用，**嚴格禁止**放進 `approval_request` 或任何對外 WebSocket 訊息。若記憶體中已存在相同 `source_approval_id` 的紀錄（例如已由 `pc-agent` 內建唯讀觀察者搶先建立並推送），`POST /api/approvals` **不會建立重複紀錄、亦不重複廣播 WS `approval_request`**，而是回傳既有 `approval_ref` 並標示 `reused_existing: true`、`notified_clients: 0` 與目前 `status`／`outcome`。

成功回應（`200 OK`）：

```json
{
  "ok": true,
  "approval_ref": "7f3d2b908c1a4f129a3b1234567890ab",
  "content_sha256": "5e884898da28047151d0e56f8dc6292773603d0d6aabbdd62a11ef721d1542d8",
  "content_complete": true,
  "allowed_actions": ["allow", "deny"],
  "created_at": "2026-12-31T12:00:00Z",
  "expires_at": "2026-12-31T12:01:00Z",
  "notified_clients": 1,
  "reused_existing": false,
  "status": "pending",
  "outcome": null
}
```

#### 方案 A+C 混合架構（唯讀觀察者秒推＋Coordinator 真實身分執行）

- **唯讀背景觀察者（`pc-agent/orca_watcher.py`）**：僅在有已驗證手機連線（`connected_clients > 0`）時，每 1 秒於背景執行緒呼叫唯讀 `orca orchestration inbox --limit 20 --full --json`（`shell=False`、啟動時建立基準線絕不重播歷史舊請求、失敗採 2s→30s 指數退避）。偵測到新 `open` escalation 即以 `evaluate_content_completeness` 評估完整性後建立紀錄並推播手機（1–2 秒內跳出遮罩）；偵測到電腦端 `worker-chat` 先行回答（`state: "answered"`）即立刻轉 `already_resolved` 並廣播鎖定關閉手機卡片。觀察者**嚴格唯讀，絕不執行 `orca orchestration deny`／`approve` 或偽造 `--from`**。
- **Coordinator 接手執行（`relay_bridge.py`）**：Coordinator 收到 escalation 後呼叫 `relay_bridge.py forward`，透過 `source_approval_id` 跨路徑重用觀察者既有 `approval_ref`（`reused_existing: true`）：若 `status == "deny_requested"` 立即執行 `orca orchestration deny`＋`resolve --outcome denied`；若 `status == "allow_requested"` 立即執行 `orca orchestration approve`＋`resolve --outcome allowed`；若 `status == "pending"` 則啟動 `wait` 長輪詢等待手機操作（`action: "deny"`／`"allow"`／`"noop"`）。若觀察者看到 `outcome.by != "worker-chat"` 且紀錄已為 `deny_requested` 或 `allow_requested`，不會搶先改寫為 `already_resolved`，確保 coordinator 的 `/resolved(denied|allowed)` 正常完成終態廣播。

#### `POST /api/approvals/{approval_ref}/resolved` CAS 狀態守衛與 `allowed` 安全不變式

- **合法 `outcome`**：`"allowed"`、`"denied"`、`"already_resolved"`、`"delivery_failed"`、`"expired"`（其餘值一律回傳 HTTP `400 Bad Request`）。
- **關鍵安全不變式（禁止無授權偽造 `allowed`）**：
  - `outcome == "allowed"` **僅允許**從 `record.status == "allow_requested"` 轉入！若於 `pending` 或 `deny_requested` 狀態呼叫 `/resolved(outcome="allowed")`，後端一律拒絕回傳 **`409 Conflict`** 並寫入稽核 `event: "allow_blocked"`，嚴防未經手機合法 Allow 決定即偽造 `allowed` 紀錄。
- **狀態轉換守衛（Compare-And-Swap）**：
  1. 若目前狀態為 **`pending`**、**`deny_requested`** 或 **`allow_requested`**（且符合上述 `allowed` 不變式）：允許轉入該終態，設定 `resolved_at`、喚醒所有等待者、寫入稽核（`allowed` 寫 `event: "allowed"`、`denied` 寫 `event: "denied"`、`already_resolved` 寫 `event: "already_resolved"`、`expired` 寫 `event: "expired"`、`delivery_failed` 依原狀態寫 `event: "allow_failed"`／`"deny_failed"`／`"delivery_failed"`），並廣播 `approval_resolved`。回傳 `200 OK`（`idempotent: false`）。
  2. 若目前已處於**相同終態**（`record.outcome == outcome`）：冪等回傳 **`200 OK`**（`idempotent: true`、`notified_clients: 0`），**不覆蓋既有 `resolved_at`、不重複廣播 `approval_resolved`**。
  3. 若目前已處於**不同終態**（`record.outcome != outcome`）：拒絕覆寫，回傳 **`409 Conflict`**（`{"detail": "..."}`），保留既有終態不變。

### 13.3 `content_sha256` 規範化雜湊演算法（雙端強制一致）

為避免跨語言（Python／Dart）JSON 跳脫或鍵順序差異，並杜絕分隔符碰撞，`content_sha256` 必須依以下固定欄位順序與**位元組長度前綴 UTF-8 編碼**計算：

1. **固定欄位順序（共 6 欄，皆為字串；缺失不得通過，空字串視為 `""`）**：
   1. `source`
   2. `agent`
   3. `session_label`
   4. `kind`
   5. `title`
   6. `full_content`
2. **單一欄位編碼格式**：
   - 將該欄位字串以 **UTF-8（無 BOM、不更改換行字元）** 編碼為位元組序列 `b`。
   - 產出位元組片段：`<len(b) 的十進位 ASCII 字串> + ":" (0x3A) + b + "\n" (0x0A)`。
3. **串接與雜湊**：
   - 依序串接第 1 至第 6 欄之位元組片段，計算 **SHA-256**，輸出 **64 字元小寫十六進位字串**（`[0-9a-f]{64}`）。
4. **參考虛擬碼（Python / Dart 結果逐位元組完全一致）**：

```python
fields = [source, agent, session_label, kind, title, full_content]
buf = bytearray()
for value in fields:
    raw = value.encode("utf-8")
    buf.extend(f"{len(raw)}:".encode("ascii"))
    buf.extend(raw)
    buf.extend(b"\n")
content_sha256 = hashlib.sha256(buf).hexdigest()  # 64-char lowercase hex
```

5. **手機端強制驗證規範**：
   - Flutter Client 收到 `approval_request` 後，**必須立即以本地 SHA-256 演算法重算上述 6 欄位之雜湊值**，並與訊息內的 `content_sha256` 比對（不依賴第三方套件，可用純 Dart RFC 6234 實作）。
   - **驗證失敗時（雜湊不符或格式非 64 位小寫 hex）**：Client 必須立即**鎖死所有按鈕（包含 Deny）並顯示醒目紅色警示「內容完整性驗證失敗，已鎖定操作，請直接於電腦端確認」**，不可只依賴後端驗證。

### 13.4 WebSocket 訊息格式（`pc-agent` ↔ Client）

#### `approval_request`（Server → Client）

```json
{
  "type": "approval_request",
  "approval_ref": "7f3d2b90-8c1a-4f12-9a3b-1234567890ab",
  "source": "orca_worker",
  "agent": "antigravity",
  "session_label": "desk-console-worker",
  "kind": "command",
  "title": "Run adb install -r",
  "full_content": "adb install -r build/app/outputs/flutter-apk/app-debug.apk",
  "content_complete": true,
  "content_sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  "allowed_actions": ["allow", "deny"],
  "created_at": "2026-12-31T12:00:00Z",
  "expires_at": "2026-12-31T12:01:00Z",
  "server_now": "2026-12-31T12:00:00Z"
}
```

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `type` | string | 是 | 固定為 `"approval_request"` |
| `approval_ref` | string | 是 | Server 產生之不透明 32 hex（絕非 Orca 原始 `approval_id`） |
| `source` | string | 是 | 請求來源，固定 `"orca_worker"` |
| `agent` | string | 是 | Agent 類型（如 `"antigravity"`、`"codex"`） |
| `session_label` | string | 是 | 簡短工作階段／工作區顯示標籤（不含個人路徑） |
| `kind` | string | 是 | `"command"`、`"file_edit"` 或 `"other"` |
| `title` | string | 是 | 簡短標題摘要 |
| `full_content` | string | 是 | 完整待執行指令或變更內容（供手機完整捲動檢視） |
| `content_complete` | boolean | 是 | 經後端 `evaluate_content_completeness` 複驗之完整性旗標；若為 `false`，手機必須醒目標示「內容不完整」並鎖死 Allow |
| `content_sha256` | string | 是 | 依第 13.3 節規範計算之 64 位小寫十六進位 SHA-256 校驗碼 |
| `allowed_actions` | string[] | 是 | 僅當 `allow_enabled == true` 且 `kind in ("command", "file_edit")` 且 `content_complete == true` 時為 `["allow", "deny"]`；否則一律 `["deny"]` |
| `created_at` | string | 是 | 建立時間（ISO-8601 UTC） |
| `expires_at` | string | 是 | 逾時失效時間（ISO-8601 UTC） |
| `server_now` | string | 是 | Server 推送當下時間（ISO-8601 UTC），供 Client 計算無時鐘偏差之相對倒數 |

#### `approval_displayed`（Client → Server，僅限已驗證連線，排隊顯示計時啟動）

```json
{
  "type": "approval_displayed",
  "approval_ref": "7f3d2b908c1a4f129a3b1234567890ab"
}
```

- **用途**：當同時有多筆批核請求排隊時（建立新請求時已存在其他 `pending` 或 `deny_requested` 請求），排隊中的請求尚未立即進入單筆 TTL 倒數；當手機將該筆排隊請求切至前景顯示遮罩時，發送一次 `approval_displayed` 通知後端啟動倒數。
- **單次啟動與防濫用**：
  - 後端對處於排隊中（`displayed_activated == false`）的 `pending` 請求，**一次性**將到期時間重設為 `now + ttl_seconds`（不扣除排隊等待時間）並寫入稽核事件 `event: "displayed_activated"`；無須回覆額外 WS 訊息。
  - 若該筆已啟動顯示計時（`displayed_activated == true`）、狀態非 `pending` 或 `approval_ref` 不存在／格式無效，後端皆靜默視為 **no-op**，**嚴禁重複送出以無限展延 TTL**。
  - **排隊安全上限（Fail-Closed）**：尚未顯示的排隊請求仍受後端最大排隊上限 `max_queue_wait_seconds = ttl_seconds * 3`（預設 `180` 秒）保護；即使手機離線或未送出 `approval_displayed`，超時後仍自動轉為 `expired` 並寫稽核。

#### `approval_decision`（Client → Server，僅限已驗證連線）

```json
{
  "type": "approval_decision",
  "request_id": "550e8400-e29b-41d4-a716-446655440123",
  "approval_ref": "7f3d2b90-8c1a-4f12-9a3b-1234567890ab",
  "decision": "deny",
  "content_sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  "reason": "Denied from desk-console"
}
```

#### `approval_result`（Server → 請求端 Client）

```json
{
  "type": "approval_result",
  "request_id": "550e8400-e29b-41d4-a716-446655440123",
  "approval_ref": "7f3d2b90-8c1a-4f12-9a3b-1234567890ab",
  "ok": true,
  "outcome": "deny_requested",
  "message": "拒絕請求已送交電腦端執行，等待電腦端確認"
}
```

- `outcome` 枚舉值：
  - `"allow_requested"`：手機端合法允許請求已受理並轉交電腦端執行（中間態；尚未進入終態，不廣播 `approval_resolved`，待電腦端真正完成 `orca orchestration approve` 並呼叫 `/resolved(allowed)` 後才廣播最終結果）
  - `"deny_requested"`：手機端合法拒絕請求已受理並轉交電腦端執行（中間態；尚未進入終態，不廣播 `approval_resolved`，待電腦端真正完成 `orca orchestration deny` 並呼叫 `/resolved(denied)` 後才廣播最終結果）
  - `"allowed"`：已確認完成允許（終態，對應 `approval_resolved`，僅允許從 `allow_requested` 轉入）
  - `"denied"`：已確認完成拒絕（終態，對應 `approval_resolved`）
  - `"expired"`：請求已逾時失效，不可再批
  - `"already_resolved"`：請求已處於 `allow_requested`／`deny_requested` 或已在電腦端／其他連線處理完畢
  - `"allow_disabled"`：`allow_enabled == false`、內容不完整或類型不允許，強制拒收 Allow（寫稽核 `event: "allow_blocked"`）
  - `"invalid_hash"`：`content_sha256` 與原請求不符，拒收
  - `"delivery_failed"`：無法送達 coordinator／Orca，或 `allow_requested`／`deny_requested` 逾時未獲電腦端確認（fail-closed：絕不放行、絕不假裝已執行，請回電腦端處理）
  - `"unknown_ref"`：無效或不存在的 `approval_ref`

#### 兩階段誠實批核狀態機總覽（禁止假裝已執行）

1. **階段一（受理手機決定）**：手機送 `approval_decision { decision: "deny" | "allow", content_sha256 }` → 後端驗證資格、`content_sha256` 與 TTL 後由 `pending` 轉入中間態 **`deny_requested`** 或 **`allow_requested`**（`resolved_at = null`，到期延長至 `max(原到期, now + 60s)`），寫稽核 `event: "deny_requested"` 或 `"allow_requested"`，僅回覆請求端 `approval_result(ok=true, outcome="deny_requested"|"allow_requested")`，**不廣播 `approval_resolved`**，並立即喚醒 `GET /api/approvals/{ref}?wait=1`。
2. **階段二（電腦端真實執行並結案）**：Coordinator 以自身真實身分執行 `orca orchestration deny` 或 `approve` 後呼叫 `POST /api/approvals/{ref}/resolved`：
   - 允許成功 → `outcome: "allowed"`（**僅限原狀態為 `allow_requested`**）→ 轉終態 `allowed`、寫稽核 `event: "allowed"`、廣播 `approval_resolved(outcome="allowed")`。
   - 拒絕成功 → `outcome: "denied"` → 轉終態 `denied`、寫稽核 `event: "denied"`、廣播 `approval_resolved(outcome="denied")`。
   - 失敗（忙碌／額度不足／CLI 非 0／wait 異常）→ `outcome: "delivery_failed"` → 轉終態 `delivery_failed`、寫稽核 `event: "allow_failed"`／`"deny_failed"`／`"delivery_failed"`、廣播 `approval_resolved(outcome="delivery_failed")`。
   - 電腦端已先回答 → `outcome: "already_resolved"` → 轉終態 `already_resolved`、寫稽核 `event: "already_resolved"`、廣播 `approval_resolved(outcome="already_resolved")`。
   - TTL 逾時：`pending` 逾時 → `expired`（稽核 `expired`、廣播 `expired`）；`deny_requested`／`allow_requested` 進入後提供 60 秒執行緩衝窗（`max(原到期時間, now + 60s)`）防晚按競態，超過緩衝窗仍未完成 → `delivery_failed`（稽核 `deny_failed`／`allow_failed`、廣播 `delivery_failed`）。

#### 重連對帳欄位（`welcome.pending_approval_refs`）

- 驗證通過後下發的 `welcome` 訊息包含 `pending_approval_refs: string[]`，列出 Server 目前所有處於 `pending`、`deny_requested` 或 `allow_requested` 的 `approval_ref`。
- 手機端斷線重連收到 `welcome` 時，凡本機暫存中不在 `pending_approval_refs` 內的殘留批核卡片應立即鎖定為已結案狀態。
- Server 隨後補送之 `approval_request` **僅補送仍為 `pending` 者**，不將已處於 `deny_requested` 或 `allow_requested` 的請求重送成可再按的 `pending`。

#### `approval_resolved`（Server → 所有已驗證 Client 廣播）

```json
{
  "type": "approval_resolved",
  "approval_ref": "7f3d2b90-8c1a-4f12-9a3b-1234567890ab",
  "outcome": "expired",
  "resolved_at": "2026-12-31T12:01:00Z",
  "message": "Approval request expired; handle on PC"
}
```

### 13.5 失敗情境與 Fail-Closed 行為對照

| 失敗情境 | 後端行為 | 手機端顯示 | 是否可能誤放行 |
|---|---|---|---|
| 本機未授權程式呼叫 `/api/approvals*` | 無正確 `relay_token` 一律拒收 `401`（非 loopback 回 `403`） | 不受影響（絕不會收到偽造通知） | **不可能** |
| `pending` 請求超過 60 秒逾時 | 標記 `expired`、寫稽核 `expired`、廣播 `approval_resolved(expired)`、拒收後續決定並寫稽核 | 按鈕提前 3 秒鎖死，顯示「已逾時失效，請於電腦處理」 | **不可能**（退回電腦端） |
| `deny_requested` 逾時未獲電腦端確認 | 標記 `delivery_failed`、寫稽核 `deny_failed`、廣播 `approval_resolved(delivery_failed)`（絕不假裝已拒絕） | 顯示「電腦端未於時限內完成拒絕，請直接於電腦端處理」 | **不可能**（退回電腦端） |
| 同一筆請求被重複送出決定（含已為 `deny_requested`） | 立即拒收 `already_resolved`（或已過期回 `expired`）並寫入稽核紀錄 | 卡片維持鎖死，提示「此請求已處理完成」 | **不可能**（單次決定） |
| `/resolved` 重複或衝突呼叫 | 相同終態冪等回 `200`（不重播、不改 `resolved_at`）；不同終態回 `409 Conflict` 不覆寫 | 維持首次確認之終態 | **不可能**（CAS 鎖定） |
| 電腦端已先按 Allow/Deny | Coordinator 呼叫 `/resolved(already_resolved)` 廣播 `already_resolved` 並寫稽核 | 卡片鎖死並提示「已在電腦端處理」 | **不可能**（先答先贏） |
| 手機 WebSocket 斷線／重連 | 不做任何動作；重連時 `welcome.pending_approval_refs` 協助對帳並僅補送 `pending` | 斷線立即灰顯鎖死；重連後依 `pending_approval_refs` 鎖定已結案卡片 | **不可能** |
| 手機送出 `"allow"` | 後端強制拒收 `allow_disabled` 並寫入稽核 | 階段 A 介面不提供 Allow 按鈕 | **不可能** |
| Coordinator 離線、wait 異常或 `orca deny` 失敗 | 呼叫 `/resolved(delivery_failed)` 寫入稽核 `deny_failed` 並廣播 `delivery_failed` | 顯示「送回失敗，請至電腦確認（不會自動允許）」 | **不可能**（Orca 原生 fail-closed） |
| `content_sha256` 驗證失敗（手機端或後端） | 後端拒收 `invalid_hash` 並寫入稽核 | **手機端於收到時即驗證，失敗立刻鎖死按鈕並顯示警告** | **不可能** |

### 13.6 本機稽核紀錄（Audit Log）

- 儲存位置：`pc-agent/audit/approvals.jsonl`（已加入 `.gitignore` 並納入 push 前安全 preflight 掃描，**嚴禁進入 git**）。
- 寫入格式：每筆事件一行 UTF-8 JSON（append-only，涵蓋建立 `created`、排隊顯示啟動 `displayed_activated`、受理允許／拒絕請求 `allow_requested`／`deny_requested`、確認允許／拒絕 `allowed`／`denied`、執行失敗 `allow_failed`／`deny_failed`／`delivery_failed`、Allow 阻擋 `allow_blocked`、重複決定拒收 `already_resolved`、`invalid_hash` 拒收、逾時失效 `expired`、外部已處理 `already_resolved`），欄位包含：`timestamp`（ISO-8601 UTC）、`event`、`prev_status`、`status`、`approval_ref`、`source_approval_id`（選填，僅留存本機稽核不外送 WS）、`source`、`agent`、`dispatch_ref`、`kind`、`full_content`、`content_complete`、`content_sha256`、`decision`、`outcome`、`reason`、`message`、`client_ip`、`error_summary`。
- **嚴禁記錄與外洩**：`server.token`、`approvals.relay_token` 或任何帳號憑證嚴禁寫入稽核檔、狀態檔、日誌或 stdout/stderr（寫入前皆經 redact 防護）；`source_approval_id` 僅允許存在於本機 `approvals.jsonl` 與本機 `relay_bridge_state.json`，嚴禁送往手機端 WebSocket。

### 13.7 手機端 UI 規範（vivo Y27 橫屏 800×450–1280×720）

- **全螢幕批核覆蓋層**：不透明深色遮罩（**零 `BackdropFilter`、零新增依賴**），點擊背景不可誤關閉；收到新請求時暫停夜間調暗確保清晰可讀。
- **頂部資訊列**：顯示 `agent`、`session_label`、倒數進度條（剩餘 <=10 秒轉警示色）與待處理佇列徽章（如 `1 / 2`）。
- **中央完整內容區**：等寬字體搭配雙向 `SingleChildScrollView`，完整展示 `full_content`（不截斷、不造成 RenderFlex overflow）；若 `content_complete == false` 顯示醒目警語；若手機端 `content_sha256` 驗證失敗則立即鎖死所有按鈕並顯示完整性警告。
- **底部操作列（階段 B 方案 B2：受控條件式遠端 Allow 防誤觸）**：
  - **拒絕（Deny）按鈕**：單擊送出（緊急煞車優先），送出後顯示等待狀態直到收到 `approval_result`（`deny_requested`）與 `approval_resolved`（`denied`）。
  - **允許（Allow）按鈕（僅當 `"allow" in allowed_actions` 且 `content_complete == true` 且 `content_sha256` 驗簽通過）**：
    - **捲到底解鎖**：若內容可捲動，必須先捲動到底部檢視完整內容才解鎖 Allow 按鈕；不可捲動之短內容則直接解鎖。
    - **長按 1.5 秒確認**：必須持續長按 1.5 秒（附進度指示）才送出 `approval_decision(decision="allow")`，杜絕誤觸；送出後進入等待電腦端確認（`allow_requested`），收到 `approval_resolved(allowed)` 才顯示成功。
  - **Allow 鎖死條件**：當 `allowed_actions == ["deny"]`、`content_complete == false`、`allow_enabled == false`、雜湊失敗、過期、斷線或已處理時，強制隱藏或鎖死 Allow 按鈕並明確提示「此請求不允許遠端放行，請於電腦端確認」。

### 13.8 階段 A 驗收標準（實作完成必檢清單）

1. 手機端收到待批核通知全螢幕遮罩，且能雙向捲動檢視完整內容（含長指令／多行內容無 overflow）。
2. 手機端驗證 `content_sha256` 失敗時按鈕立即鎖死並顯示警告。
3. 手機按 Deny 後，電腦端中繼確實收到拒絕結果；重複送出決定直接拒收並寫入稽核。
4. 未帶正確 `relay_token` 呼叫本機 `/api/approvals*` 一律回 `401`（非 loopback 回 `403`）；`approval_ref` 具密碼學隨機不可猜測性。
5. 送出 `decision: "allow"` 時後端一律回 `allow_disabled` 並寫入稽核（階段 A 嚴禁開放 Allow）。
6. 逾時 60 秒自動失效、廣播鎖定，過期按鈕不可再批。
7. 本機稽核檔 `pc-agent/audit/approvals.jsonl` 逐筆完整紀錄所有事件（且不含任何 token）。
8. `pytest`、`flutter analyze`（0 issues）、`flutter test` 全過，並以 `adb install -r` 裝回 vivo Y27 完成實機驗收。
9. **Allow 功能開放與否，須待階段 A 實機驗收完成後由 Jun 再決定，嚴禁自行開啟。**

---

## 14. 安全規範（Security Rules）

1. **僅限區網（LAN Only）**：WebSocket 服務採用明文 `ws://`，僅設計用於受信任的家庭／辦公室私人區域網路。**嚴禁設定路由器 Port Forwarding 將 Port 8765 暴露至公開網際網路。**
2. **遠端存取方案**：日後若有跨網遠端控制需求，應透過 **Tailscale** 等點對點加密私人網路連線，不變更本協定格式。
3. **強制驗證與防洩漏**：配對 token 為必填（統一存放於 `config.yaml` 的 `server.token`），Server 採常數時間比對且不得將 token 寫入日誌或管理 API 回應；實際 `config.yaml` 與 `pc-agent/backups/` 備份檔絕不可提交至版本控制。
4. **白名單隔離**：Client 只能傳送 `action_id`，Server 僅依本機 `config.yaml` 白名單執行有限類型動作（`launch`、`url`、`folder`），杜絕任意指令執行風險。
5. **最小資訊揭露**：`welcome.buttons` 與 `buttons_updated.buttons` 僅下發顯示所需的 `id`、`label`、`icon`、`color`，不外洩電腦端檔案系統路徑、命令列參數或目標網址。
6. **管理介面僅限本機**：`/admin` 與 `/api/*` 具備修改白名單與瀏覽本機檔案能力，必須強制限制僅允許 loopback（`localhost` / `127.0.0.1` / `::1`）連入，區網其他裝置一律回傳 HTTP `403`。
7. **AI Session 嚴格唯讀與去敏**：`ai_sessions` 僅透過本機唯讀來源彙整狀態，絕不執行雲端 API 逆向工程，且嚴禁傳輸原始 prompt、對話內容、API 金鑰、token 或完整本機家目錄路徑。
