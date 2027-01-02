"""Read-only background Orca orchestration inbox watcher (Option A+C hybrid).

Strictly read-only:
- ONLY runs `orca orchestration inbox --limit <N> --full --json` via `shutil.which("orca")` with `shell=False`.
- NEVER executes `orca orchestration deny` or `approve` and NEVER forges `--from`.
- NEVER sends Orca's original `approvalId` or any tokens over WebSocket.
- Uses only Python standard library modules.
"""

from __future__ import annotations

import json
import logging
import math
import re
import shutil
import subprocess
import time
from datetime import datetime, timedelta, timezone
from typing import Any, Callable

from approvals import (
    ACTIVE_STATUSES,
    ApprovalConflictError,
    ApprovalStore,
    DEFAULT_TTL_SECONDS,
    evaluate_content_completeness,
)

logger = logging.getLogger("pc_agent.orca_watcher")

VALID_KINDS = frozenset({"command", "file_edit", "other"})
KNOWN_AGENTS = frozenset({"antigravity", "codex", "claude", "gemini", "cursor"})

DEFAULT_POLL_INTERVAL_SECONDS = 1.0
DEFAULT_BACKOFF_BASE_SECONDS = 2.0
DEFAULT_MAX_BACKOFF_SECONDS = 30.0
DEFAULT_INBOX_LIMIT = 20
DEFAULT_BASELINE_LIMIT = 50
DEFAULT_CLI_TIMEOUT_SECONDS = 5.0
DEFAULT_STARTUP_SKEW_SECONDS = 5.0
DEFAULT_WARN_THROTTLE_SECONDS = 60.0

PC_RESOLVED_MESSAGE = "此請求已在電腦端處理"

_DIFF_MARKER_RE = re.compile(
    r"(?m)^(?:@@ -\d+(?:,\d+)? \+\d+(?:,\d+)? @@|--- |\+\+\+ |diff --git )"
)
_FILE_TITLE_PREFIX_RE = re.compile(
    r"^(?:file\s+|edit_file\s+|write_file\s+|apply_patch\s+|replace_file(?:_content)?\s+)",
    re.IGNORECASE,
)
_STANDALONE_FILE_HEADER_RE = re.compile(
    r"^(?:[A-Za-z]:\\[^\n\"'|;&<>]+|/(?:[^\s\"'|;&<>]+/)*[^\s\"'|;&<>]+|\.\.?[/\\][^\s\"'|;&<>]+)$"
)
_CLI_FLAG_RE = re.compile(r"\s-[A-Za-z-]")
_CONTROL_CHARS_RE = re.compile(r"[\x00-\x1f\x7f]")
_WINDOWS_PATH_RE = re.compile(r"[A-Za-z]:\\[^\s\"']+")
_UNIX_HOME_PATH_RE = re.compile(r"/(?:Users|home)/[^\s\"']+")
_ORCA_BODY_TASK_RE = re.compile(r'while\s+running\s+task\s+"([^"]+)"', re.IGNORECASE)


def infer_agent_from_approval_id(approval_id: str) -> str:
    parts = [p.strip().lower() for p in approval_id.split(":") if p.strip()]
    if len(parts) >= 2 and parts[0] == "legacy":
        candidate = re.sub(r"[^a-z0-9_-]", "", parts[1])
        if candidate:
            return candidate
    if len(parts) >= 2 and parts[0] in KNOWN_AGENTS:
        return parts[0]
    return "orca_worker"


def infer_approval_kind(
    title: str | None,
    detail: str | None = None,
    *,
    explicit_kind: str | None = None,
    full_content: str | None = None,
) -> str:
    """Classify approval kind ('file_edit', 'command', or 'other') without substring false positives."""
    if isinstance(explicit_kind, str) and explicit_kind.strip().lower() in VALID_KINDS:
        return explicit_kind.strip().lower()

    if isinstance(title, str) and _FILE_TITLE_PREFIX_RE.match(title.lstrip()):
        return "file_edit"

    if isinstance(detail, str) and detail.strip():
        if _DIFF_MARKER_RE.search(detail):
            return "file_edit"
        first_non_empty = next((ln.strip() for ln in detail.splitlines() if ln.strip()), "")
        if (
            first_non_empty
            and _STANDALONE_FILE_HEADER_RE.match(first_non_empty)
            and not _CLI_FLAG_RE.search(first_non_empty)
        ):
            return "file_edit"
    elif isinstance(full_content, str) and full_content.strip():
        if _DIFF_MARKER_RE.search(full_content):
            return "file_edit"

    return "command"


