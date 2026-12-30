"""Read-only local AI session collector for Desk Console (Protocol v0.4).

Strictly read-only and privacy-filtered:
- Never reads or emits prompts, transcripts, assistant messages, titles, previews,
  tokens, credentials, or full local filesystem paths.
- Uses only Python standard library modules and local CLI/filesystem metadata.
"""

from __future__ import annotations

import json
import math
import re
import shutil
import subprocess
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable

ORCA_AGENT_LIST_CMD: tuple[str, ...] = ("orca", "agent", "list", "--json")
ALLOWED_STATES: frozenset[str] = frozenset({"working", "waiting", "idle", "unknown"})
ALLOWED_SOURCES: frozenset[str] = frozenset({"orca", "codex_local", "claude_local", "antigravity_local"})
STATE_PRIORITY: dict[str, int] = {"working": 0, "waiting": 1, "idle": 2, "unknown": 3}

RECENT_WINDOW_SECONDS: float = 24 * 60 * 60
MAX_SESSIONS: int = 12
CODEX_MAX_FILES: int = 5
CODEX_FIRST_LINE_MAX_BYTES: int = 64 * 1024
CODEX_TAIL_BYTES: int = 32 * 1024
CLAUDE_MAX_PROJECTS: int = 5
CLAUDE_WORKING_THRESHOLD_SECONDS: float = 60.0
WORKSPACE_MAX_LEN: int = 64

NOTE_NO_QUOTA = "Read-only local state; quota/reset time unavailable locally without cloud API."
NOTE_WITH_QUOTA = "Read-only local state; quota shown where locally cached (may lag until next turn)."

_CONTROL_CHARS_RE = re.compile(r"[\x00-\x1f\x7f]")
_DRIVE_PREFIX_RE = re.compile(r"^[A-Za-z]:")
_AGENT_CLEAN_RE = re.compile(r"[^a-z0-9_-]")
_CLAUDE_ENCODED_PATH_RE = re.compile(r"(?:^[A-Za-z]--|^-|(?:^|[-_])(?:users|home)[-_])", re.IGNORECASE)


def _epoch_to_iso_and_seconds(value: Any) -> tuple[str | None, float | None]:
    """Convert epoch ms/s or ISO-8601 string into (YYYY-MM-DDTHH:MM:SSZ, epoch_seconds)."""
    if value is None or isinstance(value, bool):
        return None, None

    ts_seconds: float | None = None
    if isinstance(value, (int, float)):
        num = float(value)
        if not math.isfinite(num) or num <= 0:
            return None, None
        ts_seconds = num / 1000.0 if num >= 1e11 else num
    elif isinstance(value, str):
        raw = value.strip()
        if not raw:
            return None, None
        try:
            if raw.endswith("Z"):
                raw = raw[:-1] + "+00:00"
            dt = datetime.fromisoformat(raw)
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=timezone.utc)
            ts_seconds = dt.timestamp()
        except ValueError:
            return None, None
    else:
        return None, None

    try:
        dt_utc = datetime.fromtimestamp(ts_seconds, tz=timezone.utc)
    except (OSError, OverflowError, ValueError):
        return None, None

    return dt_utc.strftime("%Y-%m-%dT%H:%M:%SZ"), ts_seconds


def sanitize_workspace(raw: Any, *, fallback: str = "workspace") -> str:
    """Return a short workspace basename only, stripping any drive letters or path separators."""
    if not isinstance(raw, str):
        return fallback
    cleaned = _CONTROL_CHARS_RE.sub("", raw).strip().strip("\"'")
    if not cleaned:
        return fallback

    parts = [part.strip() for part in re.split(r"[/\\]+", cleaned) if part.strip()]
    if not parts:
        return fallback

    candidate = parts[-1]
    if _DRIVE_PREFIX_RE.match(candidate) or ":" in candidate:
        return fallback
    if candidate in {".", "..", "~"}:
        return fallback

    candidate = candidate[:WORKSPACE_MAX_LEN].strip()
    return candidate if candidate else fallback


