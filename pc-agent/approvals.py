"""Phase B (Plan B2: Controlled Conditional Remote Allow) AI approval relay store,
fail-closed completeness evaluator, canonical SHA-256, and append-only audit logger."""

from __future__ import annotations

import asyncio
import hashlib
import hmac
import json
import re
import secrets
import threading
import time
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable

DEFAULT_TTL_SECONDS = 60
MIN_TTL_SECONDS = 30
MAX_TTL_SECONDS = 120
QUEUE_WAIT_TTL_MULTIPLIER = 3
DENY_EXECUTION_GRACE_SECONDS = 60
MAX_WAIT_TIMEOUT_SECONDS = 60.0
CONTENT_LENGTH_CAP = 2000

VALID_APPROVAL_KINDS = frozenset({"command", "file_edit", "other"})
ALLOW_ELIGIBLE_KINDS = frozenset({"command", "file_edit"})
ACTIVE_STATUSES = frozenset({"pending", "deny_requested", "allow_requested"})
VALID_RESOLVED_OUTCOMES = frozenset(
    {"allowed", "denied", "already_resolved", "delivery_failed", "expired"}
)
ALLOWED_ACTIONS_PHASE_A = ("deny",)
ALLOWED_ACTIONS_DENY_ONLY = ("deny",)
ALLOWED_ACTIONS_ALLOW_DENY = ("allow", "deny")

SHA256_HEX_RE = re.compile(r"^[0-9a-f]{64}$")
UNIFIED_DIFF_HUNK_RE = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")

ALLOW_DISABLED_MESSAGE = "Allow is disabled; approve on PC"
ALLOW_BLOCKED_MESSAGE = "內容不完整或類型不允許，禁止遠端允許，請於電腦端處理"
EXPIRED_MESSAGE = "Approval request expired; handle on PC"
ALREADY_RESOLVED_MESSAGE = "Approval request already resolved"
INVALID_HASH_MESSAGE = "content_sha256 verification failed"
UNKNOWN_REF_MESSAGE = "Unknown approval_ref"
DENIED_MESSAGE = "Approval request denied"
ALLOWED_MESSAGE = "Approval request allowed"
DENY_REQUESTED_MESSAGE = "拒絕請求已送交電腦端執行，等待電腦端確認"
DENY_TIMEOUT_MESSAGE = "電腦端未於時限內完成拒絕，請直接於電腦端處理"
ALLOW_REQUESTED_MESSAGE = "允許請求已送交電腦端執行，等待電腦端確認"
ALLOW_TIMEOUT_MESSAGE = "電腦端未於時限內完成允許，請直接於電腦端處理"

DEFAULT_AUDIT_LOG_PATH = Path(__file__).resolve().parent / "audit" / "approvals.jsonl"


class ApprovalConflictError(Exception):
    """Raised when attempting an invalid or conflicting terminal approval transition."""


