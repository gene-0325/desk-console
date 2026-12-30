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
from metrics import MetricsCollector

BASE_DIR = Path(__file__).resolve().parent
ADMIN_DIR = (BASE_DIR.parent / "admin").resolve()
CONFIG_PATH = BASE_DIR / "config.yaml"
EXAMPLE_PATH = BASE_DIR / "config.example.yaml"
PROTOCOL_VERSION = "0.4"
SERVER_VERSION = "0.2.0"

DEFAULT_THEME: dict[str, str] = {
    "style": "dark_glass",
    "accent": "#38BDF8",
}
PLACEHOLDER_TOKENS = {"", "REPLACE_ON_FIRST_RUN", "CHANGE_ME_RANDOM_TOKEN"}
HEX_COLOR_RE = re.compile(r"^#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6})$")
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


def _normalize_loaded_button(item: dict[str, Any]) -> dict[str, Any]:
    """Normalize a config button (nested or legacy flat/list-target) into canonical shape."""
    raw_action = item.get("action") if isinstance(item.get("action"), dict) else item
    kind = str(raw_action.get("type", "launch")).strip()
    raw_target = raw_action.get("target", "")
    raw_args = raw_action.get("args")

    if kind == "launch" and isinstance(raw_target, list):
        parts = [str(x) for x in raw_target if isinstance(x, str) and x.strip()]
        target = parts[0] if parts else ""
        args = parts[1:] if raw_args is None else [str(x) for x in raw_args if isinstance(x, str)]
    else:
        target = raw_target if isinstance(raw_target, str) else ""
        args = [str(x) for x in raw_args] if isinstance(raw_args, list) else []

    action: dict[str, Any] = {"type": kind, "target": target}
    if kind == "launch":
        action["args"] = args

    return {
        "id": str(item.get("id", "")),
        "label": str(item.get("label", "")),
        "icon": str(item.get("icon", "")),
        "color": str(item.get("color", "#2563EB")),
        "action": action,
    }


def _display_buttons(buttons: list[dict[str, Any]]) -> list[dict[str, str]]:
    """Return display-only button metadata for WebSocket `welcome` / `buttons_updated`."""
    return [
        {
            "id": str(button.get("id", "")),
            "label": str(button.get("label", "")),
            "icon": str(button.get("icon", "")),
            "color": str(button.get("color", "#2563EB")),
        }
        for button in buttons
    ]


def _validate_and_clean_buttons(raw_buttons: Any) -> tuple[list[dict[str, Any]], list[str]]:
    """Validate `PUT /api/buttons` payload and collect non-blocking path warnings."""
    if not isinstance(raw_buttons, list):
        raise HTTPException(status_code=400, detail="buttons must be a list")

    cleaned: list[dict[str, Any]] = []
    warnings: list[str] = []
    seen_ids: set[str] = set()

    for idx, item in enumerate(raw_buttons):
        if not isinstance(item, dict):
            raise HTTPException(status_code=400, detail=f"Button at index {idx} must be an object")

        raw_id = item.get("id")
        if not isinstance(raw_id, str) or not raw_id.strip():
            raise HTTPException(status_code=400, detail=f"Button at index {idx} must have a non-empty id")
        btn_id = raw_id.strip()
        if btn_id in seen_ids:
            raise HTTPException(status_code=400, detail=f"Duplicate button id: '{btn_id}'")
        seen_ids.add(btn_id)

        raw_label = item.get("label")
        if not isinstance(raw_label, str) or not raw_label.strip():
            raise HTTPException(status_code=400, detail=f"Button '{btn_id}' must have a non-empty label")
        label = raw_label.strip()

        raw_icon = item.get("icon", "")
        if not isinstance(raw_icon, str):
            raise HTTPException(status_code=400, detail=f"Button '{btn_id}' icon must be a string")
        icon = raw_icon.strip()

        raw_color = item.get("color", "#2563EB")
        if not isinstance(raw_color, str) or not HEX_COLOR_RE.match(raw_color.strip()):
            raise HTTPException(status_code=400, detail=f"Button '{btn_id}' color must be a valid hex color")
        color = raw_color.strip().upper()

        raw_action = item.get("action")
        if not isinstance(raw_action, dict):
            raise HTTPException(status_code=400, detail=f"Button '{btn_id}' must have an action object")

        kind = raw_action.get("type")
        if not isinstance(kind, str) or kind not in VALID_ACTION_TYPES:
            raise HTTPException(status_code=400, detail=f"Button '{btn_id}' has unsupported action type")

        raw_target = raw_action.get("target")
        if not isinstance(raw_target, str) or not raw_target.strip():
            raise HTTPException(status_code=400, detail=f"Button '{btn_id}' action target must be non-empty")
        target = raw_target.strip()

        action: dict[str, Any] = {"type": kind, "target": target}
        if kind == "url":
            url_error = validate_action_url(target)
            if url_error is not None:
                raise HTTPException(status_code=400, detail=f"Button '{btn_id}' {url_error}")
        elif kind == "launch":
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
        elif kind == "folder":
            target = clean_path_target(target)
            if not target:
                raise HTTPException(status_code=400, detail=f"Button '{btn_id}' action target must be non-empty")
            action["target"] = target
            if not Path(target).is_dir():
                warnings.append(f"Button '{btn_id}': folder path does not currently exist ({target})")

        cleaned.append(
            {
                "id": btn_id,
                "label": label,
                "icon": icon,
                "color": color,
                "action": action,
            }
        )

    return cleaned, warnings