def sanitize_claude_project_dir(dirname: str) -> str:
    """Sanitize a Claude project directory name without leaking encoded home/user paths."""
    if not isinstance(dirname, str) or not dirname.strip():
        return "workspace"
    if _CLAUDE_ENCODED_PATH_RE.search(dirname.strip()):
        return "workspace"
    return sanitize_workspace(dirname, fallback="workspace")


def sanitize_agent(raw: Any) -> str:
    """Return a lowercase normalized agent identifier."""
    if not isinstance(raw, str):
        return "unknown"
    cleaned = _AGENT_CLEAN_RE.sub("", raw.strip().lower())
    return cleaned or "unknown"


def sanitize_quota(raw: Any, *, now_seconds: float | None = None) -> dict[str, Any] | None:
    """Extract only allowlisted numeric quota fields if valid and not expired."""
    if not isinstance(raw, dict):
        return None

    used_raw = raw.get("used_percent")
    window_raw = raw.get("window_minutes")
    resets_raw = raw.get("resets_at")

    if isinstance(used_raw, bool) or not isinstance(used_raw, (int, float)):
        return None
    if isinstance(window_raw, bool) or not isinstance(window_raw, (int, float)):
        return None
    if isinstance(resets_raw, bool) or not isinstance(resets_raw, (int, float)):
        return None

    used_percent = float(used_raw)
    if not math.isfinite(used_percent) or used_percent < 0.0 or used_percent > 100.0:
        return None
    window_minutes = int(window_raw)
    resets_at = int(resets_raw)
    if window_minutes <= 0 or resets_at <= 0:
        return None
    if now_seconds is not None and resets_at <= now_seconds:
        return None

    return {
        "used_percent": round(used_percent, 1),
        "window_minutes": window_minutes,
        "resets_at": resets_at,
    }


def sanitize_session(
    *,
    agent: Any,
    workspace: Any,
    state: Any,
    source: str,
    last_activity_at: Any = None,
    quota: Any = None,
    now_seconds: float | None = None,
) -> dict[str, Any]:
    """Build a strict allowlist-sanitized Protocol v0.4 `ai_sessions.sessions[]` item."""
    safe_state = state if isinstance(state, str) and state in ALLOWED_STATES else "unknown"
    safe_source = source if source in ALLOWED_SOURCES else "orca"
    iso_ts, _ = _epoch_to_iso_and_seconds(last_activity_at)
    safe_quota = sanitize_quota(quota, now_seconds=now_seconds)

    item: dict[str, Any] = {
        "agent": sanitize_agent(agent),
        "workspace": sanitize_workspace(workspace),
        "state": safe_state,
        "source": safe_source,
    }
    if iso_ts is not None:
        item["last_activity_at"] = iso_ts
    if safe_quota is not None:
        item["quota"] = safe_quota
    return item


