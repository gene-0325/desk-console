"""Desk Console PC agent: LAN WebSocket service and localhost-only management API."""

from __future__ import annotations

import asyncio
import hmac
import ipaddress
import json
import logging
import os
import re
import secrets
import shutil
import socket
import string
import tempfile
import time
from contextlib import asynccontextmanager
from datetime import datetime
from pathlib import Path
from typing import Any

import uvicorn
import yaml
from fastapi import Body, FastAPI, HTTPException, Request, WebSocket, WebSocketDisconnect
from fastapi.responses import FileResponse, RedirectResponse

from actions import ActionExecutor, clean_path_target, validate_action_url
from ai_sessions import AiSessionCollector
from agy_usage import AgyUsageCache
from approvals import (
    ApprovalConflictError,
    ApprovalStore,
    DEFAULT_AUDIT_LOG_PATH,
    DEFAULT_TTL_SECONDS,
    MAX_TTL_SECONDS,
    MAX_WAIT_TIMEOUT_SECONDS,
    MIN_TTL_SECONDS,
)
from icons import (
    MAX_ICON_BYTES,
    IconError,
    cleanup_unreferenced_icons,
    collect_referenced_icons,
    delete_icon_file,
    is_valid_icon_filename,
    mime_type_for_icon_filename,
    resolve_icon_path,
    save_icon_bytes,
)
from metrics import MetricsCollector
from orca_watcher import OrcaInboxWatcher

BASE_DIR = Path(__file__).resolve().parent
ADMIN_DIR = (BASE_DIR.parent / "admin").resolve()
ICONS_DIR = BASE_DIR / "icons"
CONFIG_PATH = BASE_DIR / "config.yaml"
EXAMPLE_PATH = BASE_DIR / "config.example.yaml"
PROTOCOL_VERSION = "0.9"
SERVER_VERSION = "0.2.0"

DEFAULT_THEME: dict[str, str] = {
    "style": "dark_glass",
    "accent": "#38BDF8",
}
PLACEHOLDER_TOKENS = {"", "REPLACE_ON_FIRST_RUN", "CHANGE_ME_RANDOM_TOKEN"}
HEX_COLOR_RE = re.compile(r"^#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6})$")
VALID_BUTTON_KINDS = {"action", "folder"}
MAX_FOLDER_CHILDREN = 11
VALID_ACTION_TYPES = {"launch", "url", "folder"}
VALID_BROWSE_MODES = {"file", "folder", "all"}
MAX_BACKUPS = 5

logger = logging.getLogger("pc_agent")


class ConnectionManager:
    """Tracks authenticated WebSocket clients for live `buttons_updated`, `metrics`, and `ai_sessions` broadcasts."""

    def __init__(self) -> None:
        self.clients: set[WebSocket] = set()
        self._client_joined: asyncio.Event | None = None

    def _get_join_event(self) -> asyncio.Event:
        if self._client_joined is None:
            self._client_joined = asyncio.Event()
        return self._client_joined

    async def add(self, ws: WebSocket) -> None:
        self.clients.add(ws)
        self._get_join_event().set()

    def remove(self, ws: WebSocket) -> None:
        self.clients.discard(ws)

    async def wait_for_client(self) -> None:
        event = self._get_join_event()
        while len(self.clients) == 0:
            event.clear()
            await event.wait()

    async def wait_interval_or_join(self, timeout: float) -> bool:
        event = self._get_join_event()
        event.clear()
        try:
            await asyncio.wait_for(event.wait(), timeout=timeout)
            return True
        except asyncio.TimeoutError:
            return False

    @property
    def count(self) -> int:
        return len(self.clients)

    async def broadcast(self, payload: dict[str, Any]) -> int:
        notified = 0
        for ws in list(self.clients):
            try:
                await ws.send_json(payload)
                notified += 1
            except Exception:
                self.remove(ws)
        return notified


def local_only(request: Request) -> bool:
    """Allow strictly loopback TCP peers, ignoring spoofable proxy headers."""
    if request.client is None or not request.client.host:
        return False
    try:
        addr = ipaddress.ip_address(request.client.host)
    except ValueError:
        return False
    if addr.is_loopback:
        return True
    if isinstance(addr, ipaddress.IPv6Address) and addr.ipv4_mapped is not None:
        return addr.ipv4_mapped.is_loopback
    return False


def _require_localhost(request: Request) -> None:
    if not local_only(request):
        raise HTTPException(status_code=403, detail="Admin API is only accessible from localhost")


def _require_loopback_or_bearer(request: Request, expected_token: str) -> None:
    """Allow loopback previews directly; require constant-time Bearer token for LAN requests."""
    if local_only(request):
        return
    auth_header = request.headers.get("authorization", "")
    scheme, _, credential = auth_header.partition(" ")
    if (
        scheme.lower() != "bearer"
        or not credential
        or not expected_token
        or not hmac.compare_digest(credential, expected_token)
    ):
        logger.warning("Unauthorized icon request from non-loopback client")
        raise HTTPException(
            status_code=401,
            detail="Unauthorized",
            headers={"WWW-Authenticate": "Bearer"},
        )


def _require_relay_auth(request: Request, expected_relay_token: str) -> None:
    """Enforce Layer 1 (loopback-only -> 403) and Layer 2 (relay_token constant-time -> 401)."""
    if not local_only(request):
        raise HTTPException(
            status_code=403,
            detail="Approvals relay API is only accessible from localhost",
        )

    provided = ""
    if "x-relay-token" in request.headers:
        provided = request.headers.get("x-relay-token", "").strip()
    else:
        auth_header = request.headers.get("authorization", "")
        scheme, _, credential = auth_header.partition(" ")
        if scheme.lower() == "bearer" and credential:
            provided = credential.strip()

    if (
        not provided
        or not expected_relay_token
        or not hmac.compare_digest(provided, expected_relay_token)
    ):
        logger.warning("Unauthorized approvals relay API request")
        raise HTTPException(
            status_code=401,
            detail="Unauthorized",
            headers={"WWW-Authenticate": "Bearer"},
        )