def infer_kind(title: str | None, detail: str | None = None, *extra: str | None) -> str:
    """Backward-compatible alias delegating to infer_approval_kind."""
    explicit = None
    for candidate in (title, detail, *extra):
        if isinstance(candidate, str) and candidate.strip().lower() in VALID_KINDS:
            explicit = candidate.strip().lower()
            break
    return infer_approval_kind(title, detail, explicit_kind=explicit)


def sanitize_session_label(raw: str | None, fallback: str = "orca-worker") -> str:
    if not isinstance(raw, str):
        return fallback
    text = _CONTROL_CHARS_RE.sub(" ", raw).strip()
    text = _WINDOWS_PATH_RE.sub("", text)
    text = _UNIX_HOME_PATH_RE.sub("", text)
    text = re.sub(r"\s+", " ", text).strip(" :-|")
    if not text:
        return fallback
    return text[:64]


def extract_task_title_from_body(body: str | None) -> str | None:
    if not isinstance(body, str) or not body.strip():
        return None
    task_match = _ORCA_BODY_TASK_RE.search(body)
    if task_match:
        candidate = task_match.group(1).strip()
        if candidate:
            return sanitize_session_label(candidate)
    for raw_line in body.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        for prefix in ("task:", "task title:", "title:", "任務：", "任務:"):
            if line.lower().startswith(prefix):
                candidate = line[len(prefix) :].strip()
                if candidate:
                    return sanitize_session_label(candidate)
    first_line = next((ln.strip() for ln in body.splitlines() if ln.strip()), "")
    if first_line:
        return sanitize_session_label(first_line)
    return None


def parse_payload(raw_payload: Any) -> dict[str, Any]:
    """Parse an inbox message payload whether it is already a dict or a JSON-encoded string."""
    if isinstance(raw_payload, dict):
        return raw_payload
    if isinstance(raw_payload, str) and raw_payload.strip():
        try:
            parsed = json.loads(raw_payload)
        except ValueError:
            return {}
        if isinstance(parsed, dict):
            return parsed
    return {}


def extract_inbox_items(parsed: Any) -> list[dict[str, Any]]:
    if isinstance(parsed, list):
        return [item for item in parsed if isinstance(item, dict)]
    if not isinstance(parsed, dict):
        return []
    for key in ("items", "messages", "entries", "inbox"):
        val = parsed.get(key)
        if isinstance(val, list):
            return [item for item in val if isinstance(item, dict)]
    result = parsed.get("result")
    if isinstance(result, list):
        return [item for item in result if isinstance(item, dict)]
    if isinstance(result, dict):
        for key in ("items", "messages", "entries", "inbox"):
            val = result.get(key)
            if isinstance(val, list):
                return [item for item in val if isinstance(item, dict)]
    return []


def parse_utc_timestamp(value: Any) -> datetime | None:
    if value is None or isinstance(value, bool):
        return None
    if isinstance(value, (int, float)):
        num = float(value)
        if not math.isfinite(num) or num <= 0:
            return None
        ts_seconds = num / 1000.0 if num >= 1e11 else num
        try:
            return datetime.fromtimestamp(ts_seconds, tz=timezone.utc)
        except (OSError, OverflowError, ValueError):
            return None
    if isinstance(value, str) and value.strip():
        raw = value.strip()
        try:
            if raw.endswith("Z"):
                raw = raw[:-1] + "+00:00"
            dt = datetime.fromisoformat(raw)
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=timezone.utc)
            return dt.astimezone(timezone.utc)
        except ValueError:
            return None
    return None


def extract_sequence(item: dict[str, Any]) -> int | None:
    seq = item.get("sequence")
    if isinstance(seq, (int, float)) and not isinstance(seq, bool):
        return int(seq)
    return None


def item_sort_key(item: dict[str, Any], index: int) -> tuple[int, float, int]:
    seq = extract_sequence(item)
    if seq is not None:
        return (2, float(seq), -index)
    for key in ("updated_at", "updatedAt", "created_at", "createdAt", "timestamp", "ts"):
        dt = parse_utc_timestamp(item.get(key))
        if dt is not None:
            return (1, dt.timestamp(), index)
    return (0, 0.0, index)