class OrcaCliProvider:
    """Primary read-only provider querying local `orca agent list --json`."""

    _STATE_MAP: dict[str, str] = {
        "working": "working",
        "waiting": "waiting",
        "blocked": "waiting",
        "done": "idle",
    }

    def __init__(
        self,
        *,
        which_fn: Callable[[str], str | None] | None = None,
        runner: Callable[[list[str]], Any] | None = None,
        time_fn: Callable[[], float] | None = None,
    ) -> None:
        self._which = which_fn if which_fn is not None else shutil.which
        self._runner = runner if runner is not None else self._default_runner
        self._time = time_fn if time_fn is not None else time.time

    @staticmethod
    def _default_runner(cmd: list[str]) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=2.0,
            shell=False,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )

    def collect(self, now_seconds: float | None = None) -> list[dict[str, Any]]:
        now = float(self._time()) if now_seconds is None else float(now_seconds)
        try:
            if not self._which("orca"):
                return []
            completed = self._runner(list(ORCA_AGENT_LIST_CMD))
        except Exception:
            return []

        if getattr(completed, "returncode", 1) != 0:
            return []

        stdout = getattr(completed, "stdout", "") or ""
        try:
            parsed = json.loads(stdout)
        except (ValueError, TypeError):
            return []

        if not isinstance(parsed, dict):
            return []
        result = parsed.get("result")
        if not isinstance(result, dict):
            return []
        raw_agents = result.get("agents")
        if not isinstance(raw_agents, list):
            return []

        entries: list[tuple[dict[str, Any], float]] = []
        for raw in raw_agents:
            if not isinstance(raw, dict):
                continue

            raw_state = str(raw.get("state", "")).strip().lower()
            mapped_state = self._STATE_MAP.get(raw_state, "unknown")

            raw_ws = raw.get("workspace")
            raw_repo = raw.get("repo")
            if (
                isinstance(raw_ws, str)
                and raw_ws.strip()
                and raw_ws.strip().lower() not in {"main", "master"}
            ):
                chosen_ws = raw_ws
            elif isinstance(raw_repo, str) and raw_repo.strip():
                chosen_ws = raw_repo
            else:
                chosen_ws = raw_ws

            iso_ts, ts_sec = _epoch_to_iso_and_seconds(raw.get("updatedAt"))
            if mapped_state not in {"working", "waiting"}:
                if ts_sec is None or (now - ts_sec) > RECENT_WINDOW_SECONDS:
                    continue

            sanitized = sanitize_session(
                agent=raw.get("agent"),
                workspace=chosen_ws,
                state=mapped_state,
                source="orca",
                last_activity_at=iso_ts,
                now_seconds=now,
            )
            entries.append((sanitized, ts_sec or 0.0))

        entries.sort(key=lambda pair: (STATE_PRIORITY.get(pair[0]["state"], 3), -pair[1]))
        return [item for item, _ in entries[:MAX_SESSIONS]]