def _normalize_approvals_config(
    raw_approvals: Any,
    *,
    generate_token: bool = False,
) -> tuple[dict[str, Any], bool]:
    """Normalize config.yaml approvals section and optionally generate a missing relay_token."""
    base = dict(raw_approvals) if isinstance(raw_approvals, dict) else {}
    generated = False

    raw_relay_token = base.get("relay_token")
    if _is_valid_token(raw_relay_token):
        relay_token = str(raw_relay_token).strip()
    elif generate_token:
        relay_token = secrets.token_urlsafe(32)
        generated = True
    else:
        relay_token = ""

    raw_ttl = base.get("ttl_seconds", DEFAULT_TTL_SECONDS)
    if isinstance(raw_ttl, bool) or not isinstance(raw_ttl, int):
        ttl_seconds = DEFAULT_TTL_SECONDS
    elif raw_ttl < MIN_TTL_SECONDS or raw_ttl > MAX_TTL_SECONDS:
        ttl_seconds = DEFAULT_TTL_SECONDS
    else:
        ttl_seconds = raw_ttl

    raw_auto_deny = base.get("auto_deny_on_timeout", False)
    auto_deny = bool(raw_auto_deny) if isinstance(raw_auto_deny, bool) else False

    raw_allow_enabled = base.get("allow_enabled", True)
    allow_enabled = bool(raw_allow_enabled) if isinstance(raw_allow_enabled, bool) else True

    normalized = dict(base)
    normalized["relay_token"] = relay_token
    normalized["ttl_seconds"] = ttl_seconds
    normalized["auto_deny_on_timeout"] = auto_deny
    normalized["allow_enabled"] = allow_enabled
    return normalized, generated


def normalize_theme(raw_theme: Any, *, strict: bool = False) -> dict[str, str]:
    """Normalize or validate the Protocol v0.3 theme object."""
    if raw_theme is None:
        return dict(DEFAULT_THEME)
    if not isinstance(raw_theme, dict):
        if strict:
            raise HTTPException(status_code=400, detail="theme must be an object with style and accent")
        return dict(DEFAULT_THEME)

    raw_style = raw_theme.get("style", DEFAULT_THEME["style"])
    if not isinstance(raw_style, str) or not raw_style.strip():
        if strict:
            raise HTTPException(status_code=400, detail="theme.style must be a non-empty string")
        style = DEFAULT_THEME["style"]
    else:
        style = raw_style.strip()

    raw_accent = raw_theme.get("accent", DEFAULT_THEME["accent"])
    if not isinstance(raw_accent, str) or not HEX_COLOR_RE.match(raw_accent.strip()):
        if strict:
            raise HTTPException(status_code=400, detail="theme.accent must be a valid hex color (#RGB or #RRGGBB)")
        accent = DEFAULT_THEME["accent"]
    else:
        accent = raw_accent.strip().upper()

    return {"style": style, "accent": accent}


def _normalize_icon_image(raw: Any) -> str | None:
    if raw is None or not isinstance(raw, str):
        return None
    cleaned = raw.strip()
    return cleaned if cleaned else None


def _normalize_loaded_button(item: dict[str, Any], *, allow_folder: bool = True) -> dict[str, Any]:
    """Normalize a config button or folder (nested or legacy flat/list-target) into canonical shape."""
    raw_kind = item.get("kind")
    if raw_kind is None or (isinstance(raw_kind, str) and not raw_kind.strip()):
        btn_kind = "action"
    elif isinstance(raw_kind, str):
        btn_kind = raw_kind.strip()
    else:
        raise ValueError("Button kind must be 'action' or 'folder'")

    if btn_kind not in VALID_BUTTON_KINDS:
        raise ValueError(f"Unsupported button kind: '{btn_kind}'")

    icon_image = _normalize_icon_image(item.get("icon_image"))

    if btn_kind == "folder":
        if not allow_folder:
            raise ValueError("Nested folders are not supported; max folder depth is 1")
        raw_children = item.get("children")
        if raw_children is None:
            children_list: list[Any] = []
        elif isinstance(raw_children, list):
            children_list = raw_children
        else:
            raise ValueError("Folder children must be a list")
        children = [
            _normalize_loaded_button(child, allow_folder=False)
            for child in children_list
            if isinstance(child, dict)
        ]
        folder_btn: dict[str, Any] = {
            "id": str(item.get("id", "")),
            "kind": "folder",
            "label": str(item.get("label", "")),
            "icon": str(item.get("icon", "")),
            "color": str(item.get("color", "#2563EB")),
            "children": children,
        }
        if icon_image is not None:
            folder_btn["icon_image"] = icon_image
        return folder_btn

    raw_action = item.get("action") if isinstance(item.get("action"), dict) else item
    action_type = str(raw_action.get("type", "launch")).strip()
    raw_target = raw_action.get("target", "")
    raw_args = raw_action.get("args")

    if action_type == "launch" and isinstance(raw_target, list):
        parts = [str(x) for x in raw_target if isinstance(x, str) and x.strip()]
        target = parts[0] if parts else ""
        args = parts[1:] if raw_args is None else [str(x) for x in raw_args if isinstance(x, str)]
    else:
        target = raw_target if isinstance(raw_target, str) else ""
        args = [str(x) for x in raw_args] if isinstance(raw_args, list) else []

    action: dict[str, Any] = {"type": action_type, "target": target}
    if action_type == "launch":
        action["args"] = args

    action_btn: dict[str, Any] = {
        "id": str(item.get("id", "")),
        "kind": "action",
        "label": str(item.get("label", "")),
        "icon": str(item.get("icon", "")),
        "color": str(item.get("color", "#2563EB")),
        "action": action,
    }
    if icon_image is not None:
        action_btn["icon_image"] = icon_image
    return action_btn


def _display_button(button: dict[str, Any], *, allow_folder: bool = True) -> dict[str, Any]:
    """Build display-only metadata for a single button or folder (never leaking action/target/args)."""
    raw_kind = button.get("kind")
    kind = raw_kind.strip() if isinstance(raw_kind, str) and raw_kind.strip() else "action"
    icon_image = _normalize_icon_image(button.get("icon_image"))
    safe_icon_image = icon_image if is_valid_icon_filename(icon_image) else None

    if kind == "folder" and allow_folder:
        raw_children = button.get("children")
        children_list = raw_children if isinstance(raw_children, list) else []
        display_folder: dict[str, Any] = {
            "id": str(button.get("id", "")),
            "kind": "folder",
            "label": str(button.get("label", "")),
            "icon": str(button.get("icon", "")),
            "color": str(button.get("color", "#2563EB")),
            "children": [
                _display_button(child, allow_folder=False)
                for child in children_list
                if isinstance(child, dict) and child.get("kind", "action") != "folder"
            ],
        }
        if safe_icon_image is not None:
            display_folder["icon_image"] = safe_icon_image
        return display_folder

    display_action: dict[str, Any] = {
        "id": str(button.get("id", "")),
        "kind": "action",
        "label": str(button.get("label", "")),
        "icon": str(button.get("icon", "")),
        "color": str(button.get("color", "#2563EB")),
    }
    if safe_icon_image is not None:
        display_action["icon_image"] = safe_icon_image
    return display_action