def extract_approval_state(item: dict[str, Any], payload: dict[str, Any], approval: dict[str, Any]) -> str:
    for candidate in (approval.get("state"), payload.get("state"), item.get("state")):
        if isinstance(candidate, str) and candidate.strip():
            return candidate.strip().lower()
    return ""


def extract_outcome_by(item: dict[str, Any], payload: dict[str, Any], approval: dict[str, Any]) -> str:
    for container in (approval, payload, item):
        outcome = container.get("outcome")
        if isinstance(outcome, dict):
            by = outcome.get("by")
            if isinstance(by, str) and by.strip():
                return by.strip().lower()
    return ""


def extract_created_at(
    item: dict[str, Any],
    payload: dict[str, Any],
    approval: dict[str, Any],
) -> datetime | None:
    for container in (item, payload, approval):
        for key in ("created_at", "createdAt", "timestamp", "ts", "updated_at", "updatedAt"):
            dt = parse_utc_timestamp(container.get(key))
            if dt is not None:
                return dt
    return None


def extract_dispatch_id(
    item: dict[str, Any],
    payload: dict[str, Any],
    approval: dict[str, Any],
    dispatch_hint: str | None = None,
) -> str:
    worker = approval.get("worker") if isinstance(approval.get("worker"), dict) else {}
    for candidate in (
        item.get("dispatchId"),
        item.get("dispatch_id"),
        payload.get("dispatchId"),
        payload.get("dispatch_id"),
        approval.get("dispatchId"),
        approval.get("dispatch_id"),
        worker.get("dispatchId"),
        worker.get("dispatch_id"),
        dispatch_hint,
    ):
        if isinstance(candidate, str) and candidate.strip():
            return candidate.strip()
    return ""


def build_approval_entry(
    *,
    approval_id: str,
    item: dict[str, Any],
    payload: dict[str, Any],
    approval: dict[str, Any],
    is_answered: bool,
    outcome_by: str = "",
    sequence: int | None = None,
    created_at: datetime | None = None,
    dispatch_hint: str | None = None,
) -> dict[str, Any]:
    """Build normalized approval metadata dictionary from parsed Orca inbox message components."""
    worker = approval.get("worker") if isinstance(approval.get("worker"), dict) else {}
    summary = approval.get("summary") if isinstance(approval.get("summary"), dict) else {}

    dispatch_id = extract_dispatch_id(item, payload, approval, dispatch_hint=dispatch_hint)
    task_id = str(
        item.get("taskId")
        or item.get("task_id")
        or payload.get("taskId")
        or payload.get("task_id")
        or worker.get("taskId")
        or worker.get("task_id")
        or ""
    ).strip()
    handle = str(
        item.get("handle")
        or item.get("from")
        or item.get("sender")
        or payload.get("handle")
        or worker.get("handle")
        or ""
    ).strip()

    latest_state = extract_approval_state(item, payload, approval)

    summary_title = str(summary.get("title") or "").strip()
    raw_detail = summary.get("detail")
    detail_opt: str | None = raw_detail if isinstance(raw_detail, str) else None
    summary_detail = detail_opt or ""
    summary_reason = str(summary.get("reason") or "").strip()
    body = str(item.get("body") or "")
    subject = str(item.get("subject") or "").strip()

    title = summary_title or subject or "Orca Worker Approval"
    content_parts: list[str] = []
    if summary_detail.strip():
        content_parts.append(summary_detail)
    elif summary_title:
        content_parts.append(summary_title)
    elif body.strip():
        content_parts.append(body.strip())
    if summary_reason and summary_reason not in (summary_detail or ""):
        content_parts.append(f"Reason: {summary_reason}")
    full_content = "\n".join(content_parts) if content_parts else title

    raw_agent = str(approval.get("agent") or item.get("agent") or "").strip()
    agent = raw_agent.lower() if raw_agent else infer_agent_from_approval_id(approval_id)

    task_title = extract_task_title_from_body(body)
    session_label = sanitize_session_label(
        task_title or subject or task_id or handle,
        fallback="orca-worker",
    )

    explicit_kind = approval.get("kind") or summary.get("kind")
    kind = infer_approval_kind(
        summary_title or title,
        detail_opt,
        explicit_kind=explicit_kind if isinstance(explicit_kind, str) else None,
        full_content=full_content,
    )

    evaluated_complete, _ = evaluate_content_completeness(kind, title, detail_opt, full_content)
    raw_complete = approval.get("contentComplete")
    if raw_complete is False:
        content_complete = False
    else:
        content_complete = evaluated_complete

    return {
        "approval_id": approval_id,
        "dispatch_id": dispatch_id,
        "task_id": task_id,
        "handle": handle,
        "state": "answered" if is_answered else (latest_state or "open"),
        "already_answered": is_answered,
        "outcome_by": outcome_by,
        "sequence": sequence,
        "created_at": created_at,
        "agent": agent,
        "session_label": session_label,
        "kind": kind,
        "title": title,
        "detail": detail_opt,
        "full_content": full_content,
        "content_complete": content_complete,
    }