class CodexLocalProvider:
    """Standalone read-only fallback scanning local Codex rollout JSONL metadata."""

    def __init__(
        self,
        *,
        sessions_root: Path | None = None,
        time_fn: Callable[[], float] | None = None,
    ) -> None:
        self._root = sessions_root if sessions_root is not None else (Path.home() / ".codex" / "sessions")
        self._time = time_fn if time_fn is not None else time.time

    def _inspect_rollout(
        self, path: Path, mtime: float, now: float
    ) -> tuple[dict[str, Any], dict[str, Any] | None, float]:
        workspace = "workspace"
        state = "idle"
        last_ts_val: Any = mtime
        last_ts_sec: float = mtime
        latest_quota: dict[str, Any] | None = None

        try:
            with path.open("rb") as handle:
                first_line = handle.readline(CODEX_FIRST_LINE_MAX_BYTES)
                if first_line:
                    try:
                        first_obj = json.loads(first_line.decode("utf-8", errors="replace"))
                    except (ValueError, TypeError):
                        first_obj = None
                    if isinstance(first_obj, dict) and first_obj.get("type") == "session_meta":
                        payload = first_obj.get("payload")
                        if isinstance(payload, dict) and isinstance(payload.get("cwd"), str):
                            workspace = sanitize_workspace(payload.get("cwd"))
                        elif isinstance(first_obj.get("cwd"), str):
                            workspace = sanitize_workspace(first_obj.get("cwd"))

                handle.seek(0, 2)
                file_size = handle.tell()
                offset = max(0, file_size - CODEX_TAIL_BYTES)
                handle.seek(offset)
                tail_bytes = handle.read(CODEX_TAIL_BYTES)
        except OSError:
            session = sanitize_session(
                agent="codex",
                workspace=workspace,
                state="unknown",
                source="codex_local",
                last_activity_at=mtime,
                now_seconds=now,
            )
            return session, None, mtime

        if offset > 0 and b"\n" in tail_bytes:
            tail_bytes = tail_bytes.split(b"\n", 1)[1]

        for line in tail_bytes.decode("utf-8", errors="replace").splitlines():
            stripped = line.strip()
            if not stripped:
                continue
            try:
                record = json.loads(stripped)
            except (ValueError, TypeError):
                continue
            if not isinstance(record, dict):
                continue
            # Strictly inspect only event_msg records; never read response_item or prompts.
            if record.get("type") != "event_msg":
                continue

            payload = record.get("payload")
            if not isinstance(payload, dict):
                continue

            event_type = payload.get("type")
            if event_type == "task_started":
                state = "working"
                iso_ts, sec = _epoch_to_iso_and_seconds(record.get("timestamp"))
                if iso_ts is not None and sec is not None:
                    last_ts_val = iso_ts
                    last_ts_sec = sec
            elif event_type in {"task_complete", "turn_aborted"}:
                state = "idle"
                iso_ts, sec = _epoch_to_iso_and_seconds(record.get("timestamp"))
                if iso_ts is not None and sec is not None:
                    last_ts_val = iso_ts
                    last_ts_sec = sec
            elif event_type == "token_count":
                rate_limits = payload.get("rate_limits")
                if isinstance(rate_limits, dict):
                    candidate_quota = sanitize_quota(rate_limits.get("primary"), now_seconds=now)
                    if candidate_quota is not None:
                        latest_quota = candidate_quota

        session = sanitize_session(
            agent="codex",
            workspace=workspace,
            state=state,
            source="codex_local",
            last_activity_at=last_ts_val,
            quota=latest_quota,
            now_seconds=now,
        )
        return session, latest_quota, last_ts_sec

    def collect_with_quota(
        self, now_seconds: float | None = None
    ) -> tuple[list[dict[str, Any]], dict[str, Any] | None]:
        now = float(self._time()) if now_seconds is None else float(now_seconds)
        try:
            if not self._root.is_dir():
                return [], None
            candidates: list[tuple[float, Path]] = []
            for file_path in self._root.rglob("rollout-*.jsonl"):
                try:
                    stat = file_path.stat()
                except OSError:
                    continue
                if (now - stat.st_mtime) <= RECENT_WINDOW_SECONDS:
                    candidates.append((stat.st_mtime, file_path))
        except OSError:
            return [], None

        candidates.sort(key=lambda item: item[0], reverse=True)
        sessions: list[tuple[dict[str, Any], float]] = []
        freshest_quota: dict[str, Any] | None = None

        for mtime, file_path in candidates[:CODEX_MAX_FILES]:
            session, file_quota, ts_sec = self._inspect_rollout(file_path, mtime, now)
            sessions.append((session, ts_sec))
            if freshest_quota is None and file_quota is not None:
                freshest_quota = file_quota

        sessions.sort(key=lambda pair: (STATE_PRIORITY.get(pair[0]["state"], 3), -pair[1]))
        return [s for s, _ in sessions], freshest_quota

    def collect(self, now_seconds: float | None = None) -> list[dict[str, Any]]:
        sessions, _ = self.collect_with_quota(now_seconds=now_seconds)
        return sessions


class ClaudeLocalProvider:
    """Standalone read-only fallback scanning local Claude project directory mtimes only."""

    def __init__(
        self,
        *,
        projects_root: Path | None = None,
        time_fn: Callable[[], float] | None = None,
    ) -> None:
        self._root = projects_root if projects_root is not None else (Path.home() / ".claude" / "projects")
        self._time = time_fn if time_fn is not None else time.time

    def collect(self, now_seconds: float | None = None) -> list[dict[str, Any]]:
        now = float(self._time()) if now_seconds is None else float(now_seconds)
        try:
            if not self._root.is_dir():
                return []
            project_entries: list[tuple[float, str]] = []
            for child in self._root.iterdir():
                try:
                    if not child.is_dir():
                        continue
                    latest_mtime = child.stat().st_mtime
                    for sub in child.iterdir():
                        try:
                            if sub.is_file() and sub.suffix.lower() == ".jsonl":
                                latest_mtime = max(latest_mtime, sub.stat().st_mtime)
                        except OSError:
                            continue
                except OSError:
                    continue

                if (now - latest_mtime) <= RECENT_WINDOW_SECONDS:
                    project_entries.append((latest_mtime, child.name))
        except OSError:
            return []

        project_entries.sort(key=lambda item: item[0], reverse=True)
        sessions: list[dict[str, Any]] = []
        for latest_mtime, dirname in project_entries[:CLAUDE_MAX_PROJECTS]:
            state = "working" if (now - latest_mtime) <= CLAUDE_WORKING_THRESHOLD_SECONDS else "idle"
            sessions.append(
                sanitize_session(
                    agent="claude",
                    workspace=sanitize_claude_project_dir(dirname),
                    state=state,
                    source="claude_local",
                    last_activity_at=latest_mtime,
                    now_seconds=now,
                )
            )
        return sessions