def _display_buttons(buttons: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Return display-only button/folder metadata for WebSocket `welcome` / `buttons_updated`."""
    return [_display_button(button, allow_folder=True) for button in buttons if isinstance(button, dict)]


def _validate_and_clean_button_item(
    item: Any,
    idx: int,
    *,
    seen_ids: set[str],
    warnings: list[str],
    allow_folder: bool,
    icons_dir: Path | None = None,
) -> dict[str, Any]:
    if not isinstance(item, dict):
        raise HTTPException(status_code=400, detail=f"Button at index {idx} must be an object")

    raw_id = item.get("id")
    if not isinstance(raw_id, str) or not raw_id.strip():
        raise HTTPException(status_code=400, detail=f"Button at index {idx} must have a non-empty id")
    btn_id = raw_id.strip()
    if btn_id in seen_ids:
        raise HTTPException(status_code=400, detail=f"Duplicate button id: '{btn_id}'")
    seen_ids.add(btn_id)

    raw_kind = item.get("kind")
    if raw_kind is None:
        btn_kind = "action"
    elif isinstance(raw_kind, str) and raw_kind.strip() in VALID_BUTTON_KINDS:
        btn_kind = raw_kind.strip()
    else:
        raise HTTPException(
            status_code=400,
            detail=f"Button '{btn_id}' has unsupported kind: must be 'action' or 'folder'",
        )

    if btn_kind == "folder" and not allow_folder:
        raise HTTPException(
            status_code=400,
            detail="Nested folders are not supported; max folder depth is 1",
        )

    raw_label = item.get("label")
    if not isinstance(raw_label, str) or not raw_label.strip():
        raise HTTPException(status_code=400, detail=f"Button '{btn_id}' must have a non-empty label")
    label = raw_label.strip()

    raw_icon = item.get("icon", "")
    if not isinstance(raw_icon, str):
        raise HTTPException(status_code=400, detail=f"Button '{btn_id}' icon must be a string")
    icon = raw_icon.strip()

    raw_icon_image = item.get("icon_image")
    icon_image: str | None = None
    if raw_icon_image is not None:
        if not isinstance(raw_icon_image, str):
            raise HTTPException(status_code=400, detail=f"Button '{btn_id}' icon_image must be a string or null")
        stripped_icon_image = raw_icon_image.strip()
        if stripped_icon_image:
            if not is_valid_icon_filename(stripped_icon_image):
                raise HTTPException(
                    status_code=400,
                    detail=f"Button '{btn_id}' icon_image must be a valid icon filename",
                )
            icon_image = stripped_icon_image
            if icons_dir is not None and not (icons_dir / icon_image).is_file():
                warnings.append(f"Button '{btn_id}': icon image does not currently exist ({icon_image})")

    raw_color = item.get("color", "#2563EB")
    if not isinstance(raw_color, str) or not HEX_COLOR_RE.match(raw_color.strip()):
        raise HTTPException(status_code=400, detail=f"Button '{btn_id}' color must be a valid hex color")
    color = raw_color.strip().upper()

    if btn_kind == "folder":
        raw_children = item.get("children", [])
        if raw_children is None:
            raw_children = []
        if not isinstance(raw_children, list):
            raise HTTPException(status_code=400, detail=f"Folder '{btn_id}' children must be a list")
        if len(raw_children) > MAX_FOLDER_CHILDREN:
            raise HTTPException(
                status_code=400,
                detail=f"Folder '{btn_id}' can contain at most {MAX_FOLDER_CHILDREN} child buttons",
            )
        cleaned_children = [
            _validate_and_clean_button_item(
                child,
                child_idx,
                seen_ids=seen_ids,
                warnings=warnings,
                allow_folder=False,
                icons_dir=icons_dir,
            )
            for child_idx, child in enumerate(raw_children)
        ]
        cleaned_folder: dict[str, Any] = {
            "id": btn_id,
            "kind": "folder",
            "label": label,
            "icon": icon,
            "color": color,
            "children": cleaned_children,
        }
        if icon_image is not None:
            cleaned_folder["icon_image"] = icon_image
        return cleaned_folder

    if "children" in item and item["children"] is not None:
        raw_children = item["children"]
        if not isinstance(raw_children, list) or len(raw_children) > 0:
            if not allow_folder:
                raise HTTPException(
                    status_code=400,
                    detail="Nested folders are not supported; max folder depth is 1",
                )
            raise HTTPException(
                status_code=400,
                detail=f"Action button '{btn_id}' cannot contain children",
            )

    raw_action = item.get("action")
    if not isinstance(raw_action, dict):
        raise HTTPException(status_code=400, detail=f"Button '{btn_id}' must have an action object")

    action_type = raw_action.get("type")
    if not isinstance(action_type, str) or action_type not in VALID_ACTION_TYPES:
        raise HTTPException(status_code=400, detail=f"Button '{btn_id}' has unsupported action type")

    raw_target = raw_action.get("target")
    if not isinstance(raw_target, str) or not raw_target.strip():
        raise HTTPException(status_code=400, detail=f"Button '{btn_id}' action target must be non-empty")
    target = raw_target.strip()

    action: dict[str, Any] = {"type": action_type, "target": target}
    if action_type == "url":
        url_error = validate_action_url(target)
        if url_error is not None:
            raise HTTPException(status_code=400, detail=f"Button '{btn_id}' {url_error}")
    elif action_type == "launch":
        target = clean_path_target(target)
        if not target:
            raise HTTPException(status_code=400, detail=f"Button '{btn_id}' action target must be non-empty")
        action["target"] = target
        raw_args = raw_action.get("args", [])
        if raw_args is None:
            args_list: list[str] = []
        elif isinstance(raw_args, list) and all(isinstance(arg, str) for arg in raw_args):
            args_list = list(raw_args)
        else:
            raise HTTPException(status_code=400, detail=f"Button '{btn_id}' launch args must be a list of strings")
        action["args"] = args_list
        if ("\\" in target or "/" in target or ":" in target) and not Path(target).exists():
            warnings.append(f"Button '{btn_id}': launch target path does not currently exist ({target})")
    elif action_type == "folder":
        target = clean_path_target(target)
        if not target:
            raise HTTPException(status_code=400, detail=f"Button '{btn_id}' action target must be non-empty")
        action["target"] = target
        if not Path(target).is_dir():
            warnings.append(f"Button '{btn_id}': folder path does not currently exist ({target})")

    cleaned_action: dict[str, Any] = {
        "id": btn_id,
        "kind": "action",
        "label": label,
        "icon": icon,
        "color": color,
        "action": action,
    }
    if icon_image is not None:
        cleaned_action["icon_image"] = icon_image
    return cleaned_action


def _validate_and_clean_buttons(
    raw_buttons: Any,
    *,
    icons_dir: Path | None = None,
) -> tuple[list[dict[str, Any]], list[str]]:
    """Validate `PUT /api/buttons` payload (actions and depth-1 folders) and collect non-blocking path warnings."""
    if not isinstance(raw_buttons, list):
        raise HTTPException(status_code=400, detail="buttons must be a list")

    cleaned: list[dict[str, Any]] = []
    warnings: list[str] = []
    seen_ids: set[str] = set()

    for idx, item in enumerate(raw_buttons):
        cleaned.append(
            _validate_and_clean_button_item(
                item,
                idx,
                seen_ids=seen_ids,
                warnings=warnings,
                allow_folder=True,
                icons_dir=icons_dir,
            )
        )

    return cleaned, warnings


def _persist_config_atomically(
    cfg_path: Path,
    server_block: dict[str, Any],
    theme: dict[str, str],
    buttons: list[dict[str, Any]],
    approvals_block: dict[str, Any] | None = None,
    *,
    create_backup: bool = True,
) -> None:
    """Backup existing config.yaml into backups/ (retaining 5 newest) and atomically write clean YAML."""
    cfg_path.parent.mkdir(parents=True, exist_ok=True)
    if create_backup and cfg_path.exists():
        backups_dir = cfg_path.parent / "backups"
        backups_dir.mkdir(parents=True, exist_ok=True)
        stamp = f"{datetime.now().strftime('%Y%m%d-%H%M%S')}-{time.time_ns() % 1_000_000_000:09d}"
        backup_path = backups_dir / f"config.{stamp}.yaml"
        shutil.copy2(cfg_path, backup_path)
        history = sorted(
            backups_dir.glob("config.*.yaml"),
            key=lambda p: (p.stat().st_mtime_ns, p.name),
        )
        for old in history[:-MAX_BACKUPS]:
            old.unlink(missing_ok=True)

    stored: dict[str, Any] = {
        "server": {
            "host": str(server_block.get("host", "0.0.0.0")),
            "port": int(server_block.get("port", 8765)),
            "token": str(server_block["token"]),
        },
        "theme": dict(theme),
        "buttons": buttons,
    }
    if isinstance(approvals_block, dict) and approvals_block.get("relay_token"):
        stored["approvals"] = dict(approvals_block)

    fd, tmpname = tempfile.mkstemp(dir=cfg_path.parent, prefix=".config.", suffix=".tmp")
    try:
        with open(fd, "w", encoding="utf-8", closefd=True) as handle:
            yaml.safe_dump(stored, handle, allow_unicode=True, sort_keys=False)
        os.replace(tmpname, cfg_path)
    finally:
        Path(tmpname).unlink(missing_ok=True)


def _is_valid_token(value: Any) -> bool:
    return isinstance(value, str) and value.strip() not in PLACEHOLDER_TOKENS


def load_config(path: Path = CONFIG_PATH, example_path: Path = EXAMPLE_PATH) -> dict[str, Any]:
    """Load config.yaml (auto-generating from example on first run) with unified server.token and approvals.relay_token."""
    if not path.exists():
        raw = yaml.safe_load(example_path.read_text(encoding="utf-8")) or {}
        raw_server = dict(raw.get("server") or {})
        host = str(raw_server.get("host", raw.get("host", "0.0.0.0")))
        port = int(raw_server.get("port", raw.get("port", 8765)))
        token = secrets.token_urlsafe(32)
        theme = normalize_theme(raw.get("theme"), strict=False)
        raw_buttons = raw.get("buttons") if isinstance(raw.get("buttons"), list) else []
        buttons = [_normalize_loaded_button(item) for item in raw_buttons if isinstance(item, dict)]
        approvals, _ = _normalize_approvals_config(raw.get("approvals"), generate_token=True)

        stored = {
            "server": {"host": host, "port": port, "token": token},
            "theme": theme,
            "buttons": buttons,
            "approvals": approvals,
        }
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(yaml.safe_dump(stored, allow_unicode=True, sort_keys=False), encoding="utf-8")
        raw = stored
    else:
        raw = yaml.safe_load(path.read_text(encoding="utf-8")) or {}

    if not isinstance(raw, dict):
        raise ValueError("config.yaml must contain a YAML mapping")

    raw_server = dict(raw.get("server") or {})
    legacy_token = raw.get("token")
    server_token = raw_server.get("token")

    if _is_valid_token(server_token):
        token = str(server_token).strip()
    elif _is_valid_token(legacy_token):
        token = str(legacy_token).strip()
    else:
        raise ValueError("config.yaml must contain a non-empty pairing token")

    host = str(raw_server.get("host", raw.get("host", "0.0.0.0")))
    port = int(raw_server.get("port", raw.get("port", 8765)))

    raw_buttons = raw.get("buttons")
    if raw_buttons is None and isinstance(raw.get("actions"), list):
        raw_buttons = raw.get("actions")
    if raw_buttons is None:
        raw_buttons = []
    if not isinstance(raw_buttons, list):
        raise ValueError("buttons must be a list")

    buttons = [_normalize_loaded_button(item) for item in raw_buttons if isinstance(item, dict)]
    theme = normalize_theme(raw.get("theme"), strict=False)
    approvals, generated_relay_token = _normalize_approvals_config(
        raw.get("approvals"),
        generate_token=True,
    )

    server_block = {"host": host, "port": port, "token": token}
    if generated_relay_token:
        _persist_config_atomically(
            path,
            server_block,
            theme,
            buttons,
            approvals,
            create_backup=False,
        )

    return {
        "server": server_block,
        "host": host,
        "port": port,
        "token": token,
        "theme": theme,
        "buttons": buttons,
        "approvals": approvals,
        "_config_path": str(path),
    }


def _list_root_entries() -> list[dict[str, Any]]:
    """List root filesystem locations (Windows drive letters or POSIX /)."""
    if os.name == "nt":
        entries: list[dict[str, Any]] = []
        for letter in string.ascii_uppercase:
            drive = f"{letter}:\\"
            if os.path.exists(drive):
                entries.append({"name": drive, "path": drive, "is_dir": True, "ext": ""})
        return entries
    return [{"name": "/", "path": "/", "is_dir": True, "ext": ""}]


def create_app(
    config: dict[str, Any],
    executor: ActionExecutor | None = None,
    metrics_collector: MetricsCollector | None = None,
    metrics_interval: float = 1.0,
    ai_session_collector: AiSessionCollector | None = None,
    ai_sessions_interval: float = 5.0,
    agy_usage_cache: AgyUsageCache | None = None,
    icons_dir: Path | None = None,
    approval_store: ApprovalStore | None = None,
    audit_log_path: Path | None = None,
    approval_expiry_interval: float = 1.0,
    orca_watcher: OrcaInboxWatcher | None = None,
    enable_orca_watcher: bool = False,
) -> FastAPI:
    # Ensure in-memory config fields are normalized even for minimal test configs.
    server = dict(config.get("server") or {})
    token = server.get("token") if _is_valid_token(server.get("token")) else config.get("token")
    server.setdefault("host", config.get("host", "0.0.0.0"))
    server.setdefault("port", config.get("port", 8765))
    if isinstance(token, str):
        server["token"] = token
        config["token"] = token
    config["server"] = server
    config["theme"] = normalize_theme(config.get("theme"), strict=False)
    config["buttons"] = [
        _normalize_loaded_button(b) for b in config.get("buttons", []) if isinstance(b, dict)
    ]
    approvals_cfg, _ = _normalize_approvals_config(config.get("approvals"), generate_token=False)
    config["approvals"] = approvals_cfg

    if icons_dir is not None:
        resolved_icons_dir = Path(icons_dir)
    elif config.get("_icons_dir"):
        resolved_icons_dir = Path(config["_icons_dir"])
    elif config.get("_config_path"):
        resolved_icons_dir = Path(config["_config_path"]).parent / "icons"
    else:
        resolved_icons_dir = ICONS_DIR

    if audit_log_path is not None:
        resolved_audit_log_path = Path(audit_log_path)
    elif config.get("_audit_log_path"):
        resolved_audit_log_path = Path(config["_audit_log_path"])
    elif config.get("_config_path"):
        resolved_audit_log_path = Path(config["_config_path"]).parent / "audit" / "approvals.jsonl"
    else:
        resolved_audit_log_path = DEFAULT_AUDIT_LOG_PATH

    def _current_secrets() -> tuple[str, ...]:
        s_tok = str(config.get("server", {}).get("token") or config.get("token") or "")
        r_tok = str(config.get("approvals", {}).get("relay_token") or "")
        return tuple(t for t in (s_tok, r_tok) if t)

    store = (
        approval_store
        if approval_store is not None
        else ApprovalStore(
            audit_log_path=resolved_audit_log_path,
            default_ttl_seconds=approvals_cfg["ttl_seconds"],
            auto_deny_on_timeout=approvals_cfg["auto_deny_on_timeout"],
            allow_enabled=approvals_cfg["allow_enabled"],
            redacted_secrets=_current_secrets,
        )
    )
    expiry_interval = max(0.01, float(approval_expiry_interval))
    if orca_watcher is not None:
        active_orca_watcher: OrcaInboxWatcher | None = orca_watcher
    elif enable_orca_watcher:
        active_orca_watcher = OrcaInboxWatcher(
            store,
            ttl_seconds=approvals_cfg["ttl_seconds"],
            redacted_secrets=_current_secrets,
        )
    else:
        active_orca_watcher = None

    action_executor = executor or ActionExecutor(config["buttons"])
    manager = ConnectionManager()
    collector = metrics_collector if metrics_collector is not None else MetricsCollector()
    interval = max(0.001, float(metrics_interval))
    ai_collector = ai_session_collector if ai_session_collector is not None else AiSessionCollector()
    ai_interval = max(0.001, float(ai_sessions_interval))
    usage_cache = agy_usage_cache if agy_usage_cache is not None else AgyUsageCache()
    usage_refresh_lock = asyncio.Lock()

    async def _refresh_usage(*, force: bool = False) -> bool:
        async with usage_refresh_lock:
            if not force and not usage_cache.needs_auto_refresh():
                return usage_cache.last_ok
            return await asyncio.to_thread(usage_cache.fetch_now)

    @asynccontextmanager
    async def lifespan(_app: FastAPI):
        async def _metrics_loop() -> None:
            while True:
                await asyncio.sleep(interval)
                if len(manager.clients) == 0:
                    continue
                try:
                    payload = await asyncio.to_thread(collector.collect)
                    if len(manager.clients) > 0:
                        await manager.broadcast(payload)
                except asyncio.CancelledError:
                    raise
                except Exception:
                    logger.exception("Error in background metrics broadcast loop")

        async def _ai_sessions_loop() -> None:
            while True:
                if len(manager.clients) == 0:
                    await manager.wait_for_client()
                    # Short settle delay so newly authenticated phones receive an initial snapshot quickly without waiting 5s.
                    await asyncio.sleep(min(ai_interval, 0.25))
                    if len(manager.clients) == 0:
                        continue
                else:
                    joined = await manager.wait_interval_or_join(ai_interval)
                    if len(manager.clients) == 0:
                        continue
                    if joined:
                        await asyncio.sleep(min(ai_interval, 0.25))
                        if len(manager.clients) == 0:
                            continue
                try:
                    payload = await asyncio.to_thread(ai_collector.collect)
                    if len(manager.clients) > 0:
                        await manager.broadcast(payload)
                except asyncio.CancelledError:
                    raise
                except Exception:
                    logger.exception("Error in background ai_sessions broadcast loop")

        async def _agy_usage_loop() -> None:
            while True:
                if not manager.count:
                    await manager.wait_for_client()
                if manager.count and usage_cache.needs_auto_refresh():
                    await _refresh_usage()
                    if manager.count:
                        await manager.broadcast(usage_cache.payload())
                await manager.wait_interval_or_join(1.0)

        async def _approvals_expiry_loop() -> None:
            while True:
                await asyncio.sleep(expiry_interval)
                try:
                    expired_payloads = store.expire_due()
                    if expired_payloads and manager.count > 0:
                        for expired_msg in expired_payloads:
                            await manager.broadcast(expired_msg)
                except asyncio.CancelledError:
                    raise
                except Exception:
                    logger.exception("Error in background approvals expiry loop")

        async def _orca_inbox_watcher_loop() -> None:
            assert active_orca_watcher is not None
            try:
                await asyncio.to_thread(active_orca_watcher.initialize_baseline)
            except asyncio.CancelledError:
                raise
            except Exception:
                logger.exception("Error initializing background Orca inbox watcher baseline")

            while True:
                if len(manager.clients) == 0:
                    await manager.wait_for_client()
                    if len(manager.clients) == 0:
                        continue
                try:
                    broadcasts = await asyncio.to_thread(active_orca_watcher.poll_once)
                    if broadcasts and len(manager.clients) > 0:
                        for msg in broadcasts:
                            await manager.broadcast(msg)
                except asyncio.CancelledError:
                    raise
                except Exception:
                    logger.exception("Error in background Orca inbox watcher loop")
                await asyncio.sleep(active_orca_watcher.current_interval)

        bg_tasks = [
            asyncio.create_task(_metrics_loop()),
            asyncio.create_task(_ai_sessions_loop()),
            asyncio.create_task(_agy_usage_loop()),
            asyncio.create_task(_approvals_expiry_loop()),
        ]
        if active_orca_watcher is not None:
            bg_tasks.append(asyncio.create_task(_orca_inbox_watcher_loop()))
        try:
            yield
        finally:
            for bg_task in bg_tasks:
                bg_task.cancel()
            for bg_task in bg_tasks:
                try:
                    await bg_task
                except asyncio.CancelledError:
                    pass

    app = FastAPI(lifespan=lifespan)
    app.state.config = config
    app.state.executor = action_executor
    app.state.connections = manager
    app.state.metrics_collector = collector
    app.state.ai_session_collector = ai_collector
    app.state.agy_usage_cache = usage_cache
    app.state.icons_dir = resolved_icons_dir
    app.state.approval_store = store
    app.state.orca_watcher = active_orca_watcher

    @app.get("/admin", include_in_schema=False)
    async def admin_redirect(request: Request) -> RedirectResponse:
        _require_localhost(request)
        return RedirectResponse(url="/admin/", status_code=307)

    @app.get("/admin/", include_in_schema=False)
    async def admin_index(request: Request) -> FileResponse:
        _require_localhost(request)
        index = ADMIN_DIR / "index.html"
        if not index.is_file():
            raise HTTPException(status_code=404, detail="Admin UI is not installed")
        return FileResponse(index)

    @app.get("/admin/{asset:path}", include_in_schema=False)
    async def admin_asset(request: Request, asset: str) -> FileResponse:
        _require_localhost(request)
        root = ADMIN_DIR.resolve()
        target = (root / asset).resolve()
        if not target.is_relative_to(root) or target == root or not target.is_file():
            raise HTTPException(status_code=404, detail="Admin asset not found")
        return FileResponse(target)

    @app.get("/api/buttons")
    async def get_buttons(request: Request) -> dict[str, Any]:
        _require_localhost(request)
        return {
            "buttons": config["buttons"],
            "theme": config["theme"],
            "connected_clients": manager.count,
        }

    @app.put("/api/buttons")
    async def put_buttons(request: Request, payload: dict[str, Any] = Body(...)) -> dict[str, Any]:
        _require_localhost(request)
        if not isinstance(payload, dict):
            raise HTTPException(status_code=400, detail="Request body must be a JSON object")

        clean_buttons, warnings = _validate_and_clean_buttons(
            payload.get("buttons"),
            icons_dir=resolved_icons_dir,
        )
        if "theme" in payload:
            clean_theme = normalize_theme(payload.get("theme"), strict=True)
        else:
            clean_theme = normalize_theme(config.get("theme"), strict=False)

        previous_buttons = list(config["buttons"])
        cfg_path = Path(config.get("_config_path", CONFIG_PATH))
        _persist_config_atomically(
            cfg_path,
            config["server"],
            clean_theme,
            clean_buttons,
            config.get("approvals"),
        )

        config["buttons"] = clean_buttons
        config["theme"] = clean_theme
        action_executor.update_buttons(clean_buttons)

        cleanup_unreferenced_icons(resolved_icons_dir, previous_buttons, clean_buttons)

        notified = await manager.broadcast(
            {
                "type": "buttons_updated",
                "buttons": _display_buttons(clean_buttons),
                "theme": clean_theme,
            }
        )
        return {
            "ok": True,
            "buttons": clean_buttons,
            "theme": clean_theme,
            "warnings": warnings,
            "notified_clients": notified,
        }

    @app.post("/api/icons")
    async def upload_icon(request: Request) -> dict[str, Any]:
        _require_localhost(request)
        raw_content_length = request.headers.get("content-length")
        if raw_content_length is not None:
            try:
                if int(raw_content_length) > MAX_ICON_BYTES:
                    raise HTTPException(
                        status_code=413,
                        detail=f"Icon file exceeds maximum size of {MAX_ICON_BYTES} bytes",
                    )
            except ValueError:
                pass

        chunks: list[bytes] = []
        total = 0
        async for chunk in request.stream():
            total += len(chunk)
            if total > MAX_ICON_BYTES:
                raise HTTPException(
                    status_code=413,
                    detail=f"Icon file exceeds maximum size of {MAX_ICON_BYTES} bytes",
                )
            chunks.append(chunk)
        data = b"".join(chunks)

        try:
            filename, parsed = save_icon_bytes(resolved_icons_dir, data)
        except IconError as exc:
            raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc

        return {
            "ok": True,
            "filename": filename,
            "url": f"/icons/{filename}",
            "mime_type": parsed.mime_type,
            "width": parsed.width,
            "height": parsed.height,
            "size_bytes": parsed.size_bytes,
        }

    @app.delete("/api/icons/{filename:path}")
    async def delete_icon(request: Request, filename: str) -> dict[str, Any]:
        _require_localhost(request)
        if not is_valid_icon_filename(filename):
            raise HTTPException(status_code=400, detail="Invalid icon filename")
        if filename in collect_referenced_icons(config["buttons"]):
            raise HTTPException(
                status_code=409,
                detail="Icon is currently referenced by saved buttons",
            )
        try:
            deleted = delete_icon_file(resolved_icons_dir, filename)
        except IconError as exc:
            raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
        return {"ok": True, "deleted": deleted}

    @app.get("/icons/{filename:path}")
    async def get_icon(request: Request, filename: str) -> FileResponse:
        expected_token = str(config.get("server", {}).get("token") or config.get("token") or "")
        _require_loopback_or_bearer(request, expected_token)
        try:
            target = resolve_icon_path(resolved_icons_dir, filename)
            media_type = mime_type_for_icon_filename(filename)
        except IconError as exc:
            raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
        if not target.is_file():
            raise HTTPException(status_code=404, detail="Icon not found")
        return FileResponse(
            target,
            media_type=media_type,
            headers={
                "Cache-Control": "public, max-age=31536000, immutable",
                "X-Content-Type-Options": "nosniff",
            },
        )

    @app.get("/api/browse")
    async def browse(request: Request, path: str = "", mode: str = "all") -> dict[str, Any]:
        _require_localhost(request)
        if mode not in VALID_BROWSE_MODES:
            raise HTTPException(status_code=400, detail="mode must be one of: file, folder, all")

        cleaned_path = path.strip()
        if not cleaned_path:
            return {
                "current_path": "",
                "parent_path": None,
                "entries": _list_root_entries(),
            }

        target = Path(cleaned_path)
        if not target.exists():
            raise HTTPException(status_code=404, detail=f"Path does not exist: {cleaned_path}")
        try:
            resolved = target.resolve()
        except OSError as exc:
            raise HTTPException(status_code=400, detail=f"Invalid path: {exc}") from exc

        if not resolved.is_dir():
            raise HTTPException(status_code=400, detail=f"Path is not a directory: {cleaned_path}")

        entries: list[dict[str, Any]] = []
        try:
            for item in resolved.iterdir():
                try:
                    is_dir = item.is_dir()
                except OSError:
                    continue
                if mode == "folder" and not is_dir:
                    continue
                entries.append(
                    {
                        "name": item.name,
                        "path": str(item),
                        "is_dir": is_dir,
                        "ext": "" if is_dir else item.suffix.lower(),
                    }
                )
        except PermissionError as exc:
            raise HTTPException(status_code=403, detail=f"Permission denied: {resolved}") from exc
        except OSError as exc:
            raise HTTPException(status_code=400, detail=f"Failed to list directory: {exc}") from exc

        entries.sort(key=lambda e: (not e["is_dir"], e["name"].lower()))
        parent = resolved.parent
        parent_path: str | None = None if parent == resolved else str(parent)

        return {
            "current_path": str(resolved),
            "parent_path": parent_path,
            "entries": entries,
        }

    def _expected_relay_token() -> str:
        return str(config.get("approvals", {}).get("relay_token") or "")

    @app.post("/api/approvals")
    async def create_approval(request: Request) -> dict[str, Any]:
        _require_relay_auth(request, _expected_relay_token())
        try:
            payload = await request.json()
        except ValueError as exc:
            raise HTTPException(status_code=400, detail="Request body must be valid JSON") from exc
        if not isinstance(payload, dict):
            raise HTTPException(status_code=400, detail="Request body must be a JSON object")

        if "full_content" not in payload:
            raise HTTPException(status_code=400, detail="full_content is required")
        if "content_complete" not in payload:
            raise HTTPException(status_code=400, detail="content_complete is required")

        try:
            created = store.create_approval(
                source=payload.get("source"),
                agent=payload.get("agent"),
                session_label=payload.get("session_label"),
                kind=payload.get("kind"),
                title=payload.get("title"),
                full_content=payload.get("full_content"),
                content_complete=payload.get("content_complete"),
                detail=payload.get("detail"),
                dispatch_ref=payload.get("dispatch_ref"),
                source_approval_id=payload.get("source_approval_id"),
                ttl_seconds=payload.get("ttl_seconds"),
            )
        except (TypeError, ValueError) as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

        if created.expired_broadcast is not None and manager.count > 0:
            await manager.broadcast(created.expired_broadcast)

        notified = 0
        if not created.reused_existing and created.ws_request is not None:
            notified = await manager.broadcast(created.ws_request)
        record = created.record
        return {
            "ok": True,
            "approval_ref": record.approval_ref,
            "content_sha256": record.content_sha256,
            "content_complete": record.content_complete,
            "allowed_actions": list(record.allowed_actions),
            "created_at": record.created_at,
            "expires_at": record.expires_at,
            "notified_clients": notified,
            "reused_existing": created.reused_existing,
            "status": record.status,
            "outcome": record.outcome,
        }

    @app.get("/api/approvals/{approval_ref}")
    async def get_approval(
        request: Request,
        approval_ref: str,
        wait: str | None = None,
        timeout: float = 25.0,
    ) -> dict[str, Any]:
        _require_relay_auth(request, _expected_relay_token())
        if timeout < 0:
            raise HTTPException(status_code=400, detail="timeout must be non-negative")
        capped_timeout = min(float(timeout), MAX_WAIT_TIMEOUT_SECONDS)

        should_wait = (wait or "").strip().lower() in {"1", "true", "yes"}
        if should_wait:
            record, expired_broadcast = await store.wait_for_resolution(
                approval_ref,
                timeout=capped_timeout,
            )
        else:
            record, expired_broadcast = store.get_record(approval_ref)

        if expired_broadcast is not None and manager.count > 0:
            await manager.broadcast(expired_broadcast)

        if record is None:
            raise HTTPException(status_code=404, detail="Approval request not found")

        return record.to_status_dict()

    @app.post("/api/approvals/{approval_ref}/resolved")
    async def resolve_approval_external(
        request: Request,
        approval_ref: str,
    ) -> dict[str, Any]:
        _require_relay_auth(request, _expected_relay_token())
        try:
            payload = await request.json()
        except ValueError as exc:
            raise HTTPException(status_code=400, detail="Request body must be valid JSON") from exc
        if not isinstance(payload, dict):
            raise HTTPException(status_code=400, detail="Request body must be a JSON object")

        try:
            record, resolved_broadcast, idempotent = store.resolve_external(
                approval_ref=approval_ref,
                outcome=payload.get("outcome"),
                message=payload.get("message"),
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        except ApprovalConflictError as exc:
            raise HTTPException(status_code=409, detail=str(exc)) from exc

        if record is None:
            raise HTTPException(status_code=404, detail="Approval request not found")

        notified = 0
        if not idempotent and resolved_broadcast is not None:
            notified = await manager.broadcast(resolved_broadcast)
        return {
            "ok": True,
            "approval_ref": record.approval_ref,
            "status": record.status,
            "outcome": record.outcome,
            "resolved_at": record.resolved_at,
            "notified_clients": notified,
            "idempotent": idempotent,
        }

    @app.websocket("/ws")
    async def websocket_endpoint(websocket: WebSocket) -> None:
        await websocket.accept()
        try:
            try:
                raw = await asyncio.wait_for(websocket.receive_text(), timeout=10)
                hello = json.loads(raw)
            except WebSocketDisconnect:
                logger.warning("WebSocket hello authentication failed")
                return
            except (asyncio.TimeoutError, ValueError):
                logger.warning("WebSocket hello authentication failed")
                await websocket.close(code=4001, reason="Unauthorized")
                return

            expected_token = str(config.get("server", {}).get("token") or config.get("token") or "")
            if (
                not isinstance(hello, dict)
                or hello.get("type") != "hello"
                or not isinstance(hello.get("token"), str)
                or not expected_token
                or not hmac.compare_digest(hello["token"], expected_token)
            ):
                logger.warning("WebSocket hello authentication failed")
                await websocket.close(code=4001, reason="Unauthorized")
                return

            logger.info("Authenticated WebSocket hello")
            await manager.add(websocket)
            active_approval_refs, pending_approvals, expired_broadcasts = store.get_pending_for_client()
            await websocket.send_json(
                {
                    "type": "welcome",
                    "ok": True,
                    "server_version": SERVER_VERSION,
                    "protocol_version": PROTOCOL_VERSION,
                    "buttons": _display_buttons(config["buttons"]),
                    "theme": config["theme"],
                    "pending_approval_refs": active_approval_refs,
                }
            )
            if not usage_cache.needs_auto_refresh():
                await websocket.send_json(usage_cache.payload())
            else:
                async def initial_usage() -> None:
                    await _refresh_usage()
                    if websocket in manager.clients:
                        try:
                            await websocket.send_json(usage_cache.payload())
                        except Exception:
                            manager.remove(websocket)
                asyncio.create_task(initial_usage())

            for expired_msg in expired_broadcasts:
                await manager.broadcast(expired_msg)
            for approval_msg in pending_approvals:
                await websocket.send_json(approval_msg)

            while True:
                try:
                    message = json.loads(await websocket.receive_text())
                except WebSocketDisconnect:
                    return
                except ValueError:
                    await websocket.send_json(
                        {"type": "error", "error_code": "INVALID_MESSAGE", "message": "Invalid JSON"}
                    )
                    continue

                if not isinstance(message, dict):
                    await websocket.send_json(
                        {"type": "error", "error_code": "INVALID_MESSAGE", "message": "Message must be an object"}
                    )
                elif message.get("type") == "ping":
                    await websocket.send_json({"type": "pong", "timestamp": message.get("timestamp")})
                elif message.get("type") == "action":
                    request_id, action_id = message.get("request_id"), message.get("action_id")
                    if not isinstance(request_id, str) or not isinstance(action_id, str):
                        await websocket.send_json(
                            {
                                "type": "action_result",
                                "request_id": request_id if isinstance(request_id, str) else "",
                                "action_id": action_id if isinstance(action_id, str) else "",
                                "ok": False,
                                "error_code": "INVALID_MESSAGE",
                                "message": "request_id and action_id are required",
                            }
                        )
                        continue
                    ok, text, error_code = action_executor.execute(action_id)
                    result: dict[str, Any] = {
                        "type": "action_result",
                        "request_id": request_id,
                        "action_id": action_id,
                        "ok": ok,
                        "message": text,
                    }
                    if error_code:
                        result["error_code"] = error_code
                    await websocket.send_json(result)
                elif message.get("type") == "refresh_agy_usage":
                    request_id = message.get("request_id") if isinstance(message.get("request_id"), str) else ""
                    remaining = usage_cache.cooldown_remaining()
                    if remaining > 0:
                        await websocket.send_json(
                            {
                                "type": "agy_usage_refresh_result",
                                "request_id": request_id,
                                "ok": False,
                                "error_code": "COOLDOWN",
                                "cooldown_remaining_seconds": remaining,
                                "message": f"Refresh on cooldown ({remaining}s remaining)",
                            }
                        )
                    else:
                        usage_cache.cooldown_until = usage_cache.time() + 30.0
                        ok = await _refresh_usage(force=True)
                        await manager.broadcast(usage_cache.payload())
                        cooldown_left = usage_cache.cooldown_remaining()
                        result = {
                            "type": "agy_usage_refresh_result",
                            "request_id": request_id,
                            "ok": ok,
                            "cooldown_remaining_seconds": cooldown_left,
                            "message": "Usage refreshed" if ok else (usage_cache.last_error or "Usage refresh failed"),
                        }
                        if not ok:
                            result["error_code"] = "REFRESH_FAILED"
                        await websocket.send_json(result)
                elif message.get("type") == "approval_displayed":
                    raw_ref = message.get("approval_ref")
                    if isinstance(raw_ref, str) and raw_ref.strip():
                        store.mark_displayed(raw_ref.strip())
                elif message.get("type") == "approval_decision":
                    request_id = message.get("request_id") if isinstance(message.get("request_id"), str) else ""
                    approval_ref = (
                        message.get("approval_ref") if isinstance(message.get("approval_ref"), str) else ""
                    )
                    client_ip = websocket.client.host if websocket.client else None
                    reason = message.get("reason") if isinstance(message.get("reason"), str) else None
                    decision_result = store.handle_decision(
                        approval_ref=approval_ref,
                        decision=message.get("decision"),
                        content_sha256=message.get("content_sha256"),
                        client_ip=client_ip,
                        reason=reason,
                    )
                    await websocket.send_json(
                        {
                            "type": "approval_result",
                            "request_id": request_id,
                            "approval_ref": approval_ref,
                            "ok": decision_result.ok,
                            "outcome": decision_result.outcome,
                            "message": decision_result.message,
                        }
                    )
                    if decision_result.broadcast_resolved is not None:
                        await manager.broadcast(decision_result.broadcast_resolved)
                else:
                    await websocket.send_json(
                        {"type": "error", "error_code": "INVALID_MESSAGE", "message": "Unsupported message type"}
                    )
        except WebSocketDisconnect:
            return
        finally:
            manager.remove(websocket)

    return app


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(name)s: %(message)s")
    config = load_config()
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
            probe.connect(("192.0.2.1", 1))
            lan_ip = probe.getsockname()[0]
    except OSError:
        lan_ip = "127.0.0.1"
    port = int(config["server"]["port"])
    host = str(config["server"]["host"])
    token = str(config["server"]["token"])
    print(f"PC agent LAN IPv4: {lan_ip}; listening on {host}:{port}; pairing token: {token}")
    print(f"Admin editor (localhost only): http://127.0.0.1:{port}/admin")
    uvicorn.run(create_app(config, enable_orca_watcher=True), host=host, port=port)


if __name__ == "__main__":
    main()