def format_utc_iso(epoch_seconds: float) -> str:
    """Format Unix epoch seconds as ISO-8601 UTC string (YYYY-MM-DDTHH:MM:SSZ)."""
    return datetime.fromtimestamp(epoch_seconds, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def compute_content_sha256(
    source: str,
    agent: str,
    session_label: str,
    kind: str,
    title: str,
    full_content: str,
) -> str:
    """Compute Protocol v0.8/v0.9 Section 13.3 canonical length-prefixed UTF-8 SHA-256 digest."""
    fields = (source, agent, session_label, kind, title, full_content)
    buf = bytearray()
    for idx, value in enumerate(fields):
        if not isinstance(value, str):
            raise TypeError(f"Canonical hash field at index {idx} must be a string")
        raw = value.encode("utf-8")
        buf.extend(f"{len(raw)}:".encode("ascii"))
        buf.extend(raw)
        buf.extend(b"\n")
    return hashlib.sha256(buf).hexdigest()


def evaluate_content_completeness(
    kind: str,
    title: str,
    detail: str | None,
    full_content: str,
) -> tuple[bool, str | None]:
    """Fail-closed completeness check shared by orca_watcher, relay_bridge, and ApprovalStore.

    Returns (is_complete, failure_reason_or_none).
    """
    if (
        not isinstance(title, str)
        or not title.strip()
        or not isinstance(full_content, str)
        or not full_content.strip()
    ):
        return False, "empty_content"

    detail_str = detail if isinstance(detail, str) else None

    if (
        title.rstrip().endswith("\u2026")
        or (detail_str is not None and detail_str.rstrip().endswith("\u2026"))
        or full_content.rstrip().endswith("\u2026")
    ):
        return False, "ellipsis_truncated"

    if len(title) >= CONTENT_LENGTH_CAP:
        return False, "length_cap_reached"
    if detail_str is not None:
        if len(detail_str) >= CONTENT_LENGTH_CAP:
            return False, "length_cap_reached"
    elif len(full_content) >= CONTENT_LENGTH_CAP:
        return False, "length_cap_reached"

    clean_kind = kind.strip() if isinstance(kind, str) else ""
    if clean_kind == "file_edit":
        diff_text = detail_str if (detail_str is not None and detail_str.strip()) else full_content
        if not isinstance(diff_text, str) or not diff_text.strip():
            return False, "missing_file_diff"

        lines = diff_text.splitlines()
        hunk_indices: list[tuple[int, int, int]] = []
        for idx, line in enumerate(lines):
            match = UNIFIED_DIFF_HUNK_RE.match(line)
            if match:
                old_count = int(match.group(2)) if match.group(2) is not None else 1
                new_count = int(match.group(4)) if match.group(4) is not None else 1
                hunk_indices.append((idx, old_count, new_count))

        if not hunk_indices:
            return False, "missing_diff_hunk"

        for h_pos, (start_idx, old_count, new_count) in enumerate(hunk_indices):
            end_idx = hunk_indices[h_pos + 1][0] if (h_pos + 1) < len(hunk_indices) else len(lines)
            actual_old = 0
            actual_new = 0
            for line in lines[start_idx + 1 : end_idx]:
                if (
                    line.startswith("--- ")
                    or line.startswith("+++ ")
                    or line.startswith("diff --git ")
                    or line.startswith("index ")
                ):
                    break
                if line == r"\ No newline at end of file":
                    continue
                if line.startswith("-"):
                    actual_old += 1
                elif line.startswith("+"):
                    actual_new += 1
                elif line.startswith(" "):
                    actual_old += 1
                    actual_new += 1
                else:
                    # Any non-diff line (e.g., blank separator, next hunk file path header, trailing text,
                    # or mid-hunk corruption) terminates the current hunk.
                    break
            if actual_old != old_count or actual_new != new_count:
                return False, "diff_hunk_mismatch"

    return True, None


class ApprovalAuditLogger:
    """Append-only UTF-8 JSONL audit logger for approval lifecycle and rejection events."""

    def __init__(
        self,
        path: Path | str = DEFAULT_AUDIT_LOG_PATH,
        *,
        wall_clock: Callable[[], float] = time.time,
        redacted_secrets: Callable[[], tuple[str, ...]] | None = None,
    ) -> None:
        self.path = Path(path)
        self._wall_clock = wall_clock
        self._redacted_secrets = redacted_secrets
        self._lock = threading.Lock()

    def _sanitize_text(self, value: str | None) -> str | None:
        if value is None:
            return None
        text = str(value)
        if self._redacted_secrets is not None:
            for secret in self._redacted_secrets():
                if secret and secret in text:
                    text = text.replace(secret, "[REDACTED]")
        return text

    def write(
        self,
        *,
        approval_ref: str,
        source: str,
        agent: str,
        dispatch_ref: str | None,
        kind: str,
        full_content: str,
        content_sha256: str,
        decision: str | None,
        outcome: str,
        client_ip: str | None,
        error_summary: str | None,
        event: str | None = None,
        prev_status: str | None = None,
        status: str | None = None,
        source_approval_id: str | None = None,
        content_complete: bool | None = None,
        reason: str | None = None,
        message: str | None = None,
        timestamp: str | None = None,
    ) -> dict[str, Any]:
        entry: dict[str, Any] = {
            "timestamp": timestamp or format_utc_iso(self._wall_clock()),
            "event": event or outcome,
            "prev_status": prev_status,
            "status": status,
            "approval_ref": approval_ref,
            "source_approval_id": self._sanitize_text(source_approval_id),
            "source": source,
            "agent": agent,
            "dispatch_ref": dispatch_ref,
            "kind": kind,
            "full_content": self._sanitize_text(full_content) or "",
            "content_complete": content_complete,
            "content_sha256": content_sha256,
            "decision": decision,
            "outcome": outcome,
            "reason": self._sanitize_text(reason),
            "message": self._sanitize_text(message),
            "client_ip": client_ip,
            "error_summary": self._sanitize_text(error_summary),
        }
        line = json.dumps(entry, ensure_ascii=False) + "\n"
        with self._lock:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            with self.path.open("a", encoding="utf-8") as handle:
                handle.write(line)
                handle.flush()
        return entry


@dataclass
class ApprovalRecord:
    approval_ref: str
    source: str
    agent: str
    session_label: str
    dispatch_ref: str | None
    kind: str
    title: str
    full_content: str
    content_complete: bool
    content_sha256: str
    created_at: str
    expires_at: str
    created_monotonic: float
    expires_monotonic: float
    ttl_seconds: float = DEFAULT_TTL_SECONDS
    displayed_activated: bool = True
    allowed_actions: tuple[str, ...] = ALLOWED_ACTIONS_DENY_ONLY
    completeness_reason: str | None = None
    source_approval_id: str | None = None
    status: str = "pending"
    decision: str | None = None
    outcome: str | None = None
    reason: str | None = None
    resolved_at: str | None = None
    message: str | None = None
    _waiters: list[tuple[asyncio.AbstractEventLoop, asyncio.Event]] = field(
        default_factory=list, repr=False
    )

    def to_ws_request(self, *, server_now: str) -> dict[str, Any]:
        """Build outbound WebSocket approval_request (NEVER includes source_approval_id or dispatch_ref)."""
        return {
            "type": "approval_request",
            "approval_ref": self.approval_ref,
            "source": self.source,
            "agent": self.agent,
            "session_label": self.session_label,
            "kind": self.kind,
            "title": self.title,
            "full_content": self.full_content,
            "content_complete": self.content_complete,
            "content_sha256": self.content_sha256,
            "allowed_actions": list(self.allowed_actions),
            "created_at": self.created_at,
            "expires_at": self.expires_at,
            "server_now": server_now,
        }

    def to_ws_resolved(self) -> dict[str, Any]:
        return {
            "type": "approval_resolved",
            "approval_ref": self.approval_ref,
            "outcome": self.outcome or self.status,
            "resolved_at": self.resolved_at,
            "message": self.message or "",
        }

    def to_status_dict(self) -> dict[str, Any]:
        return {
            "ok": True,
            "approval_ref": self.approval_ref,
            "status": self.status,
            "decision": self.decision,
            "outcome": self.outcome,
            "reason": self.reason,
            "message": self.message,
            "content_complete": self.content_complete,
            "allowed_actions": list(self.allowed_actions),
            "content_sha256": self.content_sha256,
            "created_at": self.created_at,
            "expires_at": self.expires_at,
            "resolved_at": self.resolved_at,
            "displayed_activated": self.displayed_activated,
        }

    def notify_waiters(self) -> None:
        for loop, event in list(self._waiters):
            try:
                loop.call_soon_threadsafe(event.set)
            except RuntimeError:
                pass


@dataclass(frozen=True)
class DecisionOutcome:
    ok: bool
    outcome: str
    message: str
    broadcast_resolved: dict[str, Any] | None = None


@dataclass(frozen=True)
class CreateApprovalResult:
    record: ApprovalRecord
    ws_request: dict[str, Any] | None
    reused_existing: bool
    expired_broadcast: dict[str, Any] | None = None


class ApprovalStore:
    """In-memory Phase B (Plan B2) two-phase approval state machine with monotonic TTL and audit log."""

    def __init__(
        self,
        *,
        audit_logger: ApprovalAuditLogger | None = None,
        audit_log_path: Path | str = DEFAULT_AUDIT_LOG_PATH,
        default_ttl_seconds: float = DEFAULT_TTL_SECONDS,
        min_ttl_seconds: float = MIN_TTL_SECONDS,
        max_ttl_seconds: float = MAX_TTL_SECONDS,
        deny_execution_grace_seconds: float = DENY_EXECUTION_GRACE_SECONDS,
        auto_deny_on_timeout: bool = False,
        allow_enabled: bool = True,
        clock: Callable[[], float] = time.monotonic,
        wall_clock: Callable[[], float] = time.time,
        redacted_secrets: Callable[[], tuple[str, ...]] | None = None,
    ) -> None:
        self.min_ttl_seconds = float(min_ttl_seconds)
        self.max_ttl_seconds = float(max_ttl_seconds)
        self.default_ttl_seconds = float(default_ttl_seconds)
        self.deny_execution_grace_seconds = max(0.0, float(deny_execution_grace_seconds))
        self.auto_deny_on_timeout = bool(auto_deny_on_timeout)
        self.allow_enabled = bool(allow_enabled)
        self._clock = clock
        self._wall_clock = wall_clock
        self.audit = audit_logger or ApprovalAuditLogger(
            audit_log_path,
            wall_clock=wall_clock,
            redacted_secrets=redacted_secrets,
        )
        self._records: dict[str, ApprovalRecord] = {}
        self._by_source_approval_id: dict[str, str] = {}
        self._lock = threading.Lock()

    def _generate_approval_ref(self) -> str:
        for _ in range(16):
            candidate = secrets.token_hex(16)
            if candidate not in self._records:
                return candidate
        return secrets.token_hex(16)

    def _expire_record_locked(self, record: ApprovalRecord, now_mono: float) -> bool:
        if record.status not in ACTIVE_STATUSES:
            return False
        if now_mono < record.expires_monotonic:
            return False

        prev_status = record.status
        resolved_at = format_utc_iso(self._wall_clock())
        if prev_status == "pending":
            record.status = "expired"
            record.decision = None
            record.outcome = "expired"
            record.resolved_at = resolved_at
            record.message = EXPIRED_MESSAGE
            audit_event = "expired"
            error_summary = EXPIRED_MESSAGE
        elif prev_status == "allow_requested":
            record.status = "delivery_failed"
            record.outcome = "delivery_failed"
            record.resolved_at = resolved_at
            record.message = ALLOW_TIMEOUT_MESSAGE
            audit_event = "allow_failed"
            error_summary = ALLOW_TIMEOUT_MESSAGE
        else:
            # deny_requested timed out without PC confirmation -> fail closed as delivery_failed
            record.status = "delivery_failed"
            record.outcome = "delivery_failed"
            record.resolved_at = resolved_at
            record.message = DENY_TIMEOUT_MESSAGE
            audit_event = "deny_failed"
            error_summary = DENY_TIMEOUT_MESSAGE

        record.notify_waiters()

        self.audit.write(
            event=audit_event,
            prev_status=prev_status,
            status=record.status,
            approval_ref=record.approval_ref,
            source_approval_id=record.source_approval_id,
            source=record.source,
            agent=record.agent,
            dispatch_ref=record.dispatch_ref,
            kind=record.kind,
            full_content=record.full_content,
            content_complete=record.content_complete,
            content_sha256=record.content_sha256,
            decision=record.decision,
            outcome=record.outcome,
            reason=record.reason,
            message=record.message,
            client_ip=None,
            error_summary=error_summary,
            timestamp=resolved_at,
        )
        return True

    def get_by_source_approval_id(self, source_approval_id: str) -> ApprovalRecord | None:
        """Look up an approval record by its local-only Orca source_approval_id."""
        if not isinstance(source_approval_id, str) or not source_approval_id.strip():
            return None
        key = source_approval_id.strip()
        with self._lock:
            ref = self._by_source_approval_id.get(key)
            if ref is None:
                return None
            return self._records.get(ref)

    def create_approval(
        self,
        *,
        source: str,
        agent: str,
        session_label: str,
        kind: str,
        title: str,
        full_content: str,
        content_complete: bool,
        detail: str | None = None,
        dispatch_ref: str | None = None,
        source_approval_id: str | None = None,
        ttl_seconds: float | None = None,
    ) -> CreateApprovalResult:
        """Create a new approval request or reuse an existing one with the same source_approval_id."""
        if not isinstance(source, str) or not source.strip():
            raise ValueError("source must be a non-empty string")
        if not isinstance(agent, str) or not agent.strip():
            raise ValueError("agent must be a non-empty string")
        if not isinstance(session_label, str) or not session_label.strip():
            raise ValueError("session_label must be a non-empty string")
        if not isinstance(kind, str) or kind.strip() not in VALID_APPROVAL_KINDS:
            raise ValueError("kind must be one of: command, file_edit, other")
        if not isinstance(title, str) or not title.strip():
            raise ValueError("title must be a non-empty string")
        if not isinstance(full_content, str):
            raise ValueError("full_content must be a string")
        if not isinstance(content_complete, bool):
            raise ValueError("content_complete must be a boolean")
        if detail is not None and not isinstance(detail, str):
            raise ValueError("detail must be a string or null")
        if dispatch_ref is not None and not isinstance(dispatch_ref, str):
            raise ValueError("dispatch_ref must be a string or null")
        if source_approval_id is not None and not isinstance(source_approval_id, str):
            raise ValueError("source_approval_id must be a string or null")

        if ttl_seconds is None:
            resolved_ttl = self.default_ttl_seconds
        else:
            if isinstance(ttl_seconds, bool) or not isinstance(ttl_seconds, (int, float)):
                raise ValueError("ttl_seconds must be a number")
            resolved_ttl = float(ttl_seconds)

        if resolved_ttl < self.min_ttl_seconds or resolved_ttl > self.max_ttl_seconds:
            raise ValueError(
                f"ttl_seconds must be between {int(self.min_ttl_seconds)} and {int(self.max_ttl_seconds)}"
            )

        clean_source = source.strip()
        clean_agent = agent.strip()
        clean_session = session_label.strip()
        clean_kind = kind.strip()
        clean_title = title.strip()
        clean_dispatch_ref = (
            dispatch_ref.strip() if isinstance(dispatch_ref, str) and dispatch_ref.strip() else None
        )
        clean_source_approval_id = (
            source_approval_id.strip()
            if isinstance(source_approval_id, str) and source_approval_id.strip()
            else None
        )

        # Independent backend fail-closed re-evaluation: never blindly trust caller's content_complete=True
        evaluated_complete, completeness_reason = evaluate_content_completeness(
            clean_kind,
            clean_title,
            detail,
            full_content,
        )
        effective_complete = bool(content_complete) and evaluated_complete
        if not content_complete and completeness_reason is None:
            completeness_reason = "caller_marked_incomplete"

        if self.allow_enabled and clean_kind in ALLOW_ELIGIBLE_KINDS and effective_complete:
            allowed_actions = ALLOWED_ACTIONS_ALLOW_DENY
        else:
            allowed_actions = ALLOWED_ACTIONS_DENY_ONLY

        digest = compute_content_sha256(
            clean_source,
            clean_agent,
            clean_session,
            clean_kind,
            clean_title,
            full_content,
        )

        with self._lock:
            now_mono = self._clock()
            if clean_source_approval_id is not None:
                existing_ref = self._by_source_approval_id.get(clean_source_approval_id)
                if existing_ref is not None:
                    existing = self._records.get(existing_ref)
                    if existing is not None:
                        newly_expired = self._expire_record_locked(existing, now_mono)
                        expired_broadcast = existing.to_ws_resolved() if newly_expired else None
                        return CreateApprovalResult(
                            record=existing,
                            ws_request=None,
                            reused_existing=True,
                            expired_broadcast=expired_broadcast,
                        )

            approval_ref = self._generate_approval_ref()
            now_wall = self._wall_clock()
            created_at = format_utc_iso(now_wall)
            has_active_other = any(
                existing_rec.status in ACTIVE_STATUSES and now_mono < existing_rec.expires_monotonic
                for existing_rec in self._records.values()
            )
            displayed_activated = not has_active_other
            initial_ttl = (
                resolved_ttl
                if displayed_activated
                else max(resolved_ttl * QUEUE_WAIT_TTL_MULTIPLIER, resolved_ttl)
            )
            expires_at = format_utc_iso(now_wall + initial_ttl)
            record = ApprovalRecord(
                approval_ref=approval_ref,
                source=clean_source,
                agent=clean_agent,
                session_label=clean_session,
                dispatch_ref=clean_dispatch_ref,
                source_approval_id=clean_source_approval_id,
                kind=clean_kind,
                title=clean_title,
                full_content=full_content,
                content_complete=effective_complete,
                content_sha256=digest,
                created_at=created_at,
                expires_at=expires_at,
                created_monotonic=now_mono,
                expires_monotonic=now_mono + initial_ttl,
                ttl_seconds=resolved_ttl,
                displayed_activated=displayed_activated,
                allowed_actions=allowed_actions,
                completeness_reason=completeness_reason,
            )
            self._records[approval_ref] = record
            if clean_source_approval_id is not None:
                self._by_source_approval_id[clean_source_approval_id] = approval_ref

            self.audit.write(
                event="created",
                prev_status=None,
                status="pending",
                approval_ref=approval_ref,
                source_approval_id=clean_source_approval_id,
                source=clean_source,
                agent=clean_agent,
                dispatch_ref=clean_dispatch_ref,
                kind=clean_kind,
                full_content=full_content,
                content_complete=effective_complete,
                content_sha256=digest,
                decision=None,
                outcome="pending",
                reason=completeness_reason,
                message=None,
                client_ip=None,
                error_summary=None,
                timestamp=created_at,
            )
            ws_payload = record.to_ws_request(server_now=created_at)
        return CreateApprovalResult(
            record=record,
            ws_request=ws_payload,
            reused_existing=False,
        )

    def create_request(
        self,
        *,
        source: str,
        agent: str,
        session_label: str,
        kind: str,
        title: str,
        full_content: str,
        content_complete: bool,
        detail: str | None = None,
        dispatch_ref: str | None = None,
        source_approval_id: str | None = None,
        ttl_seconds: float | None = None,
    ) -> tuple[ApprovalRecord, dict[str, Any]]:
        """Backward-compatible wrapper returning (record, ws_request_payload)."""
        result = self.create_approval(
            source=source,
            agent=agent,
            session_label=session_label,
            kind=kind,
            title=title,
            full_content=full_content,
            content_complete=content_complete,
            detail=detail,
            dispatch_ref=dispatch_ref,
            source_approval_id=source_approval_id,
            ttl_seconds=ttl_seconds,
        )
        ws_payload = (
            result.ws_request
            if result.ws_request is not None
            else result.record.to_ws_request(server_now=format_utc_iso(self._wall_clock()))
        )
        return result.record, ws_payload

    def get_pending_for_client(
        self,
    ) -> tuple[list[str], list[dict[str, Any]], list[dict[str, Any]]]:
        """Return (active pending/deny_requested/allow_requested refs, pending payloads, expired broadcasts)."""
        active_refs: list[str] = []
        pending_payloads: list[dict[str, Any]] = []
        expired_broadcasts: list[dict[str, Any]] = []
        with self._lock:
            now_mono = self._clock()
            now_iso = format_utc_iso(self._wall_clock())
            for record in self._records.values():
                if self._expire_record_locked(record, now_mono):
                    expired_broadcasts.append(record.to_ws_resolved())
                elif record.status in ACTIVE_STATUSES:
                    active_refs.append(record.approval_ref)
                    if record.status == "pending":
                        pending_payloads.append(record.to_ws_request(server_now=now_iso))
        return active_refs, pending_payloads, expired_broadcasts

    def list_pending_ws_requests(self) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
        """Return (pending approval_request payloads, any newly expired approval_resolved payloads)."""
        _, pending_payloads, expired_broadcasts = self.get_pending_for_client()
        return pending_payloads, expired_broadcasts

    def mark_displayed(self, approval_ref: str) -> ApprovalRecord | None:
        """Activate a queued pending approval's single-shot display TTL once it becomes visible on mobile."""
        if not isinstance(approval_ref, str) or not approval_ref.strip():
            return None
        ref_str = approval_ref.strip()

        with self._lock:
            record = self._records.get(ref_str)
            if record is None:
                return None

            now_mono = self._clock()
            if self._expire_record_locked(record, now_mono):
                return None

            if record.status != "pending" or record.displayed_activated:
                return None

            now_wall = self._wall_clock()
            activated_at = format_utc_iso(now_wall)
            record.displayed_activated = True
            record.expires_monotonic = now_mono + record.ttl_seconds
            record.expires_at = format_utc_iso(now_wall + record.ttl_seconds)

            self.audit.write(
                event="displayed_activated",
                prev_status="pending",
                status="pending",
                approval_ref=record.approval_ref,
                source_approval_id=record.source_approval_id,
                source=record.source,
                agent=record.agent,
                dispatch_ref=record.dispatch_ref,
                kind=record.kind,
                full_content=record.full_content,
                content_complete=record.content_complete,
                content_sha256=record.content_sha256,
                decision=None,
                outcome="pending",
                reason=None,
                message=f"Display countdown activated ({int(record.ttl_seconds)}s)",
                client_ip=None,
                error_summary=None,
                timestamp=activated_at,
            )
            return record

    def expire_due(self) -> list[dict[str, Any]]:
        """Expire all overdue active items, log audit entries, wake waiters, return broadcasts."""
        expired_broadcasts: list[dict[str, Any]] = []
        with self._lock:
            now_mono = self._clock()
            for record in self._records.values():
                if self._expire_record_locked(record, now_mono):
                    expired_broadcasts.append(record.to_ws_resolved())
        return expired_broadcasts

    def get_record(self, approval_ref: str) -> tuple[ApprovalRecord | None, dict[str, Any] | None]:
        """Fetch record by ref, expiring it if overdue. Returns (record, optional expired broadcast payload)."""
        with self._lock:
            record = self._records.get(approval_ref)
            if record is None:
                return None, None
            newly_expired = self._expire_record_locked(record, self._clock())
            broadcast = record.to_ws_resolved() if newly_expired else None
            return record, broadcast

    async def wait_for_resolution(
        self,
        approval_ref: str,
        *,
        timeout: float = 25.0,
    ) -> tuple[ApprovalRecord | None, dict[str, Any] | None]:
        """Long-poll until request leaves pending state (deny_requested/allow_requested/terminal), expires, or times out."""
        capped_timeout = min(max(0.0, float(timeout)), MAX_WAIT_TIMEOUT_SECONDS)
        loop = asyncio.get_running_loop()
        event = asyncio.Event()
        waiter = (loop, event)

        with self._lock:
            record = self._records.get(approval_ref)
            if record is None:
                return None, None
            if self._expire_record_locked(record, self._clock()):
                return record, record.to_ws_resolved()
            if record.status != "pending":
                return record, None
            remaining_ttl = max(0.0, record.expires_monotonic - self._clock())
            wait_secs = min(capped_timeout, remaining_ttl)
            if wait_secs <= 0.0:
                if self._expire_record_locked(record, self._clock()):
                    return record, record.to_ws_resolved()
                return record, None
            record._waiters.append(waiter)

        try:
            await asyncio.wait_for(event.wait(), timeout=wait_secs)
        except asyncio.TimeoutError:
            pass
        finally:
            with self._lock:
                try:
                    record._waiters.remove(waiter)
                except ValueError:
                    pass

        with self._lock:
            newly_expired = self._expire_record_locked(record, self._clock())
            broadcast = record.to_ws_resolved() if newly_expired else None
            return record, broadcast

    def handle_decision(
        self,
        *,
        approval_ref: Any,
        decision: Any,
        content_sha256: Any,
        client_ip: str | None = None,
        reason: str | None = None,
    ) -> DecisionOutcome:
        """Process a WebSocket approval_decision enforcing Plan B2 conditional allow and two-phase states."""
        ref_str = approval_ref.strip() if isinstance(approval_ref, str) else ""
        decision_norm = decision.strip().lower() if isinstance(decision, str) else ""
        provided_sha = content_sha256 if isinstance(content_sha256, str) else ""
        clean_reason = reason.strip() if isinstance(reason, str) and reason.strip() else None

        with self._lock:
            record = self._records.get(ref_str) if ref_str else None

            if decision_norm not in {"deny", "allow"}:
                self.audit.write(
                    event="allow_blocked",
                    prev_status=record.status if record else None,
                    status=record.status if record else None,
                    approval_ref=ref_str,
                    source_approval_id=record.source_approval_id if record else None,
                    source=record.source if record else "",
                    agent=record.agent if record else "",
                    dispatch_ref=record.dispatch_ref if record else None,
                    kind=record.kind if record else "",
                    full_content=record.full_content if record else "",
                    content_complete=record.content_complete if record else None,
                    content_sha256=record.content_sha256 if record else provided_sha,
                    decision=decision_norm or "invalid",
                    outcome="allow_disabled",
                    reason=clean_reason,
                    message=ALLOW_DISABLED_MESSAGE,
                    client_ip=client_ip,
                    error_summary=ALLOW_DISABLED_MESSAGE,
                )
                return DecisionOutcome(
                    ok=False,
                    outcome="allow_disabled",
                    message=ALLOW_DISABLED_MESSAGE,
                )

            if decision_norm == "allow" and not self.allow_enabled:
                self.audit.write(
                    event="allow_blocked",
                    prev_status=record.status if record else None,
                    status=record.status if record else None,
                    approval_ref=ref_str,
                    source_approval_id=record.source_approval_id if record else None,
                    source=record.source if record else "",
                    agent=record.agent if record else "",
                    dispatch_ref=record.dispatch_ref if record else None,
                    kind=record.kind if record else "",
                    full_content=record.full_content if record else "",
                    content_complete=record.content_complete if record else None,
                    content_sha256=record.content_sha256 if record else provided_sha,
                    decision="allow",
                    outcome="allow_disabled",
                    reason=clean_reason,
                    message=ALLOW_DISABLED_MESSAGE,
                    client_ip=client_ip,
                    error_summary=ALLOW_DISABLED_MESSAGE,
                )
                return DecisionOutcome(
                    ok=False,
                    outcome="allow_disabled",
                    message=ALLOW_DISABLED_MESSAGE,
                )

            if record is None:
                self.audit.write(
                    event="unknown_ref",
                    prev_status=None,
                    status=None,
                    approval_ref=ref_str,
                    source_approval_id=None,
                    source="",
                    agent="",
                    dispatch_ref=None,
                    kind="",
                    full_content="",
                    content_complete=None,
                    content_sha256=provided_sha,
                    decision=decision_norm,
                    outcome="unknown_ref",
                    reason=clean_reason,
                    message=UNKNOWN_REF_MESSAGE,
                    client_ip=client_ip,
                    error_summary=UNKNOWN_REF_MESSAGE,
                )
                return DecisionOutcome(
                    ok=False,
                    outcome="unknown_ref",
                    message=UNKNOWN_REF_MESSAGE,
                )

            newly_expired = self._expire_record_locked(record, self._clock())
            expired_broadcast = record.to_ws_resolved() if newly_expired else None

            if record.status == "expired":
                self.audit.write(
                    event="expired",
                    prev_status="expired",
                    status="expired",
                    approval_ref=record.approval_ref,
                    source_approval_id=record.source_approval_id,
                    source=record.source,
                    agent=record.agent,
                    dispatch_ref=record.dispatch_ref,
                    kind=record.kind,
                    full_content=record.full_content,
                    content_complete=record.content_complete,
                    content_sha256=record.content_sha256,
                    decision=decision_norm,
                    outcome="expired",
                    reason=clean_reason,
                    message=EXPIRED_MESSAGE,
                    client_ip=client_ip,
                    error_summary="Rejected decision for expired approval request",
                )
                return DecisionOutcome(
                    ok=False,
                    outcome="expired",
                    message=EXPIRED_MESSAGE,
                    broadcast_resolved=expired_broadcast,
                )

            if record.status != "pending":
                self.audit.write(
                    event="already_resolved",
                    prev_status=record.status,
                    status=record.status,
                    approval_ref=record.approval_ref,
                    source_approval_id=record.source_approval_id,
                    source=record.source,
                    agent=record.agent,
                    dispatch_ref=record.dispatch_ref,
                    kind=record.kind,
                    full_content=record.full_content,
                    content_complete=record.content_complete,
                    content_sha256=record.content_sha256,
                    decision=decision_norm,
                    outcome="already_resolved",
                    reason=clean_reason,
                    message=ALREADY_RESOLVED_MESSAGE,
                    client_ip=client_ip,
                    error_summary=f"Duplicate decision rejected; already {record.status}",
                )
                return DecisionOutcome(
                    ok=False,
                    outcome="already_resolved",
                    message=ALREADY_RESOLVED_MESSAGE,
                    broadcast_resolved=expired_broadcast,
                )

            if decision_norm == "allow" and (
                "allow" not in record.allowed_actions
                or not record.content_complete
                or record.kind not in ALLOW_ELIGIBLE_KINDS
            ):
                self.audit.write(
                    event="allow_blocked",
                    prev_status=record.status,
                    status=record.status,
                    approval_ref=record.approval_ref,
                    source_approval_id=record.source_approval_id,
                    source=record.source,
                    agent=record.agent,
                    dispatch_ref=record.dispatch_ref,
                    kind=record.kind,
                    full_content=record.full_content,
                    content_complete=record.content_complete,
                    content_sha256=record.content_sha256,
                    decision="allow",
                    outcome="allow_disabled",
                    reason=clean_reason or record.completeness_reason,
                    message=ALLOW_BLOCKED_MESSAGE,
                    client_ip=client_ip,
                    error_summary=ALLOW_BLOCKED_MESSAGE,
                )
                return DecisionOutcome(
                    ok=False,
                    outcome="allow_disabled",
                    message=ALLOW_BLOCKED_MESSAGE,
                )

            if not (
                isinstance(content_sha256, str)
                and bool(SHA256_HEX_RE.match(provided_sha))
                and hmac.compare_digest(provided_sha, record.content_sha256)
            ):
                self.audit.write(
                    event="invalid_hash",
                    prev_status="pending",
                    status="pending",
                    approval_ref=record.approval_ref,
                    source_approval_id=record.source_approval_id,
                    source=record.source,
                    agent=record.agent,
                    dispatch_ref=record.dispatch_ref,
                    kind=record.kind,
                    full_content=record.full_content,
                    content_complete=record.content_complete,
                    content_sha256=record.content_sha256,
                    decision=decision_norm,
                    outcome="invalid_hash",
                    reason=clean_reason,
                    message=INVALID_HASH_MESSAGE,
                    client_ip=client_ip,
                    error_summary=INVALID_HASH_MESSAGE,
                )
                return DecisionOutcome(
                    ok=False,
                    outcome="invalid_hash",
                    message=INVALID_HASH_MESSAGE,
                )

            # Two-phase honest execution: enter intermediate allow_requested or deny_requested
            prev_status = record.status
            now_mono = self._clock()
            now_wall = self._wall_clock()
            requested_at = format_utc_iso(now_wall)
            grace_mono = now_mono + self.deny_execution_grace_seconds
            if grace_mono > record.expires_monotonic:
                record.expires_monotonic = grace_mono
                record.expires_at = format_utc_iso(now_wall + self.deny_execution_grace_seconds)

            if decision_norm == "allow":
                next_state = "allow_requested"
                result_message = ALLOW_REQUESTED_MESSAGE
            else:
                next_state = "deny_requested"
                result_message = DENY_REQUESTED_MESSAGE

            record.status = next_state
            record.decision = decision_norm
            record.outcome = next_state
            record.resolved_at = None
            record.reason = clean_reason
            record.message = result_message
            record.notify_waiters()

            self.audit.write(
                event=next_state,
                prev_status=prev_status,
                status=next_state,
                approval_ref=record.approval_ref,
                source_approval_id=record.source_approval_id,
                source=record.source,
                agent=record.agent,
                dispatch_ref=record.dispatch_ref,
                kind=record.kind,
                full_content=record.full_content,
                content_complete=record.content_complete,
                content_sha256=record.content_sha256,
                decision=decision_norm,
                outcome=next_state,
                reason=clean_reason,
                message=result_message,
                client_ip=client_ip,
                error_summary=None,
                timestamp=requested_at,
            )
            return DecisionOutcome(
                ok=True,
                outcome=next_state,
                message=result_message,
                broadcast_resolved=None,
            )

    def resolve_external(
        self,
        *,
        approval_ref: str,
        outcome: str,
        message: str | None = None,
    ) -> tuple[ApprovalRecord | None, dict[str, Any] | None, bool]:
        """Record coordinator-reported terminal outcome with CAS state guard.

        Security invariant: outcome == 'allowed' is ONLY permitted from 'allow_requested'.
        Returns (record, optional_ws_resolved_broadcast, idempotent).
        Raises ApprovalConflictError when already in a different terminal state or invalid transition.
        """
        if not isinstance(outcome, str) or outcome.strip() not in VALID_RESOLVED_OUTCOMES:
            raise ValueError(
                "outcome must be one of: allowed, denied, already_resolved, delivery_failed, expired"
            )
        clean_outcome = outcome.strip()
        if message is not None and not isinstance(message, str):
            raise ValueError("message must be a string or null")

        default_messages = {
            "allowed": ALLOWED_MESSAGE,
            "denied": DENIED_MESSAGE,
            "already_resolved": "Approval request already resolved on PC",
            "delivery_failed": "Failed to deliver decision; handle on PC",
            "expired": EXPIRED_MESSAGE,
        }
        clean_message = (
            message.strip()
            if isinstance(message, str) and message.strip()
            else default_messages[clean_outcome]
        )

        with self._lock:
            record = self._records.get(approval_ref)
            if record is None:
                return None, None, False

            if record.status not in ACTIVE_STATUSES:
                if record.outcome == clean_outcome:
                    return record, None, True
                raise ApprovalConflictError(
                    f"Approval already resolved with outcome '{record.outcome}'; "
                    f"cannot transition to '{clean_outcome}'"
                )

            if clean_outcome == "allowed" and record.status != "allow_requested":
                self.audit.write(
                    event="allow_blocked",
                    prev_status=record.status,
                    status=record.status,
                    approval_ref=record.approval_ref,
                    source_approval_id=record.source_approval_id,
                    source=record.source,
                    agent=record.agent,
                    dispatch_ref=record.dispatch_ref,
                    kind=record.kind,
                    full_content=record.full_content,
                    content_complete=record.content_complete,
                    content_sha256=record.content_sha256,
                    decision=record.decision,
                    outcome="conflict",
                    reason=record.reason,
                    message="Rejected /resolved(allowed) without prior allow_requested state",
                    client_ip=None,
                    error_summary=(
                        f"Outcome 'allowed' requires 'allow_requested' state; current status is '{record.status}'"
                    ),
                )
                raise ApprovalConflictError(
                    f"Outcome 'allowed' is only allowed from 'allow_requested'; current status is '{record.status}'"
                )

            prev_status = record.status
            resolved_at = format_utc_iso(self._wall_clock())
            record.status = clean_outcome
            record.outcome = clean_outcome
            if clean_outcome == "denied" and record.decision is None:
                record.decision = "deny"
            elif clean_outcome == "allowed" and record.decision is None:
                record.decision = "allow"
            record.resolved_at = resolved_at
            record.message = clean_message
            record.notify_waiters()

            if clean_outcome == "delivery_failed":
                if prev_status == "allow_requested":
                    audit_event = "allow_failed"
                elif prev_status == "deny_requested":
                    audit_event = "deny_failed"
                else:
                    audit_event = "delivery_failed"
            else:
                audit_event = clean_outcome

            self.audit.write(
                event=audit_event,
                prev_status=prev_status,
                status=clean_outcome,
                approval_ref=record.approval_ref,
                source_approval_id=record.source_approval_id,
                source=record.source,
                agent=record.agent,
                dispatch_ref=record.dispatch_ref,
                kind=record.kind,
                full_content=record.full_content,
                content_complete=record.content_complete,
                content_sha256=record.content_sha256,
                decision=record.decision,
                outcome=clean_outcome,
                reason=record.reason,
                message=clean_message,
                client_ip=None,
                error_summary=clean_message if clean_outcome in {"delivery_failed", "expired"} else None,
                timestamp=resolved_at,
            )
            return record, record.to_ws_resolved(), False