def summarize_inbox_approvals(parsed: Any) -> tuple[dict[str, dict[str, Any]], int]:
    """Aggregate inbox messages by approvalId (ordered by sequence/timestamp) and return (by_id, max_seq)."""
    items = extract_inbox_items(parsed)
    grouped: dict[str, list[tuple[int, dict[str, Any], dict[str, Any], dict[str, Any]]]] = {}
    max_seq = 0

    for idx, item in enumerate(items):
        seq = extract_sequence(item)
        if seq is not None and seq > max_seq:
            max_seq = seq
        payload = parse_payload(item.get("payload"))
        approval = payload.get("approval") if isinstance(payload.get("approval"), dict) else {}
        approval_id = approval.get("approvalId") or approval.get("approval_id")
        if isinstance(approval_id, str) and approval_id.strip():
            grouped.setdefault(approval_id.strip(), []).append((idx, item, payload, approval))

    by_id: dict[str, dict[str, Any]] = {}
    for approval_id, entries in grouped.items():
        entries_sorted = sorted(entries, key=lambda e: item_sort_key(e[1], e[0]))

        seq_candidates = [extract_sequence(e[1]) for e in entries_sorted]
        numeric_seqs = [s for s in seq_candidates if s is not None]
        latest_seq = max(numeric_seqs) if numeric_seqs else None

        answered_entries = [
            e for e in entries_sorted if extract_approval_state(e[1], e[2], e[3]) == "answered"
        ]
        open_entries = [
            e for e in entries_sorted if extract_approval_state(e[1], e[2], e[3]) == "open"
        ]

        if answered_entries:
            _, latest_item, latest_payload, latest_approval = answered_entries[-1]
            is_answered = True
            outcome_by = extract_outcome_by(latest_item, latest_payload, latest_approval)
        else:
            _, latest_item, latest_payload, latest_approval = (
                open_entries[-1] if open_entries else entries_sorted[-1]
            )
            is_answered = False
            outcome_by = ""

        # Use earliest open message's created_at when available (reflects original escalation time)
        created_at = None
        for _, cand_item, cand_payload, cand_approval in (open_entries or entries_sorted):
            created_at = extract_created_at(cand_item, cand_payload, cand_approval)
            if created_at is not None:
                break

        by_id[approval_id] = build_approval_entry(
            approval_id=approval_id,
            item=latest_item,
            payload=latest_payload,
            approval=latest_approval,
            is_answered=is_answered,
            outcome_by=outcome_by,
            sequence=latest_seq,
            created_at=created_at,
        )

    return by_id, max_seq


def _default_subprocess_runner(cmd: list[str], **kwargs: Any) -> subprocess.CompletedProcess[str]:
    run_kwargs = dict(kwargs)
    if "creationflags" not in run_kwargs:
        creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
        if creationflags:
            run_kwargs["creationflags"] = creationflags
    return subprocess.run(cmd, **run_kwargs)


