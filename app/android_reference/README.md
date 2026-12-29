# Android 原生橋接參考（`android_reference/`）

本資料夾提供 Android 端原生 `MainActivity.kt` 參考實作，實作 `MethodChannel("desk_console/device_control")`，負責：

- 橫放感測器鎖定（`SCREEN_ORIENTATION_SENSOR_LANDSCAPE`）
- 全螢幕沉浸模式（Android 11+ `WindowInsetsController` 與舊版相容 fallback，並於 `onWindowFocusChanged` 自動補套，避免 Funtouch OS 13 跳出系統列後不再隱藏）
- 前景螢幕常亮（`FLAG_KEEP_SCREEN_ON`）

> 註：刻意將檔案放在 `app/android_reference/` 而非 `app/android/`，避免與後續執行 `flutter create . --platforms=android` 產生檔案衝突或殘缺的 Gradle 骨架。

---

## 安裝 Flutter SDK 後的建立與驗證步驟

請於安裝完 Flutter SDK 與 Android SDK（確認 `flutter doctor` 通過）後，在專案的 `app/` 目錄執行：

### 1. 產生標準 Android 平台骨架

```powershell
cd app
flutter create . --platforms=android
```

（若想自訂套件名稱，可加上 `--org com.yourname`，預設會產生 `com.example.desk_console`。）

### 2. 套用原生 `MainActivity.kt`

1. 找到剛產生的 `MainActivity.kt`，預設路徑為：
   `app/android/app/src/main/kotlin/com/example/desk_console/MainActivity.kt`
2. 將 `app/android_reference/MainActivity.kt` 複製覆蓋該檔案。
3. 若步驟 1 使用了自訂 `--org`，請同步修改 `MainActivity.kt` 第一行的 `package ...` 使其與實際路徑一致。

### 3. 確認 `AndroidManifest.xml` 權限與方向設定（選配強化）

在 `app/android/app/src/main/AndroidManifest.xml` 中確認：

- 已包含網際網路權限（供區網 WebSocket 使用）：
  ```xml
  <uses-permission android:name="android.permission.INTERNET" />
  ```
- 若希望啟動畫面也直接以橫放顯示，可在 `<activity android:name=".MainActivity" ...>` 加上：
  ```xml
  android:screenOrientation="sensorLandscape"
  ```

### 4. 下載套件、靜態檢查與執行測試

```powershell
flutter pub get
flutter analyze
flutter test
```

### 5. 部署至 Android 手機（例如 vivo Y27 5G）

接上已開啟「USB 偵錯」的手機並執行：

```powershell
flutter run
```

> **Funtouch OS 提醒**：實機測試時，請於手機系統設定中將本 App 加入電池最佳化白名單並允許背景執行，避免長期放桌邊常亮時被系統回收。