class AiSessionCollector:
    """Aggregates sanitized read-only AI session summaries from local providers."""

    def __init__(
        self,
        *,
        orca_provider: OrcaCliProvider | None = None,
        codex_provider: CodexLocalProvider | None = None,
        claude_provider: ClaudeLocalProvider | None = None,
        time_fn: Callable[[], float] | None = None,
    ) -> None:
        self._time = time_fn if time_fn is not None else time.time
        self._orca = orca_provider if orca_provider is not None else OrcaCliProvider(time_fn=self._time)
        self._codex = codex_provider if codex_provider is not None else CodexLocalProvider(time_fn=self._time)
        self._claude = claude_provider if claude_provider is not None else ClaudeLocalProvider(time_fn=self._time)

    def collect(self) -> dict[str, Any]:
        now = float(self._time())

        try:
            orca_sessions = self._orca.collect(now_seconds=now)
        except Exception:
            orca_sessions = []

        orca_agents = {item.get("agent") for item in orca_sessions if isinstance(item, dict)}
        combined: list[dict[str, Any]] = list(orca_sessions)

        try:
            codex_sessions, codex_quota = self._codex.collect_with_quota(now_seconds=now)
        except Exception:
            codex_sessions, codex_quota = [], None

        if "codex" in orca_agents:
            if codex_quota is not None:
                for idx, item in enumerate(combined):
                    if item.get("agent") == "codex" and "quota" not in item:
                        combined[idx] = sanitize_session(
                            agent=item.get("agent"),
                            workspace=item.get("workspace"),
                            state=item.get("state"),
                            source=str(item.get("source", "orca")),
                            last_activity_at=item.get("last_activity_at"),
                            quota=codex_quota,
                            now_seconds=now,
                        )
        else:
            combined.extend(codex_sessions)

        if "claude" not in orca_agents:
            try:
                combined.extend(self._claude.collect(now_seconds=now))
            except Exception:
                pass

        sanitized_with_ts: list[tuple[dict[str, Any], float]] = []
        for raw in combined:
            if not isinstance(raw, dict):
                continue
            item = sanitize_session(
                agent=raw.get("agent"),
                workspace=raw.get("workspace"),
                state=raw.get("state"),
                source=str(raw.get("source", "orca")),
                last_activity_at=raw.get("last_activity_at"),
                quota=raw.get("quota"),
                now_seconds=now,
            )
            _, ts_sec = _epoch_to_iso_and_seconds(item.get("last_activity_at"))
            if item["state"] not in {"working", "waiting"}:
                if ts_sec is None or (now - ts_sec) > RECENT_WINDOW_SECONDS:
                    continue
            sanitized_with_ts.append((item, ts_sec or 0.0))

        sanitized_with_ts.sort(key=lambda pair: (STATE_PRIORITY.get(pair[0]["state"], 3), -pair[1]))
        final_sessions = [item for item, _ in sanitized_with_ts[:MAX_SESSIONS]]
        has_quota = any("quota" in item for item in final_sessions)

        return {
            "type": "ai_sessions",
            "timestamp": int(now * 1000),
            "sessions": final_sessions,
            "note": NOTE_WITH_QUOTA if has_quota else NOTE_NO_QUOTA,
        }