def _persist_config_atomically(
    cfg_path: Path,
    server_block: dict[str, Any],
    theme: dict[str, str],
    buttons: list[dict[str, Any]],
) -> None:
    """Backup existing config.yaml into backups/ (retaining 5 newest) and atomically write clean YAML."""
    cfg_path.parent.mkdir(parents=True, exist_ok=True)
    if cfg_path.exists():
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

    stored = {
        "server": {
            "host": str(server_block.get("host", "0.0.0.0")),
            "port": int(server_block.get("port", 8765)),
            "token": str(server_block["token"]),
        },
        "theme": dict(theme),
        "buttons": buttons,
    }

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
    """Load config.yaml (auto-generating from example on first run) with unified server.token."""
    if not path.exists():
        raw = yaml.safe_load(example_path.read_text(encoding="utf-8")) or {}
        raw_server = dict(raw.get("server") or {})
        host = str(raw_server.get("host", raw.get("host", "0.0.0.0")))
        port = int(raw_server.get("port", raw.get("port", 8765)))
        token = secrets.token_urlsafe(32)
        theme = normalize_theme(raw.get("theme"), strict=False)
        raw_buttons = raw.get("buttons") if isinstance(raw.get("buttons"), list) else []
        buttons = [_normalize_loaded_button(item) for item in raw_buttons if isinstance(item, dict)]

        stored = {
            "server": {"host": host, "port": port, "token": token},
            "theme": theme,
            "buttons": buttons,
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

    return {
        "server": {"host": host, "port": port, "token": token},
        "host": host,
        "port": port,
        "token": token,
        "theme": theme,
        "buttons": buttons,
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

    action_executor = executor or ActionExecutor(config["buttons"])
    manager = ConnectionManager()
    collector = metrics_collector if metrics_collector is not None else MetricsCollector()
    interval = max(0.001, float(metrics_interval))
    ai_collector = ai_session_collector if ai_session_collector is not None else AiSessionCollector()
    ai_interval = max(0.001, float(ai_sessions_interval))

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

        metrics_task = asyncio.create_task(_metrics_loop())
        ai_sessions_task = asyncio.create_task(_ai_sessions_loop())
        try:
            yield
        finally:
            for bg_task in (metrics_task, ai_sessions_task):
                bg_task.cancel()
            for bg_task in (metrics_task, ai_sessions_task):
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

        clean_buttons, warnings = _validate_and_clean_buttons(payload.get("buttons"))
        if "theme" in payload:
            clean_theme = normalize_theme(payload.get("theme"), strict=True)
        else:
            clean_theme = normalize_theme(config.get("theme"), strict=False)

        cfg_path = Path(config.get("_config_path", CONFIG_PATH))
        _persist_config_atomically(cfg_path, config["server"], clean_theme, clean_buttons)

        config["buttons"] = clean_buttons
        config["theme"] = clean_theme
        action_executor.update_buttons(clean_buttons)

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
            await websocket.send_json(
                {
                    "type": "welcome",
                    "ok": True,
                    "server_version": SERVER_VERSION,
                    "protocol_version": PROTOCOL_VERSION,
                    "buttons": _display_buttons(config["buttons"]),
                    "theme": config["theme"],
                }
            )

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
    uvicorn.run(create_app(config), host=host, port=port)


if __name__ == "__main__":
    main()
