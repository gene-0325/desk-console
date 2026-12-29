(() => {
  "use strict";

  const MAX_GRID_SLOTS = 12;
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
      placeholder: "例如：C:\\Users\\Public\\Documents",
      help: "可直接貼上資料夾路徑，或點擊「瀏覽本機…」挑選目錄。"
    }
  };

  const state = {
    buttons: [],
    theme: { ...DEFAULT_THEME },
    connectedClients: 0,
    selectedIndex: -1,
    isDirty: false,
    isSaving: false,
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

    slotCounter: document.getElementById("slotCounter"),
    previewThemeTag: document.getElementById("previewThemeTag"),
    buttonGrid: document.getElementById("buttonGrid"),

    inspectorTitle: document.getElementById("inspectorTitle"),
    inspectorSubtitle: document.getElementById("inspectorSubtitle"),
    inspectorQuickActions: document.getElementById("inspectorQuickActions"),
    movePrevBtn: document.getElementById("movePrevBtn"),
    moveNextBtn: document.getElementById("moveNextBtn"),
    inspectorEmpty: document.getElementById("inspectorEmpty"),
    emptyAddBtn: document.getElementById("emptyAddBtn"),
    inspectorForm: document.getElementById("inspectorForm"),

    btnIdInput: document.getElementById("btnIdInput"),
    btnIdError: document.getElementById("btnIdError"),
    btnLabelInput: document.getElementById("btnLabelInput"),
    btnLabelError: document.getElementById("btnLabelError"),
    btnIconInput: document.getElementById("btnIconInput"),
    iconPreviewBox: document.getElementById("iconPreviewBox"),
    toggleEmojiBtn: document.getElementById("toggleEmojiBtn"),
    emojiPicker: document.getElementById("emojiPicker"),
    btnColorPicker: document.getElementById("btnColorPicker"),
    btnColorHex: document.getElementById("btnColorHex"),
    buttonColorPresets: document.getElementById("buttonColorPresets"),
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

  function normalizeButton(raw, index) {
    const actionObj = raw && typeof raw.action === "object" && raw.action !== null ? raw.action : raw || {};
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
      id: typeof raw?.id === "string" ? raw.id : `btn_${index + 1}`,
      label: typeof raw?.label === "string" ? raw.label : `按鈕 ${index + 1}`,
      icon: typeof raw?.icon === "string" && raw.icon.trim() ? raw.icon : "🚀",
      color: sanitizeHexColor(raw?.color, "#2563EB"),
      action: {
        type,
        target,
        args: type === "launch" ? args : []
      }
    };
  }

  function normalizeTheme(rawTheme) {
    const style =
      rawTheme && typeof rawTheme.style === "string" && rawTheme.style.trim()
        ? rawTheme.style.trim()
        : DEFAULT_THEME.style;
    const accent = sanitizeHexColor(rawTheme?.accent, DEFAULT_THEME.accent);
    return { style, accent };
  }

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

  function ensureThemeStyleOption(styleValue) {
    const exists = Array.from(els.themeStyleSelect.options).some((opt) => opt.value === styleValue);
    if (!exists && styleValue) {
      const opt = document.createElement("option");
      opt.value = styleValue;
      opt.textContent = `自訂風格 (${styleValue})`;
      els.themeStyleSelect.appendChild(opt);
    }
  }

  function generateUniqueId() {
    const existing = new Set(state.buttons.map((b) => b.id.trim()));
    let n = 1;
    while (existing.has(`btn_${n}`)) {
      n += 1;
    }
    return `btn_${n}`;
  }

  function createNewButton() {
    const newBtn = {
      id: generateUniqueId(),
      label: "新按鈕",
      icon: "🚀",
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

  function reorderButton(fromIndex, toIndex) {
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

  function clearDragHighlight() {
    for (const el of els.buttonGrid.querySelectorAll(".drag-over")) {
      el.classList.remove("drag-over");
    }
  }

  function renderGrid() {
    els.buttonGrid.textContent = "";
    const totalSlots = Math.max(MAX_GRID_SLOTS, state.buttons.length);
    els.slotCounter.textContent = `${state.buttons.length} / ${MAX_GRID_SLOTS} 格`;

    for (let i = 0; i < totalSlots; i += 1) {
      const btn = state.buttons[i];
      const slot = document.createElement("div");
      slot.setAttribute("role", "listitem");
      slot.dataset.slotIndex = String(i);

      if (btn) {
        slot.className = "grid-slot occupied";
        if (i === state.selectedIndex) {
          slot.classList.add("selected");
        }
        slot.draggable = true;
        slot.tabIndex = 0;
        slot.title = `${btn.label || btn.id}（點擊編輯、拖曳排序）`;

        const safeColor = sanitizeHexColor(btn.color, "#2563EB");
        slot.style.setProperty("--card-tint", hexToRgba(safeColor, 0.32));
        slot.style.setProperty("--card-glow", hexToRgba(safeColor, 0.45));

        const idxEl = document.createElement("span");
        idxEl.className = "slot-index";
        idxEl.textContent = String(i + 1);

        const typeBadge = document.createElement("span");
        typeBadge.className = "slot-type-badge";
        typeBadge.textContent = (ACTION_META[btn.action.type] || ACTION_META.launch).badge;

        const iconEl = document.createElement("div");
        iconEl.className = "slot-icon";
        iconEl.textContent = btn.icon || "✨";

        const labelEl = document.createElement("div");
        labelEl.className = "slot-label";
        labelEl.textContent = btn.label || "(未命名)";

        slot.append(idxEl, typeBadge, iconEl, labelEl);

        slot.addEventListener("click", () => {
          state.selectedIndex = i;
          renderGrid();
          renderInspector();
        });

        slot.addEventListener("keydown", (event) => {
          if (event.key === "Enter" || event.key === " ") {
            event.preventDefault();
            state.selectedIndex = i;
            renderGrid();
            renderInspector();
          }
        });

        slot.addEventListener("dragstart", (event) => {
          state.dragFromIndex = i;
          slot.classList.add("dragging");
          if (event.dataTransfer) {
            event.dataTransfer.effectAllowed = "move";
            event.dataTransfer.setData("text/plain", String(i));
          }
        });

        slot.addEventListener("dragend", () => {
          state.dragFromIndex = null;
          slot.classList.remove("dragging");
          clearDragHighlight();
        });
      } else {
        slot.className = "grid-slot empty";
        slot.tabIndex = 0;
        slot.title = "新增按鈕";

        const plusEl = document.createElement("div");
        plusEl.className = "slot-add-plus";
        plusEl.textContent = "＋";

        const addTextEl = document.createElement("div");
        addTextEl.className = "slot-add-text";
        addTextEl.textContent = "新增按鈕";

        slot.append(plusEl, addTextEl);

        slot.addEventListener("click", () => {
          createNewButton();
        });

        slot.addEventListener("keydown", (event) => {
          if (event.key === "Enter" || event.key === " ") {
            event.preventDefault();
            createNewButton();
          }
        });
      }

      slot.addEventListener("dragover", (event) => {
        if (state.dragFromIndex === null) {
          return;
        }
        event.preventDefault();
        if (event.dataTransfer) {
          event.dataTransfer.dropEffect = "move";
        }
        if (state.dragFromIndex !== i) {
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
          reorderButton(state.dragFromIndex, i);
          state.dragFromIndex = null;
        }
      });

      els.buttonGrid.appendChild(slot);
    }
  }

  function updateSlotCardLive(index) {
    const btn = state.buttons[index];
    const slot = els.buttonGrid.querySelector(`.grid-slot.occupied[data-slot-index="${index}"]`);
    if (!btn || !slot) {
      renderGrid();
      return;
    }
    const safeColor = sanitizeHexColor(btn.color, "#2563EB");
    slot.style.setProperty("--card-tint", hexToRgba(safeColor, 0.32));
    slot.style.setProperty("--card-glow", hexToRgba(safeColor, 0.45));
    const iconEl = slot.querySelector(".slot-icon");
    const labelEl = slot.querySelector(".slot-label");
    const badgeEl = slot.querySelector(".slot-type-badge");
    if (iconEl) {
      iconEl.textContent = btn.icon || "✨";
    }
    if (labelEl) {
      labelEl.textContent = btn.label || "(未命名)";
    }
    if (badgeEl) {
      badgeEl.textContent = (ACTION_META[btn.action.type] || ACTION_META.launch).badge;
    }
  }

  function getSelectedButton() {
    if (state.selectedIndex < 0 || state.selectedIndex >= state.buttons.length) {
      return null;
    }
    return state.buttons[state.selectedIndex];
  }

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

  function validateSingleButton(btn, index) {
    const errors = { id: "", label: "", target: "" };
    const trimmedId = (btn.id || "").trim();
    if (!trimmedId) {
      errors.id = "按鈕 ID 不可為空";
    } else {
      const duplicate = state.buttons.some(
        (other, idx) => idx !== index && (other.id || "").trim() === trimmedId
      );
      if (duplicate) {
        errors.id = `按鈕 ID「${trimmedId}」重複，請使用唯一名稱`;
      }
    }

    if (!(btn.label || "").trim()) {
      errors.label = "顯示名稱不可為空";
    }

    const trimmedTarget = (btn.action?.target || "").trim();
    if (!trimmedTarget) {
      errors.target = "目標路徑或網址不可為空";
    } else if (btn.action.type === "url") {
      errors.target = validateActionUrl(trimmedTarget);
    }
    return errors;
  }

  function renderSelectedValidation() {
    const btn = getSelectedButton();
    if (!btn) {
      return;
    }
    const errs = validateSingleButton(btn, state.selectedIndex);
    setFieldError(els.btnIdInput, els.btnIdError, errs.id);
    setFieldError(els.btnLabelInput, els.btnLabelError, errs.label);
    setFieldError(els.btnTargetInput, els.btnTargetError, errs.target);
  }

  function renderInspector() {
    const btn = getSelectedButton();
    if (!btn) {
      els.inspectorTitle.textContent = "按鈕編輯";
      els.inspectorSubtitle.textContent = "選擇左側按鈕進行設定";
      els.inspectorQuickActions.classList.add("hidden");
      els.inspectorEmpty.classList.remove("hidden");
      els.inspectorForm.classList.add("hidden");
      return;
    }

    els.inspectorTitle.textContent = `編輯第 ${state.selectedIndex + 1} 格按鈕`;
    els.inspectorSubtitle.textContent = `ID：${btn.id || "(未設定)"}`;
    els.inspectorQuickActions.classList.remove("hidden");
    els.movePrevBtn.disabled = state.selectedIndex <= 0;
    els.moveNextBtn.disabled = state.selectedIndex >= state.buttons.length - 1;

    els.inspectorEmpty.classList.add("hidden");
    els.inspectorForm.classList.remove("hidden");

    els.btnIdInput.value = btn.id;
    els.btnLabelInput.value = btn.label;
    els.btnIconInput.value = btn.icon;
    els.iconPreviewBox.textContent = btn.icon || "✨";

    const safeColor = sanitizeHexColor(btn.color, "#2563EB");
    els.btnColorPicker.value = safeColor;
    els.btnColorHex.value = safeColor;

    for (const swatch of els.buttonColorPresets.querySelectorAll(".swatch-btn")) {
      swatch.classList.toggle("active", swatch.dataset.color === safeColor);
    }

    for (const emojiBtn of els.emojiPicker.querySelectorAll(".emoji-btn")) {
      emojiBtn.classList.toggle("active", emojiBtn.dataset.emoji === btn.icon);
    }

    const actionType = ACTION_META[btn.action.type] ? btn.action.type : "launch";
    const meta = ACTION_META[actionType];

    for (const segBtn of els.actionTypeGroup.querySelectorAll(".seg-btn")) {
      const active = segBtn.dataset.type === actionType;
      segBtn.classList.toggle("active", active);
      segBtn.setAttribute("aria-checked", active ? "true" : "false");
    }

    els.targetLabel.textContent = "";
    els.targetLabel.append(document.createTextNode(`${meta.targetLabel} `));
    const reqSpan = document.createElement("span");
    reqSpan.className = "req";
    reqSpan.textContent = "*";
    els.targetLabel.append(reqSpan);

    els.btnTargetInput.placeholder = meta.placeholder;
    els.btnTargetInput.value = btn.action.target || "";
    els.targetHelpText.textContent = meta.help;

    const showBrowse = actionType === "launch" || actionType === "folder";
    els.browseBtn.classList.toggle("hidden", !showBrowse);
    els.launchArgsField.classList.toggle("hidden", actionType !== "launch");
    els.btnArgsInput.value = Array.isArray(btn.action.args) ? btn.action.args.join("\n") : "";

    renderSelectedValidation();
  }

  function parseArgsText(text) {
    return text
      .split(/\r?\n/)
      .map((line) => line.trim())
      .filter((line) => line.length > 0);
  }

  function buildSavePayload() {
    return {
      buttons: state.buttons.map((btn) => {
        const type = ACTION_META[btn.action.type] ? btn.action.type : "launch";
        const action = {
          type,
          target: (btn.action.target || "").trim()
        };
        if (type === "launch") {
          action.args = Array.isArray(btn.action.args)
            ? btn.action.args.map((a) => String(a).trim()).filter((a) => a.length > 0)
            : [];
        }
        return {
          id: (btn.id || "").trim(),
          label: (btn.label || "").trim(),
          icon: (btn.icon || "").trim() || "✨",
          color: sanitizeHexColor(btn.color, "#2563EB"),
          action
        };
      }),
      theme: {
        style: state.theme.style || DEFAULT_THEME.style,
        accent: sanitizeHexColor(state.theme.accent, DEFAULT_THEME.accent)
      }
    };
  }

  function validateAllBeforeSave() {
    const summaryErrors = [];
    let firstBadIndex = -1;

    for (let i = 0; i < state.buttons.length; i += 1) {
      const btn = state.buttons[i];
      const errs = validateSingleButton(btn, i);
      const msgs = [errs.id, errs.label, errs.target].filter(Boolean);
      if (msgs.length > 0) {
        if (firstBadIndex === -1) {
          firstBadIndex = i;
        }
        summaryErrors.push(`第 ${i + 1} 格（${btn.label || btn.id || "未命名"}）：${msgs.join("；")}`);
      }
    }

    if (firstBadIndex !== -1) {
      state.selectedIndex = firstBadIndex;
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
        return data.detail.map((d) => d?.msg || JSON.stringify(d)).join("；");
      }
      if (typeof data?.message === "string") {
        return data.message;
      }
    } catch {
      // Fallback to status text below.
    }
    return `伺服器回傳錯誤（HTTP ${response.status}）`;
  }

  async function loadConfigFromServer(isManualReload = false) {
    if (isManualReload && state.isDirty) {
      const confirmed = window.confirm("您有尚未儲存的變更，重新載入將會捨棄這些修改。確定要重新載入嗎？");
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
      state.buttons = rawButtons.map((b, idx) => normalizeButton(b, idx));
      state.theme = normalizeTheme(data?.theme);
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
      showBanner("載入按鈕設定失敗", [msg, "請確認 pc-agent 正在本機執行且從 localhost 開啟編輯器。"], "error");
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
        const prevSelectedId = getSelectedButton()?.id;
        state.buttons = result.buttons.map((b, idx) => normalizeButton(b, idx));
        if (prevSelectedId) {
          const matched = state.buttons.findIndex((b) => b.id === prevSelectedId);
          state.selectedIndex = matched >= 0 ? matched : Math.min(state.selectedIndex, state.buttons.length - 1);
        }
      }
      if (result?.theme) {
        state.theme = normalizeTheme(result.theme);
      }

      const notified = Number.isFinite(result?.notified_clients)
        ? result.notified_clients
        : state.connectedClients;
      updateConnectionStatus(notified, false);
      setDirty(false);
      applyThemeToDocument();
      renderGrid();
      renderInspector();

      showToast(`儲存成功！已同步 ${notified} 台已連線手機`, "success");

      if (Array.isArray(result?.warnings) && result.warnings.length > 0) {
        showBanner("已儲存，但有以下路徑提醒（不影響儲存）：", result.warnings, "warning");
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
    const filtered = state.browse.entries.filter((entry) =>
      !query || (entry.name || "").toLowerCase().includes(query)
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
      state.browse.parentPath =
        typeof data?.parent_path === "string" ? data.parent_path : null;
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
      showBrowseError(err instanceof Error ? err.message : "無法讀取該目錄，請確認權限或路徑是否正確。");
    }
  }

  function openBrowseModal() {
    const btn = getSelectedButton();
    if (!btn) {
      return;
    }
    const mode = btn.action.type === "folder" ? "folder" : "file";
    state.browse.open = true;
    state.browse.mode = mode;

    if (mode === "folder") {
      els.browseModalTitle.textContent = "選擇本機資料夾";
      els.browseModalHint.textContent = "點選資料夾後按確認，或雙擊進入子資料夾；也可直接選擇目前目錄";
      els.browseConfirmBtn.textContent = "選擇此資料夾";
    } else {
      els.browseModalTitle.textContent = "選擇本機程式或捷徑";
      els.browseModalHint.textContent = "點擊資料夾展開瀏覽，點選 .exe、.lnk、.url 捷徑或檔案後按確認（可雙擊直接選取）";
      els.browseConfirmBtn.textContent = "選擇此檔案";
    }

    els.browseModal.classList.remove("hidden");
    const initialPath = guessInitialBrowsePath(btn.action.target, mode);
    fetchBrowseDirectory(initialPath, true);
  }

  function closeBrowseModal() {
    state.browse.open = false;
    els.browseModal.classList.add("hidden");
  }

  function confirmBrowseSelection() {
    const btn = getSelectedButton();
    if (!btn) {
      closeBrowseModal();
      return;
    }
    const chosen =
      state.browse.selectedPath ||
      (state.browse.mode === "folder" ? state.browse.currentPath : "");
    if (!chosen) {
      return;
    }
    btn.action.target = chosen;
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
      swatch.setAttribute("aria-label", `套用按鈕底色 ${color}`);
      swatch.style.backgroundColor = color;
      swatch.addEventListener("click", () => {
        const btn = getSelectedButton();
        if (!btn) {
          return;
        }
        btn.color = color;
        els.btnColorPicker.value = color;
        els.btnColorHex.value = color;
        setDirty(true);
        updateSlotCardLive(state.selectedIndex);
        renderInspector();
      });
      els.buttonColorPresets.appendChild(swatch);
    }

    els.emojiPicker.textContent = "";
    for (const emoji of EMOJI_PRESETS) {
      const item = document.createElement("button");
      item.type = "button";
      item.className = "emoji-btn";
      item.dataset.emoji = emoji;
      item.textContent = emoji;
      item.title = `選擇圖示 ${emoji}`;
      item.addEventListener("click", () => {
        const btn = getSelectedButton();
        if (!btn) {
          return;
        }
        btn.icon = emoji;
        els.btnIconInput.value = emoji;
        els.iconPreviewBox.textContent = emoji;
        setDirty(true);
        updateSlotCardLive(state.selectedIndex);
        for (const el of els.emojiPicker.querySelectorAll(".emoji-btn")) {
          el.classList.toggle("active", el.dataset.emoji === emoji);
        }
      });
      els.emojiPicker.appendChild(item);
    }
  }

  function bindEvents() {
    els.inspectorForm.addEventListener("submit", (event) => {
      event.preventDefault();
    });
    els.reloadBtn.addEventListener("click", () => loadConfigFromServer(true));
    els.saveBtn.addEventListener("click", () => saveAndSync());
    els.emptyAddBtn.addEventListener("click", () => createNewButton());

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

    els.movePrevBtn.addEventListener("click", () => {
      if (state.selectedIndex > 0) {
        reorderButton(state.selectedIndex, state.selectedIndex - 1);
      }
    });

    els.moveNextBtn.addEventListener("click", () => {
      if (state.selectedIndex >= 0 && state.selectedIndex < state.buttons.length - 1) {
        reorderButton(state.selectedIndex, state.selectedIndex + 1);
      }
    });

    els.btnIdInput.addEventListener("input", () => {
      const btn = getSelectedButton();
      if (!btn) {
        return;
      }
      btn.id = els.btnIdInput.value;
      els.inspectorSubtitle.textContent = `ID：${btn.id || "(未設定)"}`;
      setDirty(true);
      renderSelectedValidation();
    });

    els.btnLabelInput.addEventListener("input", () => {
      const btn = getSelectedButton();
      if (!btn) {
        return;
      }
      btn.label = els.btnLabelInput.value;
      setDirty(true);
      updateSlotCardLive(state.selectedIndex);
      renderSelectedValidation();
    });

    els.btnIconInput.addEventListener("input", () => {
      const btn = getSelectedButton();
      if (!btn) {
        return;
      }
      btn.icon = els.btnIconInput.value;
      els.iconPreviewBox.textContent = btn.icon || "✨";
      setDirty(true);
      updateSlotCardLive(state.selectedIndex);
    });

    els.toggleEmojiBtn.addEventListener("click", () => {
      state.emojiPickerOpen = !state.emojiPickerOpen;
      els.emojiPicker.classList.toggle("hidden", !state.emojiPickerOpen);
      els.toggleEmojiBtn.textContent = state.emojiPickerOpen ? "收合常用 Emoji" : "展開常用 Emoji";
    });

    els.btnColorPicker.addEventListener("input", () => {
      const btn = getSelectedButton();
      if (!btn) {
        return;
      }
      const hex = sanitizeHexColor(els.btnColorPicker.value, "#2563EB");
      btn.color = hex;
      els.btnColorHex.value = hex;
      setDirty(true);
      updateSlotCardLive(state.selectedIndex);
      for (const swatch of els.buttonColorPresets.querySelectorAll(".swatch-btn")) {
        swatch.classList.toggle("active", swatch.dataset.color === hex);
      }
    });

    els.btnColorHex.addEventListener("input", () => {
      const btn = getSelectedButton();
      if (!btn) {
        return;
      }
      const val = els.btnColorHex.value.trim();
      if (HEX_COLOR_RE.test(val)) {
        const hex = val.toUpperCase();
        btn.color = hex;
        els.btnColorPicker.value = hex;
        setDirty(true);
        updateSlotCardLive(state.selectedIndex);
        for (const swatch of els.buttonColorPresets.querySelectorAll(".swatch-btn")) {
          swatch.classList.toggle("active", swatch.dataset.color === hex);
        }
      }
    });

    els.btnColorHex.addEventListener("blur", () => {
      const btn = getSelectedButton();
      if (btn) {
        els.btnColorHex.value = sanitizeHexColor(btn.color, "#2563EB");
      }
    });

    for (const segBtn of els.actionTypeGroup.querySelectorAll(".seg-btn")) {
      segBtn.addEventListener("click", () => {
        const btn = getSelectedButton();
        if (!btn) {
          return;
        }
        const nextType = segBtn.dataset.type;
        if (!ACTION_META[nextType] || btn.action.type === nextType) {
          return;
        }
        btn.action.type = nextType;
        if (nextType !== "launch") {
          btn.action.args = [];
        }
        setDirty(true);
        updateSlotCardLive(state.selectedIndex);
        renderInspector();
      });
    }

    els.btnTargetInput.addEventListener("input", () => {
      const btn = getSelectedButton();
      if (!btn) {
        return;
      }
      btn.action.target = els.btnTargetInput.value;
      setDirty(true);
      renderSelectedValidation();
    });

    els.btnArgsInput.addEventListener("input", () => {
      const btn = getSelectedButton();
      if (!btn) {
        return;
      }
      btn.action.args = parseArgsText(els.btnArgsInput.value);
      setDirty(true);
    });

    els.browseBtn.addEventListener("click", () => openBrowseModal());

    els.deleteBtn.addEventListener("click", () => {
      const btn = getSelectedButton();
      if (!btn) {
        return;
      }
      const confirmed = window.confirm(`確定要刪除按鈕「${btn.label || btn.id}」嗎？（需按下「儲存並同步手機」才會寫入設定檔）`);
      if (!confirmed) {
        return;
      }
      state.buttons.splice(state.selectedIndex, 1);
      if (state.buttons.length === 0) {
        state.selectedIndex = -1;
      } else {
        state.selectedIndex = Math.min(state.selectedIndex, state.buttons.length - 1);
      }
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