class OrcaInboxWatcher:
    """Strictly read-only background watcher polling `orca orchestration inbox` for fast notification & sync."""

    def __init__(
        self,
        store: ApprovalStore,
        *,
        ttl_seconds: float = DEFAULT_TTL_SECONDS,
        poll_interval: float = DEFAULT_POLL_INTERVAL_SECONDS,
        backoff_base: float = DEFAULT_BACKOFF_BASE_SECONDS,
        max_backoff: float = DEFAULT_MAX_BACKOFF_SECONDS,
        inbox_limit: int = DEFAULT_INBOX_LIMIT,
        baseline_limit: int = DEFAULT_BASELINE_LIMIT,
        cli_timeout: float = DEFAULT_CLI_TIMEOUT_SECONDS,
        startup_skew_seconds: float = DEFAULT_STARTUP_SKEW_SECONDS,
        warn_throttle_seconds: float = DEFAULT_WARN_THROTTLE_SECONDS,
        which_fn: Callable[[str], str | None] = shutil.which,
        runner: Callable[..., subprocess.CompletedProcess[str]] = _default_subprocess_runner,
        now_utc_fn: Callable[[], datetime] | None = None,
        monotonic_fn: Callable[[], float] = time.monotonic,
        redacted_secrets: Callable[[], tuple[str, ...]] | None = None,
    ) -> None:
        self._store = store
        self.ttl_seconds = float(ttl_seconds)
        self.poll_interval = max(0.01, float(poll_interval))
        self.backoff_base = max(0.01, float(backoff_base))
        self.max_backoff = max(self.backoff_base, float(max_backoff))
        self.inbox_limit = max(1, int(inbox_limit))
        self.baseline_limit = max(1, int(baseline_limit))
        self.cli_timeout = max(0.1, float(cli_timeout))
        self.startup_skew_seconds = max(0.0, float(startup_skew_seconds))
        self.warn_throttle_seconds = max(0.0, float(warn_throttle_seconds))
        self._which = which_fn
        self._runner = runner
        self._now_utc = now_utc_fn if now_utc_fn is not None else (lambda: datetime.now(timezone.utc))
        self._monotonic = monotonic_fn
        self._redacted_secrets = redacted_secrets

        self.startup_utc: datetime = self._now_utc()
        self.baseline_ids: set[str] = set()
        self.baseline_max_seq: int = 0
        self.baseline_initialized: bool = False
        self.baseline_succeeded: bool = False

        self.consecutive_failures: int = 0
        self.current_interval: float = self.poll_interval
        self._last_warn_mono: float = -1e9
        self._last_warn_key: str = ""

    def _redact(self, text: str) -> str:
        result = str(text)
        if self._redacted_secrets is not None:
            for secret in self._redacted_secrets():
                if secret and secret in result:
                    result = result.replace(secret, "[REDACTED]")
        return result

    def _log_throttled_warning(self, key: str, message: str) -> None:
        now_mono = self._monotonic()
        if (
            self.consecutive_failures <= 1
            or key != self._last_warn_key
            or (now_mono - self._last_warn_mono) >= self.warn_throttle_seconds
        ):
            self._last_warn_mono = now_mono
            self._last_warn_key = key
            logger.warning("%s", self._redact(message))

    def _record_success(self) -> None:
        self.consecutive_failures = 0
        self.current_interval = self.poll_interval

    def _record_failure(self, key: str, detail: str) -> None:
        self.consecutive_failures += 1
        backoff = self.backoff_base * (2 ** (self.consecutive_failures - 1))
        self.current_interval = min(self.max_backoff, backoff)
        self._log_throttled_warning(
            key,
            f"Orca inbox watcher error ({key}): {detail}; next retry in {self.current_interval:.1f}s",
        )

    def _query_inbox(self, limit: int) -> tuple[dict[str, dict[str, Any]], int]:
        orca_bin = self._which("orca")
        if not orca_bin:
            raise FileNotFoundError("orca CLI executable not found in PATH")
        completed = self._runner(
            [orca_bin, "orchestration", "inbox", "--limit", str(int(limit)), "--full", "--json"],
            shell=False,
            capture_output=True,
            text=True,
            encoding="utf-8",
            timeout=self.cli_timeout,
        )
        if completed.returncode != 0:
            err = (completed.stderr or completed.stdout or "").strip() or f"exit code {completed.returncode}"
            raise RuntimeError(f"orca orchestration inbox exited {completed.returncode}: {err}")
        parsed = json.loads(completed.stdout or "")
        return summarize_inbox_approvals(parsed)

    def initialize_baseline(self) -> bool:
        """Capture startup baseline so historical escalations are NEVER replayed to mobile."""
        if self.baseline_initialized:
            return self.baseline_succeeded

        self.startup_utc = self._now_utc()
        self.baseline_initialized = True
        try:
            by_id, max_seq = self._query_inbox(self.baseline_limit)
            self.baseline_ids = set(by_id.keys())
            self.baseline_max_seq = max_seq
            self.baseline_succeeded = True
            self._record_success()
            return True
        except Exception as exc:
            self.baseline_ids = set()
            self.baseline_max_seq = 0
            self.baseline_succeeded = False
            self._record_failure(exc.__class__.__name__, f"baseline scan failed: {exc}")
            return False

    def _is_new_open_eligible(self, entry: dict[str, Any], now_utc: datetime) -> bool:
        approval_id = entry["approval_id"]
        if approval_id in self.baseline_ids:
            return False

        seq = entry.get("sequence")
        if self.baseline_max_seq > 0 and seq is not None and seq <= self.baseline_max_seq:
            return False

        created_at = entry.get("created_at")
        cutoff = self.startup_utc - timedelta(seconds=self.startup_skew_seconds)
        if isinstance(created_at, datetime):
            if created_at < cutoff:
                return False
            age_seconds = (now_utc - created_at).total_seconds()
            if age_seconds > self.ttl_seconds:
                return False
        elif not self.baseline_succeeded:
            # Fail-safe when baseline failed and message lacks a timestamp: do not replay unknown historical items.
            self.baseline_ids.add(approval_id)
            return False

        return True

    def poll_once(self) -> list[dict[str, Any]]:
        """Run one read-only inbox poll and return outbound WebSocket payloads to broadcast."""
        if not self.baseline_initialized:
            self.initialize_baseline()

        try:
            by_id, _ = self._query_inbox(self.inbox_limit)
        except Exception as exc:
            self._record_failure(exc.__class__.__name__, str(exc))
            return []

        self._record_success()
        now_utc = self._now_utc()
        broadcasts: list[dict[str, Any]] = []

        # Process in sequence order (oldest new item first) for deterministic mobile presentation
        ordered = sorted(
            by_id.values(),
            key=lambda e: (e["sequence"] if e.get("sequence") is not None else 0, e["approval_id"]),
        )

        for entry in ordered:
            approval_id = entry["approval_id"]
            state = entry["state"]

            if state == "open":
                if not self._is_new_open_eligible(entry, now_utc):
                    continue
                if self._store.get_by_source_approval_id(approval_id) is not None:
                    continue
                try:
                    created = self._store.create_approval(
                        source="orca_worker",
                        agent=entry["agent"],
                        session_label=entry["session_label"],
                        dispatch_ref=entry["dispatch_id"] or None,
                        source_approval_id=approval_id,
                        kind=entry["kind"],
                        title=entry["title"],
                        detail=entry.get("detail"),
                        full_content=entry["full_content"],
                        content_complete=entry["content_complete"],
                        ttl_seconds=self.ttl_seconds,
                    )
                except (TypeError, ValueError) as exc:
                    self._log_throttled_warning("create_approval", f"Skipping invalid inbox approval: {exc}")
                    continue

                if created.expired_broadcast is not None:
                    broadcasts.append(created.expired_broadcast)
                if not created.reused_existing and created.ws_request is not None:
                    broadcasts.append(created.ws_request)

            elif state == "answered":
                record = self._store.get_by_source_approval_id(approval_id)
                if record is None or record.status not in ACTIVE_STATUSES:
                    continue

                outcome_by = str(entry.get("outcome_by") or "").strip().lower()
                # If mobile already requested deny or allow and coordinator (not worker-chat) answered it,
                # let coordinator's own POST /resolved(outcome="denied"|"allowed") finalize cleanly.
                if record.status in {"deny_requested", "allow_requested"} and outcome_by != "worker-chat":
                    continue

                try:
                    _, resolved_broadcast, idempotent = self._store.resolve_external(
                        approval_ref=record.approval_ref,
                        outcome="already_resolved",
                        message=PC_RESOLVED_MESSAGE,
                    )
                except ApprovalConflictError:
                    continue

                if not idempotent and resolved_broadcast is not None:
                    broadcasts.append(resolved_broadcast)

        return broadcasts
