(() => {
  "use strict";

  const MAX_GRID_SLOTS = 12;
  const MAX_FOLDER_CHILDREN = 11;
  const DEFAULT_FOLDER_COLOR = "#0F766E";
  const DEFAULT_THEME = { style: "dark_glass", accent: "#38BDF8" };
  const HEX_COLOR_RE = /^#[0-9a-fA-F]{6}$/;
  const APP_PROTOCOL_URL_RE = /^[a-zA-Z][a-zA-Z0-9+.-]*:\/\/.+$/;
  const FORBIDDEN_URL_SCHEMES = new Set([
    "javascript",
    "vbscript",
    "data",
    "file",
    "about",
    "blob",
    "mailto"
  ]);
  const EXECUTABLE_EXTS = new Set([".exe", ".bat", ".cmd", ".com"]);
  const SHORTCUT_EXTS = new Set([".lnk", ".url"]);
  const ICON_IMAGE_FILENAME_RE = /^icon_[a-f0-9]{16}\.(png|jpg|webp)$/;
  const MAX_ICON_BYTES = 512 * 1024;
  const ALLOWED_ICON_MIME_TYPES = new Set(["image/png", "image/jpeg", "image/webp"]);
  const ALLOWED_ICON_EXTS = new Set([".png", ".jpg", ".jpeg", ".webp"]);

  const ACCENT_PRESETS = [
    { color: "#38BDF8", name: "天藍" },
    { color: "#60A5FA", name: "湛藍" },
    { color: "#A78BFA", name: "紫羅蘭" },
    { color: "#34D399", name: "翡翠綠" },
    { color: "#F472B6", name: "霓虹粉" },
    { color: "#FBBF24", name: "琥珀金" }
  ];

  const BUTTON_COLOR_PRESETS = [
    "#2563EB",
    "#0EA5E9",
    "#7C3AED",
    "#DB2777",
    "#DC2626",
    "#EA580C",
    "#D97706",
    "#16A34A",
    "#0D9488",
    "#334155"
  ];

  const EMOJI_PRESETS = [
    "🌐", "🧭", "🔎", "📧", "💬", "📢",
    "💻", "⌨️", "🖥️", "🛠️", "⚙️", "🧪",
    "📝", "📄", "📊", "📅", "📌", "📚",
    "📁", "📂", "🗂️", "💾", "📥", "☁️",
    "🎮", "🕹️", "🎧", "🎵", "🎬", "📺",
    "🎨", "📷", "✂️", "⚡", "🚀", "🔥",
    "🏠", "🔒", "⏱️", "🧮", "🤖", "🌟",
    "📦", "🧩", "📡", "🔋", "🎙️", "🛒"
  ];

  const ACTION_META = {
    launch: {
      badge: "程式",
      targetLabel: "程式或捷徑路徑",
      placeholder: "例如：C:\\Program Files\\App\\app.exe 或桌面 .lnk / .url 捷徑",
      help: "可直接貼上完整路徑，或點擊「瀏覽本機…」挑選 .exe、.lnk、.url（Steam 捷徑）或一般檔案。"
    },
    url: {
      badge: "網頁",
      targetLabel: "目標網址",
      placeholder: "例如：https://www.google.com 或 steam://rungameid/730",
      help: "支援 http://、https:// 網頁，以及安全的應用程式協定（例如 steam://、discord://、spotify://）。"
    },
    folder: {
      badge: "資料夾",
      targetLabel: "資料夾路徑",
      placeholder: "例如：D:\\Projects\\Documents",
      help: "可直接貼上資料夾路徑，或點擊「瀏覽本機…」挑選目錄。"
    }
  };

  const state = {
    buttons: [],
    theme: { ...DEFAULT_THEME },
    connectedClients: 0,
    activeFolderRef: null,
    selectedIndex: -1,
    selectedChildIndex: -1,
    editingActiveFolder: false,
    isDirty: false,
    isSaving: false,
    isUploadingIcon: false,
    tempUploadedIcons: new Set(),
    dragFromIndex: null,
    emojiPickerOpen: true,
    browse: {
      open: false,
      mode: "file",
      currentPath: "",
      parentPath: null,
      entries: [],
      selectedPath: "",
      loading: false
    }
  };

  const els = {
    connectionBadge: document.getElementById("connectionBadge"),
    connectionText: document.getElementById("connectionText"),
    dirtyBadge: document.getElementById("dirtyBadge"),
    reloadBtn: document.getElementById("reloadBtn"),
    saveBtn: document.getElementById("saveBtn"),
    bannerArea: document.getElementById("bannerArea"),

    themeStyleSelect: document.getElementById("themeStyleSelect"),
    themeAccentPicker: document.getElementById("themeAccentPicker"),
    themeAccentHex: document.getElementById("themeAccentHex"),
    accentPresets: document.getElementById("accentPresets"),

    previewTitle: document.getElementById("previewTitle"),
    previewHint: document.getElementById("previewHint"),
    slotCounter: document.getElementById("slotCounter"),
    topLevelToolbar: document.getElementById("topLevelToolbar"),
    addActionBtn: document.getElementById("addActionBtn"),
    addFolderBtn: document.getElementById("addFolderBtn"),
    folderToolbar: document.getElementById("folderToolbar"),
    breadcrumbRootBtn: document.getElementById("breadcrumbRootBtn"),
    breadcrumbFolderName: document.getElementById("breadcrumbFolderName"),
    backToRootBtn: document.getElementById("backToRootBtn"),
    editActiveFolderBtn: document.getElementById("editActiveFolderBtn"),
    addChildBtn: document.getElementById("addChildBtn"),
    folderLimitBadge: document.getElementById("folderLimitBadge"),
    phoneStatusTitle: document.getElementById("phoneStatusTitle"),
    previewThemeTag: document.getElementById("previewThemeTag"),
    phoneGridTag: document.getElementById("phoneGridTag"),
    buttonGrid: document.getElementById("buttonGrid"),
    previewFooterNote: document.getElementById("previewFooterNote"),

    inspectorTitle: document.getElementById("inspectorTitle"),
    inspectorSubtitle: document.getElementById("inspectorSubtitle"),
    inspectorQuickActions: document.getElementById("inspectorQuickActions"),
    movePrevBtn: document.getElementById("movePrevBtn"),
    moveNextBtn: document.getElementById("moveNextBtn"),
    inspectorEmpty: document.getElementById("inspectorEmpty"),
    inspectorEmptyTitle: document.getElementById("inspectorEmptyTitle"),
    inspectorEmptyDesc: document.getElementById("inspectorEmptyDesc"),
    emptyAddBtn: document.getElementById("emptyAddBtn"),
    emptyAddFolderBtn: document.getElementById("emptyAddFolderBtn"),
    inspectorForm: document.getElementById("inspectorForm"),

    btnIdLabel: document.getElementById("btnIdLabel"),
    btnIdInput: document.getElementById("btnIdInput"),
    btnIdError: document.getElementById("btnIdError"),
    btnIdHelp: document.getElementById("btnIdHelp"),
    btnLabelInput: document.getElementById("btnLabelInput"),
    btnLabelError: document.getElementById("btnLabelError"),
    btnIconInput: document.getElementById("btnIconInput"),
    iconPreviewBox: document.getElementById("iconPreviewBox"),
    toggleEmojiBtn: document.getElementById("toggleEmojiBtn"),
    emojiPicker: document.getElementById("emojiPicker"),
    iconImagePreviewBox: document.getElementById("iconImagePreviewBox"),
    iconImageMeta: document.getElementById("iconImageMeta"),
    iconImageFallbackHint: document.getElementById("iconImageFallbackHint"),
    iconImageFileInput: document.getElementById("iconImageFileInput"),
    uploadIconBtn: document.getElementById("uploadIconBtn"),
    removeIconImageBtn: document.getElementById("removeIconImageBtn"),
    iconImageError: document.getElementById("iconImageError"),
    btnColorLabel: document.getElementById("btnColorLabel"),
    btnColorPicker: document.getElementById("btnColorPicker"),
    btnColorHex: document.getElementById("btnColorHex"),
    buttonColorPresets: document.getElementById("buttonColorPresets"),

    folderInspectorBox: document.getElementById("folderInspectorBox"),
    folderChildCountText: document.getElementById("folderChildCountText"),
    enterFolderFromInspectorBtn: document.getElementById("enterFolderFromInspectorBtn"),
    folderChildPreviewList: document.getElementById("folderChildPreviewList"),

    actionOnlyFields: document.getElementById("actionOnlyFields"),
    actionTypeGroup: document.getElementById("actionTypeGroup"),
    targetLabel: document.getElementById("targetLabel"),
    btnTargetInput: document.getElementById("btnTargetInput"),
    btnTargetError: document.getElementById("btnTargetError"),
    targetHelpText: document.getElementById("targetHelpText"),
    browseBtn: document.getElementById("browseBtn"),
    launchArgsField: document.getElementById("launchArgsField"),
    btnArgsInput: document.getElementById("btnArgsInput"),
    deleteBtn: document.getElementById("deleteBtn"),

    browseModal: document.getElementById("browseModal"),
    browseModalTitle: document.getElementById("browseModalTitle"),
    browseModalHint: document.getElementById("browseModalHint"),
    browseCloseBtn: document.getElementById("browseCloseBtn"),
    browseRootBtn: document.getElementById("browseRootBtn"),
    browseUpBtn: document.getElementById("browseUpBtn"),
    browsePathForm: document.getElementById("browsePathForm"),
    browsePathInput: document.getElementById("browsePathInput"),
    browseFilterInput: document.getElementById("browseFilterInput"),
    browseCountText: document.getElementById("browseCountText"),
    browseErrorBanner: document.getElementById("browseErrorBanner"),
    browseErrorText: document.getElementById("browseErrorText"),
    browseRecoverRootBtn: document.getElementById("browseRecoverRootBtn"),
    browseList: document.getElementById("browseList"),
    browseSelectedPreview: document.getElementById("browseSelectedPreview"),
    browseCancelBtn: document.getElementById("browseCancelBtn"),
    browseConfirmBtn: document.getElementById("browseConfirmBtn"),

    toastContainer: document.getElementById("toastContainer")
  };

  /* ---------------- Color & Data Normalization Helpers ---------------- */

  function sanitizeHexColor(value, fallback) {
    if (typeof value === "string") {
      const trimmed = value.trim();
      if (HEX_COLOR_RE.test(trimmed)) {
        return trimmed.toUpperCase();
      }
    }
    return fallback;
  }

  function hexToRgbString(hex) {
    const clean = sanitizeHexColor(hex, DEFAULT_THEME.accent).slice(1);
    const r = parseInt(clean.slice(0, 2), 16);
    const g = parseInt(clean.slice(2, 4), 16);
    const b = parseInt(clean.slice(4, 6), 16);
    return `${r}, ${g}, ${b}`;
  }

  function hexToRgba(hex, alpha) {
    return `rgba(${hexToRgbString(hex)}, ${alpha})`;
  }

  function isFolderItem(item) {
    return Boolean(item && item.kind === "folder");
  }

  function normalizeIconImage(raw) {
    if (typeof raw === "string") {
      const trimmed = raw.trim();
      if (trimmed.length > 0) {
        return trimmed;
      }
    }
    return null;
  }

  function isValidIconImageFilename(filename) {
    return typeof filename === "string" && ICON_IMAGE_FILENAME_RE.test(filename);
  }

  function getIconImageUrl(filename) {
    return isValidIconImageFilename(filename) ? `/icons/${filename}` : null;
  }

  function getFallbackEmoji(item) {
    if (item && typeof item.icon === "string" && item.icon.trim()) {
      return item.icon;
    }
    return isFolderItem(item) ? "📁" : "✨";
  }

  function formatFileSize(bytes) {
    if (!Number.isFinite(bytes) || bytes < 0) {
      return "0 B";
    }
    if (bytes >= 1024 * 1024) {
      return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
    }
    if (bytes >= 1024) {
      return `${Math.round(bytes / 1024)} KB`;
    }
    return `${bytes} B`;
  }

  function isIconReferencedAnywhere(filename) {
    if (!filename) {
      return false;
    }
    for (const item of state.buttons) {
      if (item.icon_image === filename) {
        return true;
      }
      if (isFolderItem(item) && Array.isArray(item.children)) {
        for (const child of item.children) {
          if (child.icon_image === filename) {
            return true;
          }
        }
      }
    }
    return false;
  }

  function cleanupTempIconIfUnused(filename) {
    if (!filename || !state.tempUploadedIcons.has(filename)) {
      return;
    }
    if (isIconReferencedAnywhere(filename)) {
      return;
    }
    state.tempUploadedIcons.delete(filename);
    if (!isValidIconImageFilename(filename)) {
      return;
    }
    fetch(`/api/icons/${encodeURIComponent(filename)}`, {
      method: "DELETE",
      headers: { Accept: "application/json" }
    }).catch(() => {
      // Polite cleanup: ignore network or 409/404 errors without interrupting user flow.
    });
  }

  function cleanupUnusedTempIcons() {
    for (const filename of Array.from(state.tempUploadedIcons)) {
      cleanupTempIconIfUnused(filename);
    }
  }

  function renderSlotVisual(iconEl, item) {
    iconEl.textContent = "";
    const url = getIconImageUrl(item?.icon_image);
    if (url) {
      iconEl.classList.add("has-custom-image");
      const img = document.createElement("img");
      img.className = "slot-icon-img";
      img.src = url;
      img.alt = "";
      img.draggable = false;
      img.addEventListener("error", () => {
        iconEl.classList.remove("has-custom-image");
        iconEl.textContent = getFallbackEmoji(item);
      });
      iconEl.appendChild(img);
    } else {
      iconEl.classList.remove("has-custom-image");
      iconEl.textContent = getFallbackEmoji(item);
    }
  }

  function normalizeActionButton(raw, index, fallbackPrefix = "btn") {
    const actionObj =
      raw && typeof raw.action === "object" && raw.action !== null ? raw.action : raw || {};
    const rawType = typeof actionObj.type === "string" ? actionObj.type.trim() : "launch";
    const type = ACTION_META[rawType] ? rawType : "launch";

    let target = "";
    let args = [];

    if (Array.isArray(actionObj.target)) {
      const parts = actionObj.target.map((x) => String(x)).filter((x) => x.length > 0);
      target = parts[0] || "";
      args = parts.slice(1);
    } else if (typeof actionObj.target === "string") {
      target = actionObj.target;
    }

    if (Array.isArray(actionObj.args)) {
      args = actionObj.args.map((x) => String(x));
    }

    return {
      id: typeof raw?.id === "string" ? raw.id : `${fallbackPrefix}_${index + 1}`,
      kind: "action",
      label: typeof raw?.label === "string" ? raw.label : `按鈕 ${index + 1}`,
      icon: typeof raw?.icon === "string" && raw.icon.trim() ? raw.icon : "🚀",
      icon_image: normalizeIconImage(raw?.icon_image),
      color: sanitizeHexColor(raw?.color, "#2563EB"),
      action: {
        type,
        target,
        args: type === "launch" ? args : []
      }
    };
  }

  function normalizeTopLevelItem(raw, index) {
    const rawKind =
      typeof raw?.kind === "string" && raw.kind.trim() ? raw.kind.trim().toLowerCase() : "action";

    if (rawKind === "folder") {
      const rawChildren = Array.isArray(raw?.children) ? raw.children : [];
      const children = rawChildren.map((child, childIdx) =>
        normalizeActionButton(child, childIdx, "child")
      );
      return {
        id: typeof raw?.id === "string" ? raw.id : `folder_${index + 1}`,
        kind: "folder",
        label: typeof raw?.label === "string" ? raw.label : `資料夾 ${index + 1}`,
        icon: typeof raw?.icon === "string" && raw.icon.trim() ? raw.icon : "📁",
        icon_image: normalizeIconImage(raw?.icon_image),
        color: sanitizeHexColor(raw?.color, DEFAULT_FOLDER_COLOR),
        children
      };
    }

    return normalizeActionButton(raw, index, "btn");
  }

  function normalizeTheme(rawTheme) {
    const style =
      rawTheme && typeof rawTheme.style === "string" && rawTheme.style.trim()
        ? rawTheme.style.trim()
        : DEFAULT_THEME.style;
    const accent = sanitizeHexColor(rawTheme?.accent, DEFAULT_THEME.accent);
    return { style, accent };
  }

  /* ---------------- Navigation & Selection Helpers ---------------- */

  function getActiveFolder() {
    if (
      state.activeFolderRef &&
      isFolderItem(state.activeFolderRef) &&
      state.buttons.includes(state.activeFolderRef)
    ) {
      return state.activeFolderRef;
    }
    state.activeFolderRef = null;
    state.selectedChildIndex = -1;
    state.editingActiveFolder = false;
    return null;
  }

  function getActiveFolderIndex() {
    const folder = getActiveFolder();
    return folder ? state.buttons.indexOf(folder) : -1;
  }

  function getCurrentSelection() {
    const activeFolder = getActiveFolder();
    if (activeFolder) {
      if (state.editingActiveFolder) {
        return {
          item: activeFolder,
          scope: "active-folder",
          index: state.buttons.indexOf(activeFolder),
          parentFolder: null
        };
      }
      if (
        state.selectedChildIndex >= 0 &&
        state.selectedChildIndex < activeFolder.children.length
      ) {
        return {
          item: activeFolder.children[state.selectedChildIndex],
          scope: "child",
          index: state.selectedChildIndex,
          parentFolder: activeFolder
        };
      }
      return {
        item: null,
        scope: "folder-empty",
        index: -1,
        parentFolder: activeFolder
      };
    }

    if (state.selectedIndex >= 0 && state.selectedIndex < state.buttons.length) {
      return {
        item: state.buttons[state.selectedIndex],
        scope: "top",
        index: state.selectedIndex,
        parentFolder: null
      };
    }
    return {
      item: null,
      scope: "top-empty",
      index: -1,
      parentFolder: null
    };
  }

  function getSelectedItem() {
    return getCurrentSelection().item;
  }

  function enterFolder(folder, initialChildIndex = null) {
    if (!isFolderItem(folder) || !state.buttons.includes(folder)) {
      return;
    }
    state.activeFolderRef = folder;
    state.editingActiveFolder = false;
    state.dragFromIndex = null;
    if (
      typeof initialChildIndex === "number" &&
      initialChildIndex >= 0 &&
      initialChildIndex < folder.children.length
    ) {
      state.selectedChildIndex = initialChildIndex;
    } else {
      state.selectedChildIndex = folder.children.length > 0 ? 0 : -1;
    }
    renderGrid();
    renderInspector();
  }

  function exitFolder() {
    const folderIdx = getActiveFolderIndex();
    state.activeFolderRef = null;
    state.editingActiveFolder = false;
    state.selectedChildIndex = -1;
    state.dragFromIndex = null;
    if (folderIdx >= 0) {
      state.selectedIndex = folderIdx;
    } else if (state.selectedIndex >= state.buttons.length) {
      state.selectedIndex = state.buttons.length - 1;
    }
    renderGrid();
    renderInspector();
  }

  /* ---------------- Global Unique ID Helpers ---------------- */

  function collectAllIdEntries() {
    const entries = [];
    for (let i = 0; i < state.buttons.length; i += 1) {
      const item = state.buttons[i];
      const itemName = item.label || item.id || `第 ${i + 1} 格`;
      entries.push({
        item,
        id: (item.id || "").trim(),
        locationLabel: isFolderItem(item)
          ? `頂層資料夾「${itemName}」`
          : `頂層按鈕「${itemName}」`
      });
      if (isFolderItem(item) && Array.isArray(item.children)) {
        const folderName = item.label || item.id || `資料夾 ${i + 1}`;
        for (let c = 0; c < item.children.length; c += 1) {
          const child = item.children[c];
          const childName = child.label || child.id || `第 ${c + 1} 格`;
          entries.push({
            item: child,
            id: (child.id || "").trim(),
            locationLabel: `資料夾「${folderName}」內的「${childName}」`
          });
        }
      }
    }
    return entries;
  }

  function generateUniqueId(prefix = "btn") {
    const existing = new Set(collectAllIdEntries().map((entry) => entry.id));
    let n = 1;
    while (existing.has(`${prefix}_${n}`)) {
      n += 1;
    }
    return `${prefix}_${n}`;
  }

  /* ---------------- UI Status, Banners & Theme ---------------- */

  function setDirty(dirty) {
    state.isDirty = Boolean(dirty);
    els.dirtyBadge.classList.toggle("hidden", !state.isDirty);
  }

  function showToast(message, variant = "info") {
    const toast = document.createElement("div");
    toast.className = `toast toast-${variant}`;
    toast.textContent = message;
    els.toastContainer.appendChild(toast);
    window.setTimeout(() => {
      toast.remove();
    }, 4200);
  }

  function clearBanners() {
    els.bannerArea.textContent = "";
    els.bannerArea.classList.add("hidden");
  }

  function showBanner(title, items, variant = "warning") {
    const banner = document.createElement("div");
    banner.className = `banner banner-${variant}`;

    const content = document.createElement("div");
    content.className = "banner-content";

    const strong = document.createElement("strong");
    strong.textContent = title;
    content.appendChild(strong);

    if (Array.isArray(items) && items.length > 0) {
      const ul = document.createElement("ul");
      for (const item of items) {
        const li = document.createElement("li");
        li.textContent = String(item);
        ul.appendChild(li);
      }
      content.appendChild(ul);
    }

    const dismissBtn = document.createElement("button");
    dismissBtn.type = "button";
    dismissBtn.className = "banner-dismiss";
    dismissBtn.setAttribute("aria-label", "關閉提示");
    dismissBtn.textContent = "✕";
    dismissBtn.addEventListener("click", () => {
      banner.remove();
      if (els.bannerArea.children.length === 0) {
        els.bannerArea.classList.add("hidden");
      }
    });

    banner.appendChild(content);
    banner.appendChild(dismissBtn);
    els.bannerArea.appendChild(banner);
    els.bannerArea.classList.remove("hidden");
  }

  function updateConnectionStatus(count, isError = false, errorText = "") {
    els.connectionBadge.classList.remove("status-online", "status-idle", "status-error");
    if (isError) {
      els.connectionBadge.classList.add("status-error");
      els.connectionText.textContent = errorText || "無法連線至 pc-agent";
      return;
    }
    state.connectedClients = Number.isFinite(count) ? Math.max(0, Math.floor(count)) : 0;
    if (state.connectedClients > 0) {
      els.connectionBadge.classList.add("status-online");
      els.connectionText.textContent = `已連線 ${state.connectedClients} 台手機`;
    } else {
      els.connectionBadge.classList.add("status-idle");
      els.connectionText.textContent = "目前無手機連線（0 台）";
    }
  }

  function ensureThemeStyleOption(styleValue) {
    const exists = Array.from(els.themeStyleSelect.options).some((opt) => opt.value === styleValue);
    if (!exists && styleValue) {
      const opt = document.createElement("option");
      opt.value = styleValue;
      opt.textContent = `自訂風格 (${styleValue})`;
      els.themeStyleSelect.appendChild(opt);
    }
  }

  function applyThemeToDocument() {
    const accent = sanitizeHexColor(state.theme.accent, DEFAULT_THEME.accent);
    document.documentElement.style.setProperty("--accent", accent);
    document.documentElement.style.setProperty("--accent-rgb", hexToRgbString(accent));

    ensureThemeStyleOption(state.theme.style);
    els.themeStyleSelect.value = state.theme.style;
    els.themeAccentPicker.value = accent;
    if (document.activeElement !== els.themeAccentHex) {
      els.themeAccentHex.value = accent;
    }
    els.previewThemeTag.textContent =
      state.theme.style === "dark_glass" ? "Dark Glass" : state.theme.style;

    for (const btn of els.accentPresets.querySelectorAll(".swatch-btn")) {
      btn.classList.toggle("active", btn.dataset.color === accent);
    }
  }

  /* ---------------- Create & Reorder Operations ---------------- */

  function createNewTopLevelActionButton() {
    if (getActiveFolder()) {
      createNewChildButton();
      return;
    }
    const newBtn = {
      id: generateUniqueId("btn"),
      kind: "action",
      label: "新按鈕",
      icon: "🚀",
      icon_image: null,
      color: BUTTON_COLOR_PRESETS[state.buttons.length % BUTTON_COLOR_PRESETS.length],
      action: {
        type: "launch",
        target: "",
        args: []
      }
    };
    state.buttons.push(newBtn);
    state.selectedIndex = state.buttons.length - 1;
    setDirty(true);
    renderGrid();
    renderInspector();
    els.btnLabelInput.focus();
    els.btnLabelInput.select();
  }

  function createNewFolder() {
    if (getActiveFolder()) {
      showToast("資料夾深度限一層，無法在資料夾內再建立資料夾", "error");
      return;
    }
    const newFolder = {
      id: generateUniqueId("folder"),
      kind: "folder",
      label: "新資料夾",
      icon: "📁",
      icon_image: null,
      color: DEFAULT_FOLDER_COLOR,
      children: []
    };
    state.buttons.push(newFolder);
    state.selectedIndex = state.buttons.length - 1;
    setDirty(true);
    renderGrid();
    renderInspector();
    els.btnLabelInput.focus();
    els.btnLabelInput.select();
  }

  function createNewChildButton() {
    const folder = getActiveFolder();
    if (!folder) {
      createNewTopLevelActionButton();
      return;
    }
    if (folder.children.length >= MAX_FOLDER_CHILDREN) {
      showToast(`資料夾子按鈕已達上限（${MAX_FOLDER_CHILDREN} 顆），第 12 格固定為上一頁返回鍵`, "error");
      return;
    }
    const newChild = {
      id: generateUniqueId("btn"),
      kind: "action",
      label: "新按鈕",
      icon: "🚀",
      icon_image: null,
      color: BUTTON_COLOR_PRESETS[folder.children.length % BUTTON_COLOR_PRESETS.length],
      action: {
        type: "launch",
        target: "",
        args: []
      }
    };
    folder.children.push(newChild);
    state.editingActiveFolder = false;
    state.selectedChildIndex = folder.children.length - 1;
    setDirty(true);
    renderGrid();
    renderInspector();
    els.btnLabelInput.focus();
    els.btnLabelInput.select();
  }

  function reorderTopLevel(fromIndex, toIndex) {
    if (
      fromIndex === null ||
      fromIndex < 0 ||
      fromIndex >= state.buttons.length ||
      toIndex < 0
    ) {
      return;
    }
    const clampedTarget = Math.min(toIndex, state.buttons.length - 1);
    if (fromIndex === clampedTarget) {
      return;
    }
    const selectedRef = state.selectedIndex >= 0 ? state.buttons[state.selectedIndex] : null;
    const [moved] = state.buttons.splice(fromIndex, 1);
    state.buttons.splice(clampedTarget, 0, moved);
    state.selectedIndex = selectedRef ? state.buttons.indexOf(selectedRef) : clampedTarget;
    setDirty(true);
    renderGrid();
    renderInspector();
  }

  function reorderChild(fromIndex, toIndex) {
    const folder = getActiveFolder();
    if (!folder) {
      return;
    }
    const children = folder.children;
    if (
      fromIndex === null ||
      fromIndex < 0 ||
      fromIndex >= children.length ||
      toIndex < 0
    ) {
      return;
    }
    const clampedTarget = Math.min(toIndex, children.length - 1);
    if (fromIndex === clampedTarget) {
      return;
    }
    const selectedRef =
      !state.editingActiveFolder && state.selectedChildIndex >= 0
        ? children[state.selectedChildIndex]
        : null;
    const [moved] = children.splice(fromIndex, 1);
    children.splice(clampedTarget, 0, moved);
    if (selectedRef) {
      state.selectedChildIndex = children.indexOf(selectedRef);
    }
    setDirty(true);
    renderGrid();
    renderInspector();
  }

  /* ---------------- 4x3 Phone Preview Grid Rendering ---------------- */

  function clearDragHighlight() {
    for (const el of els.buttonGrid.querySelectorAll(".drag-over")) {
      el.classList.remove("drag-over");
    }
  }

  function attachDropHandlers(slot, targetIndex, onReorder) {
    slot.addEventListener("dragover", (event) => {
      if (state.dragFromIndex === null) {
        return;
      }
      event.preventDefault();
      if (event.dataTransfer) {
        event.dataTransfer.dropEffect = "move";
      }
      if (state.dragFromIndex !== targetIndex) {
        slot.classList.add("drag-over");
      }
    });

    slot.addEventListener("dragleave", () => {
      slot.classList.remove("drag-over");
    });

    slot.addEventListener("drop", (event) => {
      event.preventDefault();
      clearDragHighlight();
      if (state.dragFromIndex !== null) {
        onReorder(state.dragFromIndex, targetIndex);
        state.dragFromIndex = null;
      }
    });
  }

  function buildActionSlot(btn, index, isSelected, onSelect, onReorder, isOverflow = false) {
    const slot = document.createElement("div");
    slot.setAttribute("role", "listitem");
    slot.dataset.slotIndex = String(index);
    slot.className = "grid-slot occupied";
    if (isSelected) {
      slot.classList.add("selected");
    }
    if (isOverflow) {
      slot.classList.add("overflow-slot");
    }
    slot.draggable = true;
    slot.tabIndex = 0;
    slot.title = isOverflow
      ? `${btn.label || btn.id}（超出 11 顆上限，請刪除此項目）`
      : `${btn.label || btn.id}（點擊編輯、拖曳排序）`;

    const safeColor = sanitizeHexColor(btn.color, "#2563EB");
    slot.style.setProperty("--card-tint", hexToRgba(safeColor, 0.32));
    slot.style.setProperty("--card-glow", hexToRgba(safeColor, 0.45));

    const idxEl = document.createElement("span");
    idxEl.className = "slot-index";
    idxEl.textContent = String(index + 1);

    const typeBadge = document.createElement("span");
    typeBadge.className = "slot-type-badge";
    typeBadge.textContent = isOverflow
      ? "超出上限"
      : (ACTION_META[btn.action?.type] || ACTION_META.launch).badge;

    const iconEl = document.createElement("div");
    iconEl.className = "slot-icon";
    renderSlotVisual(iconEl, btn);

    const labelEl = document.createElement("div");
    labelEl.className = "slot-label";
    labelEl.textContent = btn.label || "(未命名)";

    slot.append(idxEl, typeBadge, iconEl, labelEl);

    slot.addEventListener("click", onSelect);
    slot.addEventListener("keydown", (event) => {
      if (event.key === "Enter" || event.key === " ") {
        event.preventDefault();
        onSelect();
      }
    });

    slot.addEventListener("dragstart", (event) => {
      state.dragFromIndex = index;
      slot.classList.add("dragging");
      if (event.dataTransfer) {
        event.dataTransfer.effectAllowed = "move";
        event.dataTransfer.setData("text/plain", String(index));
      }
    });

    slot.addEventListener("dragend", () => {
      state.dragFromIndex = null;
      slot.classList.remove("dragging");
      clearDragHighlight();
    });

    attachDropHandlers(slot, index, onReorder);
    return slot;
  }

  function buildFolderSlot(folder, index, isSelected) {
    const slot = document.createElement("div");
    slot.setAttribute("role", "listitem");
    slot.dataset.slotIndex = String(index);
    slot.className = "grid-slot occupied folder-card";
    if (isSelected) {
      slot.classList.add("selected");
    }
    slot.draggable = true;
    slot.tabIndex = 0;
    const childCount = Array.isArray(folder.children) ? folder.children.length : 0;
    slot.title = `${folder.label || folder.id}（資料夾 ${childCount}/${MAX_FOLDER_CHILDREN}；點擊編輯屬性，雙擊或按「進入」管理子按鈕）`;

    const safeColor = sanitizeHexColor(folder.color, DEFAULT_FOLDER_COLOR);
    slot.style.setProperty("--card-tint", hexToRgba(safeColor, 0.36));
    slot.style.setProperty("--card-glow", hexToRgba(safeColor, 0.48));
    slot.style.setProperty("--card-accent", safeColor);

    const idxEl = document.createElement("span");
    idxEl.className = "slot-index";
    idxEl.textContent = String(index + 1);

    const folderBadge = document.createElement("span");
    folderBadge.className = "slot-folder-badge";
    folderBadge.textContent = `📁 ${childCount}/${MAX_FOLDER_CHILDREN}`;

    const iconEl = document.createElement("div");
    iconEl.className = "slot-icon";
    renderSlotVisual(iconEl, folder);

    const labelEl = document.createElement("div");
    labelEl.className = "slot-label";
    labelEl.textContent = folder.label || "(未命名資料夾)";

    const enterBtn = document.createElement("button");
    enterBtn.type = "button";
    enterBtn.className = "slot-enter-btn";
    enterBtn.textContent = "進入 ▸";
    enterBtn.title = `進入資料夾「${folder.label || folder.id}」`;
    enterBtn.addEventListener("click", (event) => {
      event.stopPropagation();
      enterFolder(folder);
    });

    slot.append(idxEl, folderBadge, iconEl, labelEl, enterBtn);

    slot.addEventListener("click", () => {
      state.selectedIndex = index;
      renderGrid();
      renderInspector();
    });

    slot.addEventListener("dblclick", () => {
      enterFolder(folder);
    });

    slot.addEventListener("keydown", (event) => {
      if (event.key === "Enter" || event.key === " ") {
        event.preventDefault();
        state.selectedIndex = index;
        renderGrid();
        renderInspector();
      }
    });

    slot.addEventListener("dragstart", (event) => {
      state.dragFromIndex = index;
      slot.classList.add("dragging");
      if (event.dataTransfer) {
        event.dataTransfer.effectAllowed = "move";
        event.dataTransfer.setData("text/plain", String(index));
      }
    });

    slot.addEventListener("dragend", () => {
      state.dragFromIndex = null;
      slot.classList.remove("dragging");
      clearDragHighlight();
    });

    attachDropHandlers(slot, index, reorderTopLevel);
    return slot;
  }

  function buildEmptySlot(index, labelText, onAdd, onReorder) {
    const slot = document.createElement("div");
    slot.setAttribute("role", "listitem");
    slot.dataset.slotIndex = String(index);
    slot.className = "grid-slot empty";
    slot.tabIndex = 0;
    slot.title = labelText;

    const plusEl = document.createElement("div");
    plusEl.className = "slot-add-plus";
    plusEl.textContent = "＋";

    const addTextEl = document.createElement("div");
    addTextEl.className = "slot-add-text";
    addTextEl.textContent = labelText;

    slot.append(plusEl, addTextEl);

    slot.addEventListener("click", onAdd);
    slot.addEventListener("keydown", (event) => {
      if (event.key === "Enter" || event.key === " ") {
        event.preventDefault();
        onAdd();
      }
    });

    attachDropHandlers(slot, index, onReorder);
    return slot;
  }

  function buildFixedBackSlot() {
    const slot = document.createElement("div");
    slot.setAttribute("role", "button");
    slot.className = "grid-slot back-slot";
    slot.draggable = false;
    slot.tabIndex = 0;
    slot.title = "返回頂層主頁面（第 12 格固定為上一頁，不可拖曳）";

    const idxEl = document.createElement("span");
    idxEl.className = "slot-index";
    idxEl.textContent = String(MAX_GRID_SLOTS);

    const badgeEl = document.createElement("span");
    badgeEl.className = "slot-back-badge";
    badgeEl.textContent = "固定";

    const iconEl = document.createElement("div");
    iconEl.className = "slot-icon";
    iconEl.textContent = "↩️";

    const labelEl = document.createElement("div");
    labelEl.className = "slot-label";
    labelEl.textContent = "上一頁";

    const subEl = document.createElement("div");
    subEl.className = "slot-back-sub";
    subEl.textContent = "返回頂層";

    slot.append(idxEl, badgeEl, iconEl, labelEl, subEl);

    slot.addEventListener("click", () => exitFolder());
    slot.addEventListener("keydown", (event) => {
      if (event.key === "Enter" || event.key === " ") {
        event.preventDefault();
        exitFolder();
      }
    });

    return slot;
  }

  function renderTopLevelGrid() {
    els.previewTitle.textContent = "手機預覽（4×3 橫放）";
    els.previewHint.textContent = "點擊格子編輯或新增；拖曳卡片可調整順序，雙擊資料夾或點「進入」管理子按鈕";
    els.topLevelToolbar.classList.remove("hidden");
    els.folderToolbar.classList.add("hidden");

    const totalSlots = Math.max(MAX_GRID_SLOTS, state.buttons.length);
    els.slotCounter.textContent = `${state.buttons.length} / ${MAX_GRID_SLOTS} 格`;
    els.slotCounter.classList.remove("counter-full");
    els.phoneStatusTitle.textContent = "DeskConsole";
    els.phoneGridTag.textContent = "4×3";
    els.previewFooterNote.textContent =
      "僅限本機（localhost）編輯，儲存後自動備份設定並即時推播至已連線手機。";

    for (let i = 0; i < totalSlots; i += 1) {
      const item = state.buttons[i];
      if (!item) {
        els.buttonGrid.appendChild(
          buildEmptySlot(i, "新增按鈕", createNewTopLevelActionButton, reorderTopLevel)
        );
      } else if (isFolderItem(item)) {
        els.buttonGrid.appendChild(buildFolderSlot(item, i, i === state.selectedIndex));
      } else {
        els.buttonGrid.appendChild(
          buildActionSlot(
            item,
            i,
            i === state.selectedIndex,
            () => {
              state.selectedIndex = i;
              renderGrid();
              renderInspector();
            },
            reorderTopLevel
          )
        );
      }
    }
  }

  function renderFolderSubGrid(folder) {
    const children = Array.isArray(folder.children) ? folder.children : [];
    const isFull = children.length >= MAX_FOLDER_CHILDREN;
    const folderDisplay = `${folder.icon || "📁"} ${folder.label || "(未命名資料夾)"}`;

    els.previewTitle.textContent = "資料夾子格預覽（4×3 橫放）";
    els.previewHint.textContent = "前 11 格為子按鈕（可拖曳排序）；第 12 格固定為「上一頁」返回鍵（不可拖曳）";
    els.topLevelToolbar.classList.add("hidden");
    els.folderToolbar.classList.remove("hidden");

    els.breadcrumbFolderName.textContent = folderDisplay;
    els.editActiveFolderBtn.classList.toggle("active", state.editingActiveFolder);
    els.addChildBtn.disabled = isFull;
    els.folderLimitBadge.classList.toggle("hidden", !isFull);

    els.slotCounter.textContent = isFull
      ? `${children.length} / ${MAX_FOLDER_CHILDREN}（已達上限）`
      : `${children.length} / ${MAX_FOLDER_CHILDREN} 子按鈕`;
    els.slotCounter.classList.toggle("counter-full", isFull);

    els.phoneStatusTitle.textContent = `DeskConsole · ${folderDisplay}`;
    els.phoneGridTag.textContent = "子格 4×3";
    els.previewFooterNote.textContent =
      "資料夾深度限一層，最多 11 顆子按鈕；點擊右下角「上一頁」或上方麵包屑可返回頂層。";

    // Slots 1..11: child action buttons or empty add-child slots
    for (let i = 0; i < MAX_FOLDER_CHILDREN; i += 1) {
      const child = children[i];
      if (child) {
        els.buttonGrid.appendChild(
          buildActionSlot(
            child,
            i,
            !state.editingActiveFolder && i === state.selectedChildIndex,
            () => {
              state.editingActiveFolder = false;
              state.selectedChildIndex = i;
              renderGrid();
              renderInspector();
            },
            reorderChild
          )
        );
      } else {
        els.buttonGrid.appendChild(
          buildEmptySlot(i, "新增子按鈕", createNewChildButton, reorderChild)
        );
      }
    }

    // Slot 12 (bottom-right): Fixed non-draggable "上一頁" Back tile
    els.buttonGrid.appendChild(buildFixedBackSlot());

    // Defensive: if loaded config somehow contains > 11 children, still render them so user can remove excess
    for (let i = MAX_FOLDER_CHILDREN; i < children.length; i += 1) {
      const child = children[i];
      els.buttonGrid.appendChild(
        buildActionSlot(
          child,
          i,
          !state.editingActiveFolder && i === state.selectedChildIndex,
          () => {
            state.editingActiveFolder = false;
            state.selectedChildIndex = i;
            renderGrid();
            renderInspector();
          },
          reorderChild,
          true
        )
      );
    }
  }

  function renderGrid() {
    els.buttonGrid.textContent = "";
    const activeFolder = getActiveFolder();
    if (activeFolder) {
      renderFolderSubGrid(activeFolder);
    } else {
      renderTopLevelGrid();
    }
  }

  function updateSlotCardLive(refreshVisual = false) {
    const sel = getCurrentSelection();
    if (!sel.item) {
      return;
    }

    if (sel.scope === "active-folder") {
      const folderDisplay = `${sel.item.icon || "📁"} ${sel.item.label || "(未命名資料夾)"}`;
      els.breadcrumbFolderName.textContent = folderDisplay;
      els.phoneStatusTitle.textContent = `DeskConsole · ${folderDisplay}`;
      return;
    }

    const slot = els.buttonGrid.querySelector(`.grid-slot.occupied[data-slot-index="${sel.index}"]`);
    if (!slot) {
      renderGrid();
      return;
    }

    const isFolder = isFolderItem(sel.item);
    const safeColor = sanitizeHexColor(
      sel.item.color,
      isFolder ? DEFAULT_FOLDER_COLOR : "#2563EB"
    );
    slot.style.setProperty("--card-tint", hexToRgba(safeColor, isFolder ? 0.36 : 0.32));
    slot.style.setProperty("--card-glow", hexToRgba(safeColor, isFolder ? 0.48 : 0.45));
    if (isFolder) {
      slot.style.setProperty("--card-accent", safeColor);
    }

    const iconEl = slot.querySelector(".slot-icon");
    const labelEl = slot.querySelector(".slot-label");
    if (iconEl) {
      if (refreshVisual) {
        renderSlotVisual(iconEl, sel.item);
      } else if (!iconEl.classList.contains("has-custom-image")) {
        iconEl.textContent = getFallbackEmoji(sel.item);
      }
    }
    if (labelEl) {
      labelEl.textContent = sel.item.label || (isFolder ? "(未命名資料夾)" : "(未命名)");
    }

    if (!isFolder) {
      const badgeEl = slot.querySelector(".slot-type-badge");
      if (badgeEl && !slot.classList.contains("overflow-slot")) {
        badgeEl.textContent = (ACTION_META[sel.item.action?.type] || ACTION_META.launch).badge;
      }
    }
  }

  /* ---------------- Validation ---------------- */

  function setFieldError(inputEl, errorEl, message) {
    if (message) {
      inputEl.classList.add("input-invalid");
      errorEl.textContent = message;
      errorEl.classList.remove("hidden");
    } else {
      inputEl.classList.remove("input-invalid");
      errorEl.textContent = "";
      errorEl.classList.add("hidden");
    }
  }

  function validateActionUrl(rawTarget) {
    const trimmed = (rawTarget || "").trim();
    if (!trimmed) {
      return "目標路徑或網址不可為空";
    }
    if (/[\u0000-\u001F]/.test(trimmed)) {
      return "網址不可包含控制字元";
    }
    if (!APP_PROTOCOL_URL_RE.test(trimmed)) {
      return "請輸入 http://、https:// 或應用程式協定網址（例如 steam://rungameid/730）";
    }
    const scheme = trimmed.slice(0, trimmed.indexOf("://")).toLowerCase();
    if (FORBIDDEN_URL_SCHEMES.has(scheme)) {
      return `不允許使用 ${scheme}:// 協定`;
    }
    if (scheme === "http" || scheme === "https") {
      try {
        const parsed = new URL(trimmed);
        if (!parsed.hostname) {
          return "網址必須為有效的 http:// 或 https://";
        }
      } catch {
        return "請輸入正確的 http:// 或 https:// 網址";
      }
      return "";
    }
    const afterSep = trimmed.slice(trimmed.indexOf("://") + 3).trim();
    if (!afterSep) {
      return "應用程式協定網址不可為空";
    }
    return "";
  }

  function validateItem(item) {
    const errors = { id: "", label: "", target: "", children: "", icon_image: "" };
    const isFolder = isFolderItem(item);
    const trimmedId = (item.id || "").trim();

    if (!trimmedId) {
      errors.id = isFolder ? "資料夾 ID 不可為空" : "按鈕 ID 不可為空";
    } else {
      const conflict = collectAllIdEntries().find(
        (entry) => entry.item !== item && entry.id === trimmedId
      );
      if (conflict) {
        errors.id = `ID「${trimmedId}」與${conflict.locationLabel}重複，請使用全域唯一名稱`;
      }
    }

    if (!(item.label || "").trim()) {
      errors.label = "顯示名稱不可為空";
    }

    if (item.icon_image && !isValidIconImageFilename(item.icon_image)) {
      errors.icon_image = "自訂圖片檔名格式無效，請重新上傳或移除圖片";
    }

    if (isFolder) {
      const count = Array.isArray(item.children) ? item.children.length : 0;
      if (count > MAX_FOLDER_CHILDREN) {
        errors.children = `資料夾最多僅允許 ${MAX_FOLDER_CHILDREN} 顆子按鈕（目前 ${count} 顆）`;
      }
    } else {
      const trimmedTarget = (item.action?.target || "").trim();
      if (!trimmedTarget) {
        errors.target = "目標路徑或網址不可為空";
      } else if (item.action?.type === "url") {
        errors.target = validateActionUrl(trimmedTarget);
      }
    }

    return errors;
  }

  function setIconImageError(message) {
    if (message) {
      els.iconImageError.textContent = message;
      els.iconImageError.classList.remove("hidden");
    } else {
      els.iconImageError.textContent = "";
      els.iconImageError.classList.add("hidden");
    }
  }

  function renderInspectorIconImage(item) {
    els.iconImagePreviewBox.textContent = "";
    els.iconImagePreviewBox.classList.remove("is-fallback");
    els.iconImageFallbackHint.textContent = "";
    els.iconImageFallbackHint.classList.add("hidden");

    const fallbackEmoji = getFallbackEmoji(item);
    const filename = item.icon_image || null;
    const url = getIconImageUrl(filename);

    if (filename && !url) {
      els.iconImagePreviewBox.textContent = fallbackEmoji;
      els.iconImagePreviewBox.classList.add("is-fallback");
      els.iconImageMeta.textContent = `無效檔名：${filename}`;
      els.iconImageMeta.classList.remove("has-image");
      els.iconImageFallbackHint.textContent = `⚠️ 圖片檔名格式無效，將自動顯示備用 Emoji（${fallbackEmoji}）`;
      els.iconImageFallbackHint.classList.remove("hidden");
    } else if (url) {
      const img = document.createElement("img");
      img.className = "icon-image-thumb";
      img.src = url;
      img.alt = "自訂按鈕圖片預覽";
      img.draggable = false;
      img.addEventListener("error", () => {
        if (getSelectedItem() !== item) {
          return;
        }
        const currentFallback = getFallbackEmoji(item);
        els.iconImagePreviewBox.textContent = currentFallback;
        els.iconImagePreviewBox.classList.add("is-fallback");
        els.iconImageFallbackHint.textContent = `⚠️ 圖片檔案缺失或無法載入，將自動顯示備用 Emoji（${currentFallback}）`;
        els.iconImageFallbackHint.classList.remove("hidden");
      });
      els.iconImagePreviewBox.appendChild(img);
      const tempSuffix = state.tempUploadedIcons.has(filename) ? "（暫存，尚未儲存）" : "";
      els.iconImageMeta.textContent = `${filename}${tempSuffix}`;
      els.iconImageMeta.classList.add("has-image");
    } else {
      els.iconImagePreviewBox.textContent = fallbackEmoji;
      els.iconImageMeta.textContent = "目前使用 Emoji 圖示";
      els.iconImageMeta.classList.remove("has-image");
    }

    els.uploadIconBtn.disabled = state.isUploadingIcon;
    els.uploadIconBtn.textContent = state.isUploadingIcon
      ? "上傳中…"
      : filename
        ? "📤 更換圖片"
        : "📤 上傳圖片";
    els.removeIconImageBtn.disabled = state.isUploadingIcon || !filename;
  }

  function updateInspectorIconFallbackLive(item) {
    if (!item) {
      return;
    }
    const fallbackEmoji = getFallbackEmoji(item);
    if (!item.icon_image || els.iconImagePreviewBox.classList.contains("is-fallback")) {
      els.iconImagePreviewBox.textContent = fallbackEmoji;
      if (els.iconImagePreviewBox.classList.contains("is-fallback")) {
        els.iconImageFallbackHint.textContent = `⚠️ 圖片檔案缺失或無法載入，將自動顯示備用 Emoji（${fallbackEmoji}）`;
      }
    }
  }

  function renderSelectedValidation() {
    const item = getSelectedItem();
    if (!item) {
      return;
    }
    const errs = validateItem(item);
    setFieldError(els.btnIdInput, els.btnIdError, errs.id);
    setFieldError(els.btnLabelInput, els.btnLabelError, errs.label);
    if (isFolderItem(item)) {
      setFieldError(els.btnTargetInput, els.btnTargetError, "");
    } else {
      setFieldError(els.btnTargetInput, els.btnTargetError, errs.target);
    }
  }

  /* ---------------- Inspector Rendering ---------------- */

  function setRequiredLabel(labelEl, text) {
    labelEl.textContent = "";
    labelEl.append(document.createTextNode(`${text} `));
    const reqSpan = document.createElement("span");
    reqSpan.className = "req";
    reqSpan.textContent = "*";
    labelEl.append(reqSpan);
  }

  function updateInspectorSubtitle(sel) {
    if (!sel.item) {
      return;
    }
    const idText = sel.item.id || "(未設定)";
    if (sel.scope === "active-folder") {
      els.inspectorSubtitle.textContent = `資料夾 ID：${idText}`;
    } else if (sel.scope === "child") {
      const folderName = sel.parentFolder?.label || sel.parentFolder?.id || "資料夾";
      els.inspectorSubtitle.textContent = `資料夾「${folderName}」· ID：${idText}`;
    } else {
      els.inspectorSubtitle.textContent = `${isFolderItem(sel.item) ? "資料夾" : "按鈕"} ID：${idText}`;
    }
  }

  function renderFolderSummaryBox(folder, isAlreadyInside) {
    const children = Array.isArray(folder.children) ? folder.children : [];
    els.folderChildCountText.textContent = `目前包含 ${children.length} / ${MAX_FOLDER_CHILDREN} 顆子按鈕`;
    els.enterFolderFromInspectorBtn.classList.toggle("hidden", isAlreadyInside);

    els.folderChildPreviewList.textContent = "";
    if (children.length === 0) {
      const emptyEl = document.createElement("span");
      emptyEl.className = "folder-child-empty";
      emptyEl.textContent = isAlreadyInside
        ? "此資料夾目前沒有子按鈕，可點擊左側空格或「＋ 新增子按鈕」。"
        : "尚未加入子按鈕，點擊上方「進入編輯子按鈕」即可新增。";
      els.folderChildPreviewList.appendChild(emptyEl);
      return;
    }

    children.forEach((child, idx) => {
      const chip = document.createElement("button");
      chip.type = "button";
      chip.className = "folder-child-chip";
      const chipUrl = getIconImageUrl(child.icon_image);
      const chipText = child.label || child.id || `子按鈕 ${idx + 1}`;
      if (chipUrl) {
        const img = document.createElement("img");
        img.className = "folder-child-chip-img";
        img.src = chipUrl;
        img.alt = "";
        img.draggable = false;
        img.addEventListener("error", () => {
          const fallbackSpan = document.createElement("span");
          fallbackSpan.textContent = getFallbackEmoji(child);
          if (img.parentNode) {
            img.parentNode.replaceChild(fallbackSpan, img);
          } else {
            img.remove();
          }
        });
        chip.appendChild(img);
      } else {
        const emojiSpan = document.createElement("span");
        emojiSpan.textContent = getFallbackEmoji(child);
        chip.appendChild(emojiSpan);
      }
      const labelSpan = document.createElement("span");
      labelSpan.className = "folder-child-chip-text";
      labelSpan.textContent = chipText;
      chip.appendChild(labelSpan);
      chip.title = `編輯子按鈕「${child.label || child.id}」`;
      chip.addEventListener("click", () => {
        enterFolder(folder, idx);
      });
      els.folderChildPreviewList.appendChild(chip);
    });
  }

  function renderInspector() {
    const sel = getCurrentSelection();
    const activeFolder = getActiveFolder();

    if (!sel.item) {
      els.inspectorQuickActions.classList.add("hidden");
      els.inspectorEmpty.classList.remove("hidden");
      els.inspectorForm.classList.add("hidden");

      if (activeFolder) {
        const isFull = activeFolder.children.length >= MAX_FOLDER_CHILDREN;
        els.inspectorTitle.textContent = "子按鈕編輯";
        els.inspectorSubtitle.textContent = `資料夾：${activeFolder.label || activeFolder.id}`;
        els.inspectorEmptyTitle.textContent = "尚未選取子按鈕";
        els.inspectorEmptyDesc.textContent = isFull
          ? `此資料夾已達 ${MAX_FOLDER_CHILDREN} 顆子按鈕上限，請點選左側子按鈕進行編輯或刪除。`
          : "點擊左側子按鈕進行設定，或新增此資料夾的子按鈕（資料夾內僅支援動作按鈕）。";
        els.emptyAddBtn.textContent = isFull
          ? `已達上限（${MAX_FOLDER_CHILDREN}/${MAX_FOLDER_CHILDREN}）`
          : "＋ 新增子按鈕";
        els.emptyAddBtn.disabled = isFull;
        els.emptyAddFolderBtn.classList.add("hidden");
      } else {
        els.inspectorTitle.textContent = "按鈕編輯";
        els.inspectorSubtitle.textContent = "選擇左側按鈕或資料夾進行設定";
        els.inspectorEmptyTitle.textContent = "尚未選取項目";
        els.inspectorEmptyDesc.textContent =
          "點擊左側預覽中的任一按鈕或資料夾以修改設定，或直接新增按鈕／資料夾。";
        els.emptyAddBtn.textContent = "＋ 新增按鈕";
        els.emptyAddBtn.disabled = false;
        els.emptyAddFolderBtn.classList.remove("hidden");
      }
      return;
    }

    const item = sel.item;
    const isFolder = isFolderItem(item);

    if (sel.scope === "active-folder") {
      els.inspectorTitle.textContent = "編輯目前資料夾屬性";
      els.inspectorQuickActions.classList.add("hidden");
    } else if (sel.scope === "child") {
      els.inspectorTitle.textContent = `編輯第 ${sel.index + 1} 格子按鈕`;
      els.inspectorQuickActions.classList.remove("hidden");
      els.movePrevBtn.disabled = sel.index <= 0;
      els.moveNextBtn.disabled = sel.index >= sel.parentFolder.children.length - 1;
    } else {
      els.inspectorTitle.textContent = isFolder
        ? `編輯第 ${sel.index + 1} 格資料夾`
        : `編輯第 ${sel.index + 1} 格按鈕`;
      els.inspectorQuickActions.classList.remove("hidden");
      els.movePrevBtn.disabled = sel.index <= 0;
      els.moveNextBtn.disabled = sel.index >= state.buttons.length - 1;
    }
    updateInspectorSubtitle(sel);

    els.inspectorEmpty.classList.add("hidden");
    els.inspectorForm.classList.remove("hidden");

    setRequiredLabel(els.btnIdLabel, isFolder ? "資料夾 ID" : "按鈕 ID");
    els.btnIdInput.placeholder = isFolder ? "例如：folder_work" : "例如：browser";
    els.btnIdHelp.textContent = isFolder
      ? "全域唯一識別碼（資料夾僅用於版面分組，不可與其他按鈕或資料夾重複）"
      : "全域唯一識別碼，手機端只傳送此 ID";
    els.btnLabelInput.placeholder = isFolder ? "例如：工作工具" : "例如：瀏覽器";
    els.btnColorLabel.textContent = isFolder ? "資料夾底色" : "按鈕底色";

    els.btnIdInput.value = item.id;
    els.btnLabelInput.value = item.label;
    els.btnIconInput.value = item.icon;
    els.iconPreviewBox.textContent = item.icon || (isFolder ? "📁" : "✨");

    setIconImageError("");
    renderInspectorIconImage(item);

    const safeColor = sanitizeHexColor(
      item.color,
      isFolder ? DEFAULT_FOLDER_COLOR : "#2563EB"
    );
    els.btnColorPicker.value = safeColor;
    els.btnColorHex.value = safeColor;

    for (const swatch of els.buttonColorPresets.querySelectorAll(".swatch-btn")) {
      swatch.classList.toggle("active", swatch.dataset.color === safeColor);
    }

    for (const emojiBtn of els.emojiPicker.querySelectorAll(".emoji-btn")) {
      emojiBtn.classList.toggle("active", emojiBtn.dataset.emoji === item.icon);
    }

    if (isFolder) {
      els.actionOnlyFields.classList.add("hidden");
      els.folderInspectorBox.classList.remove("hidden");
      renderFolderSummaryBox(item, sel.scope === "active-folder");
      els.deleteBtn.textContent = "刪除此資料夾";
    } else {
      els.folderInspectorBox.classList.add("hidden");
      els.actionOnlyFields.classList.remove("hidden");

      const actionType = ACTION_META[item.action?.type] ? item.action.type : "launch";
      const meta = ACTION_META[actionType];

      for (const segBtn of els.actionTypeGroup.querySelectorAll(".seg-btn")) {
        const active = segBtn.dataset.type === actionType;
        segBtn.classList.toggle("active", active);
        segBtn.setAttribute("aria-checked", active ? "true" : "false");
      }

      setRequiredLabel(els.targetLabel, meta.targetLabel);
      els.btnTargetInput.placeholder = meta.placeholder;
      els.btnTargetInput.value = item.action?.target || "";
      els.targetHelpText.textContent = meta.help;

      const showBrowse = actionType === "launch" || actionType === "folder";
      els.browseBtn.classList.toggle("hidden", !showBrowse);
      els.launchArgsField.classList.toggle("hidden", actionType !== "launch");
      els.btnArgsInput.value = Array.isArray(item.action?.args) ? item.action.args.join("\n") : "";
      els.deleteBtn.textContent = sel.scope === "child" ? "刪除此子按鈕" : "刪除此按鈕";
    }

    renderSelectedValidation();
  }

  /* ---------------- Save Payload, Validation & API Calls ---------------- */

  function parseArgsText(text) {
    return text
      .split(/\r?\n/)
      .map((line) => line.trim())
      .filter((line) => line.length > 0);
  }

  function serializeActionButton(btn) {
    const type = ACTION_META[btn.action?.type] ? btn.action.type : "launch";
    const action = {
      type,
      target: (btn.action?.target || "").trim()
    };
    if (type === "launch") {
      action.args = Array.isArray(btn.action?.args)
        ? btn.action.args.map((a) => String(a).trim()).filter((a) => a.length > 0)
        : [];
    }
    return {
      id: (btn.id || "").trim(),
      kind: "action",
      label: (btn.label || "").trim(),
      icon: (btn.icon || "").trim() || "✨",
      icon_image: normalizeIconImage(btn.icon_image),
      color: sanitizeHexColor(btn.color, "#2563EB"),
      action
    };
  }

  function buildSavePayload() {
    return {
      buttons: state.buttons.map((item) => {
        if (isFolderItem(item)) {
          const children = Array.isArray(item.children) ? item.children : [];
          return {
            id: (item.id || "").trim(),
            kind: "folder",
            label: (item.label || "").trim(),
            icon: (item.icon || "").trim() || "📁",
            icon_image: normalizeIconImage(item.icon_image),
            color: sanitizeHexColor(item.color, DEFAULT_FOLDER_COLOR),
            children: children.map((child) => serializeActionButton(child))
          };
        }
        return serializeActionButton(item);
      }),
      theme: {
        style: state.theme.style || DEFAULT_THEME.style,
        accent: sanitizeHexColor(state.theme.accent, DEFAULT_THEME.accent)
      }
    };
  }

  function validateAllBeforeSave() {
    const summaryErrors = [];
    let firstBad = null;

    for (let i = 0; i < state.buttons.length; i += 1) {
      const item = state.buttons[i];
      const errs = validateItem(item);
      const msgs = [errs.id, errs.label, errs.target, errs.children, errs.icon_image].filter(Boolean);
      if (msgs.length > 0) {
        if (!firstBad) {
          firstBad = { scope: "top", index: i };
        }
        const kindLabel = isFolderItem(item) ? "資料夾" : "按鈕";
        summaryErrors.push(
          `頂層第 ${i + 1} 格${kindLabel}（${item.label || item.id || "未命名"}）：${msgs.join("；")}`
        );
      }

      if (isFolderItem(item) && Array.isArray(item.children)) {
        const folderName = item.label || item.id || `資料夾 ${i + 1}`;
        for (let c = 0; c < item.children.length; c += 1) {
          const child = item.children[c];
          if (isFolderItem(child)) {
            if (!firstBad) {
              firstBad = { scope: "child", folder: item, childIndex: c };
            }
            summaryErrors.push(
              `資料夾「${folderName}」第 ${c + 1} 格：不可在資料夾內放置巢狀資料夾`
            );
            continue;
          }
          const childErrs = validateItem(child);
          const childMsgs = [
            childErrs.id,
            childErrs.label,
            childErrs.target,
            childErrs.icon_image
          ].filter(Boolean);
          if (childMsgs.length > 0) {
            if (!firstBad) {
              firstBad = { scope: "child", folder: item, childIndex: c };
            }
            summaryErrors.push(
              `資料夾「${folderName}」第 ${c + 1} 格（${child.label || child.id || "未命名"}）：${childMsgs.join("；")}`
            );
          }
        }
      }
    }

    if (firstBad) {
      if (firstBad.scope === "child") {
        state.activeFolderRef = firstBad.folder;
        state.editingActiveFolder = false;
        state.selectedChildIndex = firstBad.childIndex;
      } else {
        state.activeFolderRef = null;
        state.editingActiveFolder = false;
        state.selectedChildIndex = -1;
        state.selectedIndex = firstBad.index;
      }
      renderGrid();
      renderInspector();
      clearBanners();
      showBanner("儲存前驗證未通過，請修正以下欄位：", summaryErrors, "error");
      showToast("有欄位未通過驗證，尚未儲存", "error");
      return false;
    }

    return true;
  }

  async function extractErrorMessage(response) {
    try {
      const data = await response.json();
      if (typeof data?.detail === "string") {
        return data.detail;
      }
      if (Array.isArray(data?.detail)) {
        return data.detail
          .map((d) => {
            if (typeof d === "string") {
              return d;
            }
            const loc = Array.isArray(d?.loc) ? d.loc.join(".") : "";
            const msg = d?.msg || JSON.stringify(d);
            return loc ? `${loc}: ${msg}` : msg;
          })
          .join("；");
      }
      if (typeof data?.message === "string") {
        return data.message;
      }
      if (typeof data?.error === "string") {
        return data.error;
      }
    } catch {
      // Fallback to status text below.
    }
    return `伺服器回傳錯誤（HTTP ${response.status}）`;
  }

  async function loadConfigFromServer(isManualReload = false) {
    if (isManualReload && state.isDirty) {
      const confirmed = window.confirm(
        "您有尚未儲存的變更，重新載入將會捨棄這些修改。確定要重新載入嗎？"
      );
      if (!confirmed) {
        return;
      }
    }

    clearBanners();
    els.reloadBtn.disabled = true;

    try {
      const res = await fetch("/api/buttons", {
        method: "GET",
        headers: { Accept: "application/json" }
      });
      if (!res.ok) {
        const msg = await extractErrorMessage(res);
        throw new Error(msg);
      }
      const data = await res.json();
      const rawButtons = Array.isArray(data?.buttons) ? data.buttons : [];
      state.buttons = rawButtons.map((b, idx) => normalizeTopLevelItem(b, idx));
      state.theme = normalizeTheme(data?.theme);
      cleanupUnusedTempIcons();
      state.tempUploadedIcons.clear();

      state.activeFolderRef = null;
      state.editingActiveFolder = false;
      state.selectedChildIndex = -1;
      state.selectedIndex = state.buttons.length > 0 ? 0 : -1;

      updateConnectionStatus(data?.connected_clients ?? 0, false);
      setDirty(false);
      applyThemeToDocument();
      renderGrid();
      renderInspector();

      if (isManualReload) {
        showToast("已重新載入最新設定", "info");
      }
    } catch (err) {
      const msg = err instanceof Error ? err.message : "無法載入設定";
      updateConnectionStatus(0, true, "無法連線至 pc-agent");
      showBanner(
        "載入按鈕設定失敗",
        [msg, "請確認 pc-agent 正在本機執行且從 localhost 開啟編輯器。"],
        "error"
      );
      showToast(msg, "error");
    } finally {
      els.reloadBtn.disabled = false;
    }
  }

  async function saveAndSync() {
    if (state.isSaving) {
      return;
    }
    if (!validateAllBeforeSave()) {
      return;
    }

    clearBanners();
    state.isSaving = true;
    els.saveBtn.disabled = true;
    const originalLabel = els.saveBtn.textContent;
    els.saveBtn.textContent = "儲存中…";

    try {
      const payload = buildSavePayload();
      const res = await fetch("/api/buttons", {
        method: "PUT",
        headers: {
          "Content-Type": "application/json",
          Accept: "application/json"
        },
        body: JSON.stringify(payload)
      });

      if (!res.ok) {
        const errMsg = await extractErrorMessage(res);
        throw new Error(errMsg);
      }

      const result = await res.json();
      if (Array.isArray(result?.buttons)) {
        const prevActiveFolderId = (getActiveFolder()?.id || "").trim() || null;
        const prevSel = getCurrentSelection();
        const prevSelectedId = (prevSel.item?.id || "").trim() || null;
        const wasEditingActiveFolder = state.editingActiveFolder;

        state.buttons = result.buttons.map((b, idx) => normalizeTopLevelItem(b, idx));

        if (prevActiveFolderId) {
          const matchedFolder = state.buttons.find(
            (b) => isFolderItem(b) && b.id === prevActiveFolderId
          );
          if (matchedFolder) {
            state.activeFolderRef = matchedFolder;
            if (wasEditingActiveFolder) {
              state.editingActiveFolder = true;
              state.selectedChildIndex = -1;
            } else {
              state.editingActiveFolder = false;
              const childIdx = prevSelectedId
                ? matchedFolder.children.findIndex((c) => c.id === prevSelectedId)
                : -1;
              state.selectedChildIndex =
                childIdx >= 0
                  ? childIdx
                  : Math.min(state.selectedChildIndex, matchedFolder.children.length - 1);
            }
          } else {
            state.activeFolderRef = null;
            state.editingActiveFolder = false;
            state.selectedChildIndex = -1;
            state.selectedIndex = state.buttons.length > 0 ? 0 : -1;
          }
        } else if (prevSelectedId) {
          const matched = state.buttons.findIndex((b) => b.id === prevSelectedId);
          state.selectedIndex =
            matched >= 0 ? matched : Math.min(state.selectedIndex, state.buttons.length - 1);
        } else {
          state.selectedIndex = Math.min(state.selectedIndex, state.buttons.length - 1);
        }
      }

      if (result?.theme) {
        state.theme = normalizeTheme(result.theme);
      }

      const notified = Number.isFinite(result?.notified_clients)
        ? result.notified_clients
        : state.connectedClients;
      cleanupUnusedTempIcons();
      state.tempUploadedIcons.clear();
      updateConnectionStatus(notified, false);
      setDirty(false);
      applyThemeToDocument();
      renderGrid();
      renderInspector();

      showToast(`儲存成功！已同步 ${notified} 台已連線手機`, "success");

      if (Array.isArray(result?.warnings) && result.warnings.length > 0) {
        showBanner("已儲存，但有以下提醒（不影響儲存）：", result.warnings, "warning");
      }
    } catch (err) {
      const msg = err instanceof Error ? err.message : "儲存失敗";
      showBanner("儲存並同步失敗", [msg], "error");
      showToast(msg, "error");
    } finally {
      state.isSaving = false;
      els.saveBtn.disabled = false;
      els.saveBtn.textContent = originalLabel;
    }
  }

  /* ---------------- Custom Icon Image Upload & Remove ---------------- */

  function prevalidateIconFile(file) {
    if (!file) {
      return "未選取圖片檔案";
    }
    if (file.size <= 0) {
      return "圖片檔案不可為空";
    }
    if (file.size > MAX_ICON_BYTES) {
      return `圖片檔案過大（${formatFileSize(file.size)}），上限為 512 KB`;
    }

    const name = typeof file.name === "string" ? file.name.trim() : "";
    const dotIdx = name.lastIndexOf(".");
    const ext = dotIdx >= 0 ? name.slice(dotIdx).toLowerCase() : "";
    const mime = typeof file.type === "string" ? file.type.trim().toLowerCase() : "";

    if (mime && mime !== "application/octet-stream" && !ALLOWED_ICON_MIME_TYPES.has(mime)) {
      return `不支援的檔案格式（${mime}），僅允許 PNG、JPG、WebP 圖片`;
    }
    if (ext && !ALLOWED_ICON_EXTS.has(ext)) {
      return `不支援的副檔名（${ext}），僅允許 .png、.jpg、.jpeg、.webp`;
    }
    if ((!mime || mime === "application/octet-stream") && !ext) {
      return "無法辨識圖片格式，請選擇 PNG、JPG 或 WebP 圖片";
    }
    return "";
  }

  async function handleIconFileSelected(file) {
    const targetItem = getSelectedItem();
    if (!targetItem || !file || state.isUploadingIcon) {
      return;
    }

    setIconImageError("");
    const preErr = prevalidateIconFile(file);
    if (preErr) {
      setIconImageError(preErr);
      showToast(preErr, "error");
      return;
    }

    state.isUploadingIcon = true;
    els.uploadIconBtn.disabled = true;
    els.uploadIconBtn.textContent = "上傳中…";
    els.removeIconImageBtn.disabled = true;
    els.iconImageMeta.textContent = "正在上傳並驗證圖片…";
    els.iconImageMeta.classList.remove("has-image");

    try {
      const res = await fetch("/api/icons", {
        method: "POST",
        headers: {
          "Content-Type": file.type || "application/octet-stream",
          Accept: "application/json"
        },
        body: file
      });

      if (!res.ok) {
        let errMsg = await extractErrorMessage(res);
        if (res.status === 413 && errMsg.startsWith("伺服器回傳錯誤")) {
          errMsg = "圖片大小超過 512 KB 上限";
        }
        throw new Error(errMsg);
      }

      const data = await res.json();
      const filename = normalizeIconImage(data?.filename);
      if (!isValidIconImageFilename(filename)) {
        throw new Error("伺服器回傳無效的圖片檔名");
      }

      const oldFilename = targetItem.icon_image;
      state.tempUploadedIcons.add(filename);
      targetItem.icon_image = filename;
      if (oldFilename && oldFilename !== filename) {
        cleanupTempIconIfUnused(oldFilename);
      }

      setDirty(true);
      renderGrid();
      if (getSelectedItem() === targetItem) {
        renderInspectorIconImage(targetItem);
        setIconImageError("");
      }

      const dimText =
        Number.isFinite(data?.width) && Number.isFinite(data?.height)
          ? `（${data.width}×${data.height}）`
          : "";
      showToast(`自訂圖片已上傳${dimText}，請記得按下「儲存並同步手機」`, "success");
    } catch (err) {
      const msg = err instanceof Error ? err.message : "圖片上傳失敗";
      if (getSelectedItem() === targetItem) {
        renderInspectorIconImage(targetItem);
        setIconImageError(msg);
      }
      showToast(msg, "error");
    } finally {
      state.isUploadingIcon = false;
      const currentItem = getSelectedItem();
      if (currentItem) {
        els.uploadIconBtn.disabled = false;
        els.uploadIconBtn.textContent = currentItem.icon_image ? "📤 更換圖片" : "📤 上傳圖片";
        els.removeIconImageBtn.disabled = !currentItem.icon_image;
      }
    }
  }

  function removeSelectedIconImage() {
    const item = getSelectedItem();
    if (!item || !item.icon_image || state.isUploadingIcon) {
      return;
    }
    const oldFilename = item.icon_image;
    item.icon_image = null;
    cleanupTempIconIfUnused(oldFilename);
    setDirty(true);
    setIconImageError("");
    updateSlotCardLive(true);
    renderInspectorIconImage(item);
    showToast("已移除自訂圖片並改回 Emoji（請記得儲存並同步）", "info");
  }

  /* ---------------- Local File / Folder Browser Modal ---------------- */

  function guessInitialBrowsePath(target, mode) {
    if (!target || typeof target !== "string") {
      return "";
    }
    let trimmed = target.trim();
    if (trimmed.length >= 2 && trimmed.startsWith("\"") && trimmed.endsWith("\"")) {
      trimmed = trimmed.slice(1, -1).trim();
    }
    if (!trimmed) {
      return "";
    }
    if (mode === "folder") {
      return trimmed;
    }
    const lastSep = Math.max(trimmed.lastIndexOf("\\"), trimmed.lastIndexOf("/"));
    if (lastSep > 0) {
      const dir = trimmed.slice(0, lastSep);
      return /^[A-Za-z]:$/.test(dir) ? `${dir}\\` : dir;
    }
    return "";
  }

  function showBrowseError(message) {
    els.browseErrorText.textContent = message;
    els.browseErrorBanner.classList.remove("hidden");
  }

  function hideBrowseError() {
    els.browseErrorText.textContent = "";
    els.browseErrorBanner.classList.add("hidden");
  }

  function updateBrowseSelectionUI() {
    const selected = state.browse.selectedPath;
    if (selected) {
      els.browseSelectedPreview.textContent = selected;
      els.browseConfirmBtn.disabled = false;
    } else if (state.browse.mode === "folder" && state.browse.currentPath) {
      els.browseSelectedPreview.textContent = state.browse.currentPath;
      els.browseConfirmBtn.disabled = false;
    } else {
      els.browseSelectedPreview.textContent = "尚未選擇";
      els.browseConfirmBtn.disabled = true;
    }
  }

  function renderBrowseList() {
    els.browseList.textContent = "";
    const query = els.browseFilterInput.value.trim().toLowerCase();
    const filtered = state.browse.entries.filter(
      (entry) => !query || (entry.name || "").toLowerCase().includes(query)
    );

    els.browseCountText.textContent = `共 ${filtered.length} 項`;

    if (state.browse.loading) {
      const loadingEl = document.createElement("div");
      loadingEl.className = "browse-empty";
      loadingEl.textContent = "載入目錄中…";
      els.browseList.appendChild(loadingEl);
      return;
    }

    if (filtered.length === 0) {
      const emptyEl = document.createElement("div");
      emptyEl.className = "browse-empty";
      emptyEl.textContent = query ? "找不到符合篩選條件的項目" : "此目錄沒有可顯示的項目";
      els.browseList.appendChild(emptyEl);
      return;
    }

    for (const entry of filtered) {
      const item = document.createElement("div");
      item.className = "browse-item";
      item.setAttribute("role", "option");
      const isSelected = state.browse.selectedPath === entry.path;
      if (isSelected) {
        item.classList.add("selected");
      }

      const main = document.createElement("div");
      main.className = "browse-item-main";

      const icon = document.createElement("span");
      icon.className = "browse-item-icon";
      const lowerExt = (entry.ext || "").toLowerCase();
      if (entry.is_dir) {
        icon.textContent = state.browse.currentPath === "" ? "💽" : "📁";
      } else if (EXECUTABLE_EXTS.has(lowerExt)) {
        icon.textContent = "⚙️";
      } else if (SHORTCUT_EXTS.has(lowerExt)) {
        icon.textContent = "🔗";
      } else {
        icon.textContent = "📄";
      }

      const name = document.createElement("span");
      name.className = "browse-item-name";
      name.textContent = entry.name || entry.path;

      main.append(icon, name);
      item.appendChild(main);

      if (entry.is_dir) {
        if (state.browse.mode === "folder") {
          const enterBtn = document.createElement("button");
          enterBtn.type = "button";
          enterBtn.className = "btn btn-ghost btn-sm";
          enterBtn.textContent = "進入 ▸";
          enterBtn.addEventListener("click", (ev) => {
            ev.stopPropagation();
            fetchBrowseDirectory(entry.path);
          });
          item.appendChild(enterBtn);
        } else {
          const dirTag = document.createElement("span");
          dirTag.className = "browse-item-ext";
          dirTag.textContent = "資料夾";
          item.appendChild(dirTag);
        }
      } else if (entry.ext) {
        const extBadge = document.createElement("span");
        extBadge.className = "browse-item-ext";
        if (EXECUTABLE_EXTS.has(lowerExt) || SHORTCUT_EXTS.has(lowerExt)) {
          extBadge.classList.add("exe-badge");
        }
        extBadge.textContent = entry.ext;
        item.appendChild(extBadge);
      }

      item.addEventListener("click", () => {
        if (entry.is_dir) {
          if (state.browse.mode === "file") {
            fetchBrowseDirectory(entry.path);
          } else {
            state.browse.selectedPath = entry.path;
            renderBrowseList();
            updateBrowseSelectionUI();
          }
        } else {
          state.browse.selectedPath = entry.path;
          renderBrowseList();
          updateBrowseSelectionUI();
        }
      });

      item.addEventListener("dblclick", () => {
        if (entry.is_dir) {
          fetchBrowseDirectory(entry.path);
        } else if (state.browse.mode === "file") {
          state.browse.selectedPath = entry.path;
          confirmBrowseSelection();
        }
      });

      els.browseList.appendChild(item);
    }
  }

  async function fetchBrowseDirectory(targetPath, allowFallbackToRoot = false) {
    hideBrowseError();
    state.browse.loading = true;
    state.browse.selectedPath = "";
    renderBrowseList();
    updateBrowseSelectionUI();

    const params = new URLSearchParams();
    params.set("path", targetPath || "");
    params.set("mode", state.browse.mode);

    try {
      const res = await fetch(`/api/browse?${params.toString()}`, {
        method: "GET",
        headers: { Accept: "application/json" }
      });

      if (!res.ok) {
        if (allowFallbackToRoot && targetPath) {
          await fetchBrowseDirectory("", false);
          return;
        }
        const msg = await extractErrorMessage(res);
        throw new Error(msg);
      }

      const data = await res.json();
      state.browse.currentPath = typeof data?.current_path === "string" ? data.current_path : "";
      state.browse.parentPath = typeof data?.parent_path === "string" ? data.parent_path : null;
      state.browse.entries = Array.isArray(data?.entries) ? data.entries : [];
      state.browse.loading = false;

      els.browsePathInput.value = state.browse.currentPath;
      els.browseUpBtn.disabled = state.browse.parentPath === null && state.browse.currentPath === "";
      els.browseFilterInput.value = "";

      renderBrowseList();
      updateBrowseSelectionUI();
    } catch (err) {
      state.browse.loading = false;
      state.browse.entries = [];
      renderBrowseList();
      showBrowseError(
        err instanceof Error ? err.message : "無法讀取該目錄，請確認權限或路徑是否正確。"
      );
    }
  }

  function openBrowseModal() {
    const item = getSelectedItem();
    if (!item || isFolderItem(item)) {
      return;
    }
    const mode = item.action?.type === "folder" ? "folder" : "file";
    state.browse.open = true;
    state.browse.mode = mode;

    if (mode === "folder") {
      els.browseModalTitle.textContent = "選擇本機資料夾";
      els.browseModalHint.textContent =
        "點選資料夾後按確認，或雙擊進入子資料夾；也可直接選擇目前目錄";
      els.browseConfirmBtn.textContent = "選擇此資料夾";
    } else {
      els.browseModalTitle.textContent = "選擇本機程式或捷徑";
      els.browseModalHint.textContent =
        "點擊資料夾展開瀏覽，點選 .exe、.lnk、.url 捷徑或檔案後按確認（可雙擊直接選取）";
      els.browseConfirmBtn.textContent = "選擇此檔案";
    }

    els.browseModal.classList.remove("hidden");
    const initialPath = guessInitialBrowsePath(item.action?.target, mode);
    fetchBrowseDirectory(initialPath, true);
  }

  function closeBrowseModal() {
    state.browse.open = false;
    els.browseModal.classList.add("hidden");
  }

  function confirmBrowseSelection() {
    const item = getSelectedItem();
    if (!item || isFolderItem(item)) {
      closeBrowseModal();
      return;
    }
    const chosen =
      state.browse.selectedPath ||
      (state.browse.mode === "folder" ? state.browse.currentPath : "");
    if (!chosen) {
      return;
    }
    item.action.target = chosen;
    els.btnTargetInput.value = chosen;
    setDirty(true);
    renderSelectedValidation();
    closeBrowseModal();
  }

  /* ---------------- Static Picker Builders & Event Wiring ---------------- */

  function initStaticPickers() {
    els.accentPresets.textContent = "";
    for (const preset of ACCENT_PRESETS) {
      const swatch = document.createElement("button");
      swatch.type = "button";
      swatch.className = "swatch-btn";
      swatch.dataset.color = preset.color;
      swatch.title = `${preset.name} (${preset.color})`;
      swatch.setAttribute("aria-label", `套用強調色 ${preset.name}`);
      swatch.style.backgroundColor = preset.color;
      swatch.addEventListener("click", () => {
        state.theme.accent = preset.color;
        setDirty(true);
        applyThemeToDocument();
      });
      els.accentPresets.appendChild(swatch);
    }

    els.buttonColorPresets.textContent = "";
    for (const color of BUTTON_COLOR_PRESETS) {
      const swatch = document.createElement("button");
      swatch.type = "button";
      swatch.className = "swatch-btn";
      swatch.dataset.color = color;
      swatch.title = color;
      swatch.setAttribute("aria-label", `套用底色 ${color}`);
      swatch.style.backgroundColor = color;
      swatch.addEventListener("click", () => {
        const item = getSelectedItem();
        if (!item) {
          return;
        }
        item.color = color;
        els.btnColorPicker.value = color;
        els.btnColorHex.value = color;
        setDirty(true);
        updateSlotCardLive();
        renderInspector();
      });
      els.buttonColorPresets.appendChild(swatch);
    }

    els.emojiPicker.textContent = "";
    for (const emoji of EMOJI_PRESETS) {
      const emojiItem = document.createElement("button");
      emojiItem.type = "button";
      emojiItem.className = "emoji-btn";
      emojiItem.dataset.emoji = emoji;
      emojiItem.textContent = emoji;
      emojiItem.title = `選擇圖示 ${emoji}`;
      emojiItem.addEventListener("click", () => {
        const item = getSelectedItem();
        if (!item) {
          return;
        }
        item.icon = emoji;
        els.btnIconInput.value = emoji;
        els.iconPreviewBox.textContent = emoji;
        setDirty(true);
        updateSlotCardLive();
        updateInspectorIconFallbackLive(item);
        for (const el of els.emojiPicker.querySelectorAll(".emoji-btn")) {
          el.classList.toggle("active", el.dataset.emoji === emoji);
        }
      });
      els.emojiPicker.appendChild(emojiItem);
    }
  }

  function bindEvents() {
    els.inspectorForm.addEventListener("submit", (event) => {
      event.preventDefault();
    });
    els.reloadBtn.addEventListener("click", () => loadConfigFromServer(true));
    els.saveBtn.addEventListener("click", () => saveAndSync());

    // Top-level & Folder Toolbar actions
    els.addActionBtn.addEventListener("click", () => createNewTopLevelActionButton());
    els.addFolderBtn.addEventListener("click", () => createNewFolder());
    els.breadcrumbRootBtn.addEventListener("click", () => exitFolder());
    els.backToRootBtn.addEventListener("click", () => exitFolder());
    els.editActiveFolderBtn.addEventListener("click", () => {
      const folder = getActiveFolder();
      if (!folder) {
        return;
      }
      state.editingActiveFolder = true;
      state.selectedChildIndex = -1;
      renderGrid();
      renderInspector();
    });
    els.addChildBtn.addEventListener("click", () => createNewChildButton());

    // Inspector Empty actions
    els.emptyAddBtn.addEventListener("click", () => {
      if (getActiveFolder()) {
        createNewChildButton();
      } else {
        createNewTopLevelActionButton();
      }
    });
    els.emptyAddFolderBtn.addEventListener("click", () => createNewFolder());

    // Enter folder from top-level folder inspector
    els.enterFolderFromInspectorBtn.addEventListener("click", () => {
      const item = getSelectedItem();
      if (isFolderItem(item)) {
        enterFolder(item);
      }
    });

    // Theme controls
    els.themeStyleSelect.addEventListener("change", () => {
      state.theme.style = els.themeStyleSelect.value || DEFAULT_THEME.style;
      setDirty(true);
      applyThemeToDocument();
    });

    els.themeAccentPicker.addEventListener("input", () => {
      state.theme.accent = sanitizeHexColor(els.themeAccentPicker.value, DEFAULT_THEME.accent);
      els.themeAccentHex.value = state.theme.accent;
      setDirty(true);
      applyThemeToDocument();
    });

    els.themeAccentHex.addEventListener("input", () => {
      const val = els.themeAccentHex.value.trim();
      if (HEX_COLOR_RE.test(val)) {
        state.theme.accent = val.toUpperCase();
        setDirty(true);
        applyThemeToDocument();
      }
    });

    els.themeAccentHex.addEventListener("blur", () => {
      els.themeAccentHex.value = sanitizeHexColor(state.theme.accent, DEFAULT_THEME.accent);
    });

    // Quick reorder prev/next
    els.movePrevBtn.addEventListener("click", () => {
      const sel = getCurrentSelection();
      if (sel.scope === "child" && sel.index > 0) {
        reorderChild(sel.index, sel.index - 1);
      } else if (sel.scope === "top" && sel.index > 0) {
        reorderTopLevel(sel.index, sel.index - 1);
      }
    });

    els.moveNextBtn.addEventListener("click", () => {
      const sel = getCurrentSelection();
      if (sel.scope === "child" && sel.index >= 0 && sel.index < sel.parentFolder.children.length - 1) {
        reorderChild(sel.index, sel.index + 1);
      } else if (sel.scope === "top" && sel.index >= 0 && sel.index < state.buttons.length - 1) {
        reorderTopLevel(sel.index, sel.index + 1);
      }
    });

    // Common item inspector inputs
    els.btnIdInput.addEventListener("input", () => {
      const sel = getCurrentSelection();
      if (!sel.item) {
        return;
      }
      sel.item.id = els.btnIdInput.value;
      updateInspectorSubtitle(sel);
      setDirty(true);
      renderSelectedValidation();
    });

    els.btnLabelInput.addEventListener("input", () => {
      const item = getSelectedItem();
      if (!item) {
        return;
      }
      item.label = els.btnLabelInput.value;
      setDirty(true);
      updateSlotCardLive();
      renderSelectedValidation();
    });

    els.btnIconInput.addEventListener("input", () => {
      const item = getSelectedItem();
      if (!item) {
        return;
      }
      item.icon = els.btnIconInput.value;
      els.iconPreviewBox.textContent = item.icon || (isFolderItem(item) ? "📁" : "✨");
      setDirty(true);
      updateSlotCardLive();
      updateInspectorIconFallbackLive(item);
    });

    els.uploadIconBtn.addEventListener("click", () => {
      if (state.isUploadingIcon || !getSelectedItem()) {
        return;
      }
      els.iconImageFileInput.value = "";
      els.iconImageFileInput.click();
    });

    els.iconImageFileInput.addEventListener("change", () => {
      const file = els.iconImageFileInput.files && els.iconImageFileInput.files[0];
      els.iconImageFileInput.value = "";
      if (file) {
        handleIconFileSelected(file);
      }
    });

    els.removeIconImageBtn.addEventListener("click", () => removeSelectedIconImage());

    els.toggleEmojiBtn.addEventListener("click", () => {
      state.emojiPickerOpen = !state.emojiPickerOpen;
      els.emojiPicker.classList.toggle("hidden", !state.emojiPickerOpen);
      els.toggleEmojiBtn.textContent = state.emojiPickerOpen ? "收合常用 Emoji" : "展開常用 Emoji";
    });

    els.btnColorPicker.addEventListener("input", () => {
      const item = getSelectedItem();
      if (!item) {
        return;
      }
      const fallback = isFolderItem(item) ? DEFAULT_FOLDER_COLOR : "#2563EB";
      const hex = sanitizeHexColor(els.btnColorPicker.value, fallback);
      item.color = hex;
      els.btnColorHex.value = hex;
      setDirty(true);
      updateSlotCardLive();
      for (const swatch of els.buttonColorPresets.querySelectorAll(".swatch-btn")) {
        swatch.classList.toggle("active", swatch.dataset.color === hex);
      }
    });

    els.btnColorHex.addEventListener("input", () => {
      const item = getSelectedItem();
      if (!item) {
        return;
      }
      const val = els.btnColorHex.value.trim();
      if (HEX_COLOR_RE.test(val)) {
        const hex = val.toUpperCase();
        item.color = hex;
        els.btnColorPicker.value = hex;
        setDirty(true);
        updateSlotCardLive();
        for (const swatch of els.buttonColorPresets.querySelectorAll(".swatch-btn")) {
          swatch.classList.toggle("active", swatch.dataset.color === hex);
        }
      }
    });

    els.btnColorHex.addEventListener("blur", () => {
      const item = getSelectedItem();
      if (item) {
        const fallback = isFolderItem(item) ? DEFAULT_FOLDER_COLOR : "#2563EB";
        els.btnColorHex.value = sanitizeHexColor(item.color, fallback);
      }
    });

    // Action-only inspector inputs
    for (const segBtn of els.actionTypeGroup.querySelectorAll(".seg-btn")) {
      segBtn.addEventListener("click", () => {
        const item = getSelectedItem();
        if (!item || isFolderItem(item)) {
          return;
        }
        const nextType = segBtn.dataset.type;
        if (!ACTION_META[nextType] || item.action.type === nextType) {
          return;
        }
        item.action.type = nextType;
        if (nextType !== "launch") {
          item.action.args = [];
        }
        setDirty(true);
        updateSlotCardLive();
        renderInspector();
      });
    }

    els.btnTargetInput.addEventListener("input", () => {
      const item = getSelectedItem();
      if (!item || isFolderItem(item)) {
        return;
      }
      item.action.target = els.btnTargetInput.value;
      setDirty(true);
      renderSelectedValidation();
    });

    els.btnArgsInput.addEventListener("input", () => {
      const item = getSelectedItem();
      if (!item || isFolderItem(item)) {
        return;
      }
      item.action.args = parseArgsText(els.btnArgsInput.value);
      setDirty(true);
    });

    els.browseBtn.addEventListener("click", () => openBrowseModal());

    // Delete item (action, folder, or child)
    els.deleteBtn.addEventListener("click", () => {
      const sel = getCurrentSelection();
      if (!sel.item) {
        return;
      }

      if (isFolderItem(sel.item)) {
        const childCount = Array.isArray(sel.item.children) ? sel.item.children.length : 0;
        const folderName = sel.item.label || sel.item.id;
        const confirmMsg =
          childCount > 0
            ? `確定要刪除資料夾「${folderName}」以及其中的 ${childCount} 顆子按鈕嗎？（需按下「儲存並同步手機」才會寫入設定檔）`
            : `確定要刪除資料夾「${folderName}」嗎？（需按下「儲存並同步手機」才會寫入設定檔）`;
        if (!window.confirm(confirmMsg)) {
          return;
        }
        const removedIcons = [
          sel.item.icon_image,
          ...(Array.isArray(sel.item.children) ? sel.item.children.map((c) => c.icon_image) : [])
        ].filter(Boolean);
        state.buttons.splice(sel.index, 1);
        for (const fn of removedIcons) {
          cleanupTempIconIfUnused(fn);
        }
        if (sel.scope === "active-folder") {
          state.activeFolderRef = null;
          state.editingActiveFolder = false;
          state.selectedChildIndex = -1;
        }
        state.selectedIndex =
          state.buttons.length === 0 ? -1 : Math.min(sel.index, state.buttons.length - 1);
        setDirty(true);
        renderGrid();
        renderInspector();
        showToast("已移除資料夾（請記得儲存並同步）", "info");
        return;
      }

      if (sel.scope === "child") {
        const childName = sel.item.label || sel.item.id;
        const confirmed = window.confirm(
          `確定要刪除子按鈕「${childName}」嗎？（需按下「儲存並同步手機」才會寫入設定檔）`
        );
        if (!confirmed) {
          return;
        }
        const removedIcon = sel.item.icon_image;
        const children = sel.parentFolder.children;
        children.splice(sel.index, 1);
        cleanupTempIconIfUnused(removedIcon);
        state.selectedChildIndex =
          children.length === 0 ? -1 : Math.min(sel.index, children.length - 1);
        setDirty(true);
        renderGrid();
        renderInspector();
        showToast("已移除子按鈕（請記得儲存並同步）", "info");
        return;
      }

      const btnName = sel.item.label || sel.item.id;
      const confirmed = window.confirm(
        `確定要刪除按鈕「${btnName}」嗎？（需按下「儲存並同步手機」才會寫入設定檔）`
      );
      if (!confirmed) {
        return;
      }
      const removedIcon = sel.item.icon_image;
      state.buttons.splice(sel.index, 1);
      cleanupTempIconIfUnused(removedIcon);
      state.selectedIndex =
        state.buttons.length === 0 ? -1 : Math.min(sel.index, state.buttons.length - 1);
      setDirty(true);
      renderGrid();
      renderInspector();
      showToast("已移除按鈕（請記得儲存並同步）", "info");
    });

    // Modal events
    els.browseCloseBtn.addEventListener("click", () => closeBrowseModal());
    els.browseCancelBtn.addEventListener("click", () => closeBrowseModal());
    els.browseConfirmBtn.addEventListener("click", () => confirmBrowseSelection());
    els.browseRootBtn.addEventListener("click", () => fetchBrowseDirectory(""));
    els.browseRecoverRootBtn.addEventListener("click", () => fetchBrowseDirectory(""));

    els.browseUpBtn.addEventListener("click", () => {
      if (state.browse.parentPath !== null) {
        fetchBrowseDirectory(state.browse.parentPath);
      } else if (state.browse.currentPath !== "") {
        fetchBrowseDirectory("");
      }
    });

    els.browsePathForm.addEventListener("submit", (event) => {
      event.preventDefault();
      fetchBrowseDirectory(els.browsePathInput.value.trim());
    });

    els.browseFilterInput.addEventListener("input", () => renderBrowseList());

    els.browseModal.addEventListener("click", (event) => {
      if (event.target === els.browseModal) {
        closeBrowseModal();
      }
    });

    window.addEventListener("keydown", (event) => {
      if (event.key === "Escape" && state.browse.open) {
        closeBrowseModal();
      }
      if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === "s") {
        event.preventDefault();
        saveAndSync();
      }
    });

    window.addEventListener("beforeunload", (event) => {
      if (state.isDirty) {
        event.preventDefault();
        event.returnValue = "";
      }
    });
  }

  function init() {
    initStaticPickers();
    bindEvents();
    applyThemeToDocument();
    renderGrid();
    renderInspector();
    loadConfigFromServer(false);
  }

  init();
})();
