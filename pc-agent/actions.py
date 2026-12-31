"""Allowlisted action execution for configured desktop shortcuts."""

from __future__ import annotations

import os
import re
import subprocess
import sys
import webbrowser
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

EXECUTABLE_EXTENSIONS = frozenset({".exe", ".bat", ".cmd", ".com"})
FORBIDDEN_URL_SCHEMES = frozenset({
    "javascript",
    "vbscript",
    "data",
    "file",
    "about",
    "blob",
    "mailto",
})
APP_PROTOCOL_URL_RE = re.compile(r"^[a-zA-Z][a-zA-Z0-9+.-]*://.+$")


def clean_path_target(raw: str) -> str:
    """Trim whitespace and matching surrounding double quotes (e.g. Windows Copy as path)."""
    cleaned = raw.strip()
    if len(cleaned) >= 2 and cleaned[0] == '"' and cleaned[-1] == '"':
        cleaned = cleaned[1:-1].strip()
    return cleaned


def validate_action_url(target: str) -> str | None:
    """Return an error string if target is not an allowed http(s) or app protocol URL, else None."""
    cleaned = target.strip()
    if not cleaned:
        return "Action target is empty"
    if any(ord(ch) < 32 for ch in cleaned):
        return "URL contains invalid control characters"
    if not APP_PROTOCOL_URL_RE.match(cleaned):
        return "URL must use http://, https://, or a valid app protocol (e.g. steam://...)"
    parsed = urlparse(cleaned)
    scheme = parsed.scheme.lower()
    if scheme in FORBIDDEN_URL_SCHEMES:
        return f"URL scheme '{scheme}' is not allowed"
    if scheme in {"http", "https"}:
        if not parsed.netloc:
            return "URL must include a host name"
        return None
    after_sep = cleaned.split("://", 1)[1].strip()
    if not after_sep:
        return "App protocol URL must include a target after '://'"
    return None


class Platform:
    """Small OS boundary that is easy to replace with a test double."""

    def launch(self, args: list[str]) -> None:
        subprocess.Popen(args, shell=False)

    def open_file(self, target: str) -> None:
        if os.name == "nt":
            os.startfile(target)  # type: ignore[attr-defined]
        elif sys.platform == "darwin":
            subprocess.Popen(["open", target], shell=False)
        else:
            subprocess.Popen(["xdg-open", target], shell=False)

    def open_url(self, target: str) -> None:
        scheme = urlparse(target).scheme.lower()
        if os.name == "nt" and scheme not in {"http", "https"}:
            os.startfile(target)  # type: ignore[attr-defined]
        else:
            webbrowser.open(target)

    def open_folder(self, target: str) -> None:
        path = Path(target)
        if os.name == "nt":
            os.startfile(str(path))  # type: ignore[attr-defined]
        elif sys.platform == "darwin":
            subprocess.Popen(["open", str(path)], shell=False)
        else:
            subprocess.Popen(["xdg-open", str(path)], shell=False)


class ActionExecutor:
    def __init__(self, buttons: list[dict[str, Any]], platform: Platform | None = None):
        self.platform = platform or Platform()
        self.buttons: dict[str, dict[str, Any]] = {}
        self.update_buttons(buttons)

    def update_buttons(self, buttons: list[dict[str, Any]]) -> None:
        indexed: dict[str, dict[str, Any]] = {}
        for button in buttons:
            if not isinstance(button, dict):
                continue
            raw_kind = button.get("kind")
            kind = raw_kind.strip() if isinstance(raw_kind, str) and raw_kind.strip() else "action"
            if kind == "folder":
                raw_children = button.get("children")
                if not isinstance(raw_children, list):
                    continue
                for child in raw_children:
                    if not isinstance(child, dict):
                        continue
                    child_raw_kind = child.get("kind")
                    child_kind = (
                        child_raw_kind.strip()
                        if isinstance(child_raw_kind, str) and child_raw_kind.strip()
                        else "action"
                    )
                    if child_kind != "action":
                        continue
                    child_id = child.get("id")
                    if isinstance(child_id, str) and child_id.strip():
                        indexed[child_id.strip()] = child
            elif kind == "action":
                btn_id = button.get("id")
                if isinstance(btn_id, str) and btn_id.strip():
                    indexed[btn_id.strip()] = button
        self.buttons = indexed

    def execute(self, action_id: str) -> tuple[bool, str, str | None]:
        button = self.buttons.get(action_id)
        if button is None:
            return False, f"Unknown action_id: {action_id}", "UNKNOWN_ACTION"

        action = button.get("action") if isinstance(button.get("action"), dict) else button
        kind = action.get("type")
        target = action.get("target")
        raw_args = action.get("args")

        try:
            if kind == "launch":
                if isinstance(target, list):
                    if not target or any(not isinstance(arg, str) or not arg.strip() for arg in target):
                        return False, "Launch arguments are invalid", "INVALID_TARGET"
                    self.platform.launch(list(target))
                elif isinstance(target, str):
                    cleaned_target = clean_path_target(target)
                    if not cleaned_target:
                        return False, "Launch target is invalid", "INVALID_TARGET"
                    if raw_args is None:
                        extra_args: list[str] = []
                    elif isinstance(raw_args, list) and all(isinstance(arg, str) for arg in raw_args):
                        extra_args = list(raw_args)
                    else:
                        return False, "Launch arguments are invalid", "INVALID_TARGET"

                    if Path(cleaned_target).suffix.lower() in EXECUTABLE_EXTENSIONS:
                        self.platform.launch([cleaned_target, *extra_args])
                    else:
                        self.platform.open_file(cleaned_target)
                else:
                    return False, "Launch target is invalid", "INVALID_TARGET"
            elif kind == "url":
                if not isinstance(target, str) or not target.strip():
                    return False, "Action target is empty", "INVALID_TARGET"
                cleaned_url = target.strip()
                url_error = validate_action_url(cleaned_url)
                if url_error is not None:
                    return False, url_error, "INVALID_TARGET"
                self.platform.open_url(cleaned_url)
            elif kind == "folder":
                if not isinstance(target, str):
                    return False, "Action target is empty", "INVALID_TARGET"
                cleaned_folder = clean_path_target(target)
                if not cleaned_folder:
                    return False, "Action target is empty", "INVALID_TARGET"
                if not Path(cleaned_folder).is_dir():
                    return False, "Folder does not exist", "INVALID_TARGET"
                self.platform.open_folder(cleaned_folder)
            else:
                return False, "Unsupported action type", "INVALID_TARGET"

            return True, f"Launched {button.get('label', action_id)}", None
        except Exception:
            # Do not return exception details that may disclose local paths.
            return False, "Action execution failed", "EXECUTION_FAILED"
