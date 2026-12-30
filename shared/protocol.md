# desk-console 通訊協定規格（Protocol v0.4）

> 狀態：正式實作規範（對應 M0＋M1＋M1.5＋M2，向下相容 v0.2 與 v0.3）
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

- **v0.4 向下相容 v0.2 與 v0.3**：
  - `hello.protocol_version` 為 `"0.2"`、`"0.3"` 或省略時，Server 仍允許連線並正常運作。
  - `welcome.theme` 與 `buttons_updated.theme` 為選配欄位；若未提供，Client 套用內建預設主題（`style: "dark_glass"`, `accent: "#38BDF8"`）。
  - 舊版 v0.2／v0.3 Client 若未實作 `buttons_updated`、`metrics` 或 `ai_sessions`，應依向前相容原則安全忽略，不可中斷連線。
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
        │◄── ai_sessions { sessions, note? } ─────┤ (每 5 秒或狀態變更推送；純唯讀)      │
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
  "app_version": "0.3.0",
  "protocol_version": "0.4"
}
```

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `type` | string | 是 | 固定為 `"hello"` |
| `token` | string | 是 | 與電腦端 `config.yaml` 中 `server.token` 相符的配對 token |
| `app_version` | string | 是 | Client App 版本字串（例如 `"0.3.0"`） |
| `protocol_version` | string | 否（接收端預設 `"0.2"`） | Client 支援的協定版本，v0.4 實作建議明確填寫 `"0.4"`（Server 仍相容 `"0.2"` 與 `"0.3"`） |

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
  "server_version": "0.3.0",
  "protocol_version": "0.4",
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
| `type` | string | 是 | 固定為 `"welcome"` |
| `ok` | boolean | 是 | 固定為 `true` |
| `server_version` | string | 是 | Server 版本字串（例如 `"0.3.0"`） |
| `protocol_version` | string | 是 | Server 使用的協定版本（`"0.4"`） |
| `buttons` | array | 是 | 按鈕顯示清單；順序即為 App 顯示順序（可為空陣列 `[]`） |
| `theme` | object | 否 | 選配主題物件（見第 3 節）；省略時 Client 採用預設 `dark_glass` / `#38BDF8` |

#### `buttons[]` 顯示元素結構（WebSocket 專用）

| 欄位 | 型別 | 必填 | 說明 |
|---|---|---|---|
| `id` | string | 是 | 按鈕唯一識別碼（對應 `action.action_id`） |
| `label` | string | 是 | 顯示於按鈕上的名稱 |
| `icon` | string | 是 | Emoji 或圖示代號字串（例如 `"🌐"`） |
| `color` | string | 是 | 十六進位底色碼（例如 `"#2563EB"`） |

> **安全規定**：`welcome.buttons` 與 `buttons_updated.buttons` **僅能包含顯示中繼資料**（`id`、`label`、`icon`、`color`）。Server **絕對不可**將本機執行檔路徑、命令列參數（`args`）、資料夾路徑、目標 URL（`target`）或 `token` 透過 WebSocket 傳給 Client。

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
| `buttons` | array | 是 | 完整的新按鈕顯示清單（結構與 `welcome.buttons` 相同，**僅含** `id`、`label`、`icon`、`color`） |
| `theme` | object | 否 | 更新後的主題設定（見第 3 節）；若省略則保留目前主題或預設主題 |

### Client 處理規範

- 收到 `buttons_updated` 後，Client 應在現有畫面上**原地更新** 4×3 按鈕格與主題樣式，**不可中斷 WebSocket 連線，也不可重載整頁造成明顯閃爍**。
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

- `pc-agent` **只允許**執行已定義於電腦端 `config.yaml` 的 `action_id`。
- MVP／M1.5 僅支援三種白名單動作類型：
  - `launch`：啟動指定本機執行檔（可搭配設定檔中預先定義的 `args` 字串陣列，以 `shell=False` 執行，不透過 shell 解析任意字串）。
  - `url`：以系統預設瀏覽器開啟設定檔中指定的 `http://` 或 `https://` 網址。
  - `folder`：以檔案總管開啟設定檔中指定的本機資料夾。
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

- 所有管理路由（`/admin`、`/admin/*`、`/api/buttons`、`/api/browse`）**僅允許 loopback 來源連線**（IPv4 `127.0.0.1`、IPv6 `::1` 或測試環境之 `testclient`／`localhost`）。
- 任何來自區網其他裝置或非 loopback IP 的請求，Server **必須拒絕並回傳 HTTP `403 Forbidden`**（不允許繞過或依賴可偽造的 `Host`／`X-Forwarded-For` 標頭放行）。
- **嚴禁洩漏 Token**：所有管理 HTTP API 回應皆**不可**包含 `token` 或 `server.token`；編輯器儲存設定時不得覆寫或清除既有 `server.token`。

### 9.2 端點總覽

| 方法 | 路徑 | 說明 |
|---|---|---|
| `GET` | `/admin`（及 `/admin/<asset>`） | 提供 `admin/` 靜態編輯器頁面（`index.html`、`styles.css`、`app.js`） |
| `GET` | `/api/buttons` | 讀取完整按鈕設定（含 `action`）、主題設定與目前連線手機數 |
| `PUT` | `/api/buttons` | 驗證、備份、原子寫入 `config.yaml`，並推播 `buttons_updated` |
| `GET` | `/api/browse?path=...&mode=file\|folder\|all` | 瀏覽本機磁碟、資料夾與檔案以挑選路徑 |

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

- **按鈕欄位規則**：
  - `id`：必填、去空白後不可為空、清單內不可重複。
  - `label`：必填、不可為空。
  - `icon`：字串（Emoji 或文字）。
  - `color`：十六進位色碼（如 `#2563EB`）。
  - `action.type`：僅限 `"launch"`、`"url"`、`"folder"`。
  - `action.target`：必填非空字串；若 `type` 為 `"url"`，必須為合法的 `http://` 或 `https://` 網址。
  - `action.args`：選配 `string[]`（僅 `launch` 使用，省略時視為 `[]`）。
- **寫入與同步流程**：
  1. 驗證失敗回傳 HTTP `400` 或 `422` 並附明確錯誤說明，不更動檔案。
  2. 針對 `launch`／`folder` 檢查目標路徑是否存在；若不存在**不阻擋儲存**，而是寫入回應的 `warnings` 陣列提示使用者。
  3. 保留既有 `server` 區塊（含 `server.token`，統一存於 `server.token`），寫入前先將舊版 `config.yaml` 備份至 `pc-agent/backups/`（檔名含時間戳，保留最近數份）。
  4. 採原子寫入（先寫入暫存檔再取代 `config.yaml`），避免半途失敗造成設定損毀。
  5. 更新記憶體中白名單執行器，並立即透過 WebSocket 向所有已驗證 Client 推播 `buttons_updated`。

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

## 11. 本機 AI Agent 唯讀狀態：`ai_sessions`（Server → Client — Package C Read-Only Status, v0.4）

> **Active in v0.4 — Strictly Read-Only（純唯讀監看）**
> 本節定義本機 AI 開發代理（如 Antigravity、Codex、Claude Code，透過 Orca CLI 或本機檔案系統偵測）的**唯讀**執行狀態推播。
> - **v0.4 嚴格限定為唯讀狀態顯示**：不包含任何 Allow／Deny 核准指令、不發送輸入至 Agent、不執行任何雲端 API 逆向工程。
> - **推播頻率**：只要有至少 1 個已驗證 WebSocket Client 連線，`pc-agent` 每 **5 秒**（或於狀態變更時）推播一次 `ai_sessions`；若本機未安裝 Orca 或任何 AI Agent，應安全回傳空陣列 `"sessions": []` 而不報錯。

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

- **嚴禁外洩敏感內容**：`ai_sessions` 透過區網 WebSocket 傳送時，**絕對不可**包含原始提示詞（prompt）、對話紀錄（chat transcripts）、助理回覆內容（assistant messages）、對話標題／預覽摘要、API 金鑰、OAuth／CSRF token、帳號電子郵件或任何包含使用者名稱之完整本機家目錄檔案路徑（例如 `C:\Users\...`）。
- **僅限白名單安全欄位**：Server 採集器必須以顯式白名單投影輸出欄位（`agent`、短 `workspace` basename、`state`、`last_activity_at`、`source`，以及選配之純數值本機 `quota`）。
- **純唯讀無控制面**：v0.4 協定不定義任何由 Client 發往 Server 的 AI Agent 操控或核准（Allow／Deny）訊息。

---

## 12. 安全規範（Security Rules）

1. **僅限區網（LAN Only）**：WebSocket 服務採用明文 `ws://`，僅設計用於受信任的家庭／辦公室私人區域網路。**嚴禁設定路由器 Port Forwarding 將 Port 8765 暴露至公開網際網路。**
2. **遠端存取方案**：日後若有跨網遠端控制需求，應透過 **Tailscale** 等點對點加密私人網路連線，不變更本協定格式。
3. **強制驗證與防洩漏**：配對 token 為必填（統一存放於 `config.yaml` 的 `server.token`），Server 採常數時間比對且不得將 token 寫入日誌或管理 API 回應；實際 `config.yaml` 與 `pc-agent/backups/` 備份檔絕不可提交至版本控制。
4. **白名單隔離**：Client 只能傳送 `action_id`，Server 僅依本機 `config.yaml` 白名單執行有限類型動作（`launch`、`url`、`folder`），杜絕任意指令執行風險。
5. **最小資訊揭露**：`welcome.buttons` 與 `buttons_updated.buttons` 僅下發顯示所需的 `id`、`label`、`icon`、`color`，不外洩電腦端檔案系統路徑、命令列參數或目標網址。
6. **管理介面僅限本機**：`/admin` 與 `/api/*` 具備修改白名單與瀏覽本機檔案能力，必須強制限制僅允許 loopback（`localhost` / `127.0.0.1` / `::1`）連入，區網其他裝置一律回傳 HTTP `403`。
7. **AI Session 嚴格唯讀與去敏**：`ai_sessions` 僅透過本機唯讀來源彙整狀態，絕不執行雲端 API 逆向工程，且嚴禁傳輸原始 prompt、對話內容、API 金鑰、token 或完整本機家目錄路徑。
