"""Phase A (Deny-Only) AI approval relay store, canonical SHA-256, and append-only audit logger."""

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
MAX_WAIT_TIMEOUT_SECONDS = 60.0

VALID_APPROVAL_KINDS = frozenset({"command", "file_edit", "other"})
VALID_RESOLVED_OUTCOMES = frozenset({"denied", "already_resolved", "delivery_failed"})
ALLOWED_ACTIONS_PHASE_A = ("deny",)
SHA256_HEX_RE = re.compile(r"^[0-9a-f]{64}$")

ALLOW_DISABLED_MESSAGE = "Allow is disabled in Phase A; approve on PC"
EXPIRED_MESSAGE = "Approval request expired; handle on PC"
ALREADY_RESOLVED_MESSAGE = "Approval request already resolved"
INVALID_HASH_MESSAGE = "content_sha256 verification failed"
UNKNOWN_REF_MESSAGE = "Unknown approval_ref"
DENIED_MESSAGE = "Deny decision recorded and forwarded"

DEFAULT_AUDIT_LOG_PATH = Path(__file__).resolve().parent / "audit" / "approvals.jsonl"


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
    """Compute Protocol v0.8 Section 13.3 canonical length-prefixed UTF-8 SHA-256 digest."""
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
        timestamp: str | None = None,
    ) -> dict[str, Any]:
        entry: dict[str, Any] = {
            "timestamp": timestamp or format_utc_iso(self._wall_clock()),
            "approval_ref": approval_ref,
            "source": source,
            "agent": agent,
            "dispatch_ref": dispatch_ref,
            "kind": kind,
            "full_content": full_content,
            "content_sha256": content_sha256,
            "decision": decision,
            "outcome": outcome,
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
    status: str = "pending"
    decision: str | None = None
    outcome: str | None = None
    resolved_at: str | None = None
    message: str | None = None
    _waiters: list[tuple[asyncio.AbstractEventLoop, asyncio.Event]] = field(
        default_factory=list, repr=False
    )

    def to_ws_request(self, *, server_now: str) -> dict[str, Any]:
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
            "allowed_actions": list(ALLOWED_ACTIONS_PHASE_A),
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
            "content_sha256": self.content_sha256,
            "created_at": self.created_at,
            "expires_at": self.expires_at,
            "resolved_at": self.resolved_at,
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


class ApprovalStore:
    """In-memory Phase A (deny-only) one-shot approval state machine with monotonic TTL and audit log."""

    def __init__(
        self,
        *,
        audit_logger: ApprovalAuditLogger | None = None,
        audit_log_path: Path | str = DEFAULT_AUDIT_LOG_PATH,
        default_ttl_seconds: float = DEFAULT_TTL_SECONDS,
        min_ttl_seconds: float = MIN_TTL_SECONDS,
        max_ttl_seconds: float = MAX_TTL_SECONDS,
        auto_deny_on_timeout: bool = False,
        clock: Callable[[], float] = time.monotonic,
        wall_clock: Callable[[], float] = time.time,
        redacted_secrets: Callable[[], tuple[str, ...]] | None = None,
    ) -> None:
        self.min_ttl_seconds = float(min_ttl_seconds)
        self.max_ttl_seconds = float(max_ttl_seconds)
        self.default_ttl_seconds = float(default_ttl_seconds)
        self.auto_deny_on_timeout = bool(auto_deny_on_timeout)
        self._clock = clock
        self._wall_clock = wall_clock
        self.audit = audit_logger or ApprovalAuditLogger(
            audit_log_path,
            wall_clock=wall_clock,
            redacted_secrets=redacted_secrets,
        )
        self._records: dict[str, ApprovalRecord] = {}
        self._lock = threading.Lock()

    def _generate_approval_ref(self) -> str:
        for _ in range(16):
            candidate = secrets.token_hex(16)
            if candidate not in self._records:
                return candidate
        return secrets.token_hex(16)

    def _expire_record_locked(self, record: ApprovalRecord, now_mono: float) -> bool:
        if record.status != "pending":
            return False
        if now_mono < record.expires_monotonic:
            return False

        resolved_at = format_utc_iso(self._wall_clock())
        record.status = "expired"
        record.decision = None
        record.outcome = "expired"
        record.resolved_at = resolved_at
        record.message = EXPIRED_MESSAGE
        record.notify_waiters()

        self.audit.write(
            approval_ref=record.approval_ref,
            source=record.source,
            agent=record.agent,
            dispatch_ref=record.dispatch_ref,
            kind=record.kind,
            full_content=record.full_content,
            content_sha256=record.content_sha256,
            decision=None,
            outcome="expired",
            client_ip=None,
            error_summary=EXPIRED_MESSAGE,
            timestamp=resolved_at,
        )
        return True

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
        dispatch_ref: str | None = None,
        ttl_seconds: float | None = None,
    ) -> tuple[ApprovalRecord, dict[str, Any]]:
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
        if dispatch_ref is not None and not isinstance(dispatch_ref, str):
            raise ValueError("dispatch_ref must be a string or null")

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
        clean_dispatch_ref = dispatch_ref.strip() if isinstance(dispatch_ref, str) and dispatch_ref.strip() else None

        digest = compute_content_sha256(
            clean_source,
            clean_agent,
            clean_session,
            clean_kind,
            clean_title,
            full_content,
        )

        with self._lock:
            approval_ref = self._generate_approval_ref()
            now_mono = self._clock()
            now_wall = self._wall_clock()
            created_at = format_utc_iso(now_wall)
            expires_at = format_utc_iso(now_wall + resolved_ttl)
            record = ApprovalRecord(
                approval_ref=approval_ref,
                source=clean_source,
                agent=clean_agent,
                session_label=clean_session,
                dispatch_ref=clean_dispatch_ref,
                kind=clean_kind,
                title=clean_title,
                full_content=full_content,
                content_complete=content_complete,
                content_sha256=digest,
                created_at=created_at,
                expires_at=expires_at,
                created_monotonic=now_mono,
                expires_monotonic=now_mono + resolved_ttl,
            )
            self._records[approval_ref] = record

            self.audit.write(
                approval_ref=approval_ref,
                source=clean_source,
                agent=clean_agent,
                dispatch_ref=clean_dispatch_ref,
                kind=clean_kind,
                full_content=full_content,
                content_sha256=digest,
                decision=None,
                outcome="pending",
                client_ip=None,
                error_summary=None,
                timestamp=created_at,
            )
            ws_payload = record.to_ws_request(server_now=created_at)
        return record, ws_payload

    def list_pending_ws_requests(self) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
        """Return (pending approval_request payloads, any newly expired approval_resolved payloads)."""
        pending_payloads: list[dict[str, Any]] = []
        expired_broadcasts: list[dict[str, Any]] = []
        with self._lock:
            now_mono = self._clock()
            now_iso = format_utc_iso(self._wall_clock())
            for record in self._records.values():
                if self._expire_record_locked(record, now_mono):
                    expired_broadcasts.append(record.to_ws_resolved())
                elif record.status == "pending":
                    pending_payloads.append(record.to_ws_request(server_now=now_iso))
        return pending_payloads, expired_broadcasts

    def expire_due(self) -> list[dict[str, Any]]:
        """Expire all overdue pending requests, log audit entries, wake waiters, and return broadcast payloads."""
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
        """Long-poll until request leaves pending state, expires, or timeout elapses."""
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
        """Process a WebSocket approval_decision strictly enforcing Phase A deny-only and one-shot invariants."""
        ref_str = approval_ref.strip() if isinstance(approval_ref, str) else ""
        decision_norm = decision.strip().lower() if isinstance(decision, str) else ""
        provided_sha = content_sha256 if isinstance(content_sha256, str) else ""

        with self._lock:
            record = self._records.get(ref_str) if ref_str else None

            # Phase A hard rule: any decision other than "deny" (including "allow") is ALWAYS rejected
            # and NEVER alters request state.
            if decision_norm != "deny":
                self.audit.write(
                    approval_ref=ref_str,
                    source=record.source if record else "",
                    agent=record.agent if record else "",
                    dispatch_ref=record.dispatch_ref if record else None,
                    kind=record.kind if record else "",
                    full_content=record.full_content if record else "",
                    content_sha256=record.content_sha256 if record else provided_sha,
                    decision=decision_norm or "invalid",
                    outcome="allow_disabled",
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
                    approval_ref=ref_str,
                    source="",
                    agent="",
                    dispatch_ref=None,
                    kind="",
                    full_content="",
                    content_sha256=provided_sha,
                    decision="deny",
                    outcome="unknown_ref",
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
                    approval_ref=record.approval_ref,
                    source=record.source,
                    agent=record.agent,
                    dispatch_ref=record.dispatch_ref,
                    kind=record.kind,
                    full_content=record.full_content,
                    content_sha256=record.content_sha256,
                    decision="deny",
                    outcome="expired",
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
                    approval_ref=record.approval_ref,
                    source=record.source,
                    agent=record.agent,
                    dispatch_ref=record.dispatch_ref,
                    kind=record.kind,
                    full_content=record.full_content,
                    content_sha256=record.content_sha256,
                    decision="deny",
                    outcome="already_resolved",
                    client_ip=client_ip,
                    error_summary=f"Duplicate decision rejected; already {record.status}",
                )
                return DecisionOutcome(
                    ok=False,
                    outcome="already_resolved",
                    message=ALREADY_RESOLVED_MESSAGE,
                )

            if not (
                isinstance(content_sha256, str)
                and bool(SHA256_HEX_RE.match(provided_sha))
                and hmac.compare_digest(provided_sha, record.content_sha256)
            ):
                self.audit.write(
                    approval_ref=record.approval_ref,
                    source=record.source,
                    agent=record.agent,
                    dispatch_ref=record.dispatch_ref,
                    kind=record.kind,
                    full_content=record.full_content,
                    content_sha256=record.content_sha256,
                    decision="deny",
                    outcome="invalid_hash",
                    client_ip=client_ip,
                    error_summary=INVALID_HASH_MESSAGE,
                )
                return DecisionOutcome(
                    ok=False,
                    outcome="invalid_hash",
                    message=INVALID_HASH_MESSAGE,
                )

            resolved_at = format_utc_iso(self._wall_clock())
            record.status = "denied"
            record.decision = "deny"
            record.outcome = "denied"
            record.resolved_at = resolved_at
            clean_reason = reason.strip() if isinstance(reason, str) and reason.strip() else None
            record.message = clean_reason or DENIED_MESSAGE
            record.notify_waiters()

            self.audit.write(
                approval_ref=record.approval_ref,
                source=record.source,
                agent=record.agent,
                dispatch_ref=record.dispatch_ref,
                kind=record.kind,
                full_content=record.full_content,
                content_sha256=record.content_sha256,
                decision="deny",
                outcome="denied",
                client_ip=client_ip,
                error_summary=None,
                timestamp=resolved_at,
            )
            return DecisionOutcome(
                ok=True,
                outcome="denied",
                message=DENIED_MESSAGE,
                broadcast_resolved=record.to_ws_resolved(),
            )

    def resolve_external(
        self,
        *,
        approval_ref: str,
        outcome: str,
        message: str | None = None,
    ) -> tuple[ApprovalRecord | None, dict[str, Any] | None]:
        """Record coordinator-reported resolution (denied / already_resolved / delivery_failed)."""
        if not isinstance(outcome, str) or outcome.strip() not in VALID_RESOLVED_OUTCOMES:
            raise ValueError("outcome must be one of: denied, already_resolved, delivery_failed")
        clean_outcome = outcome.strip()
        if message is not None and not isinstance(message, str):
            raise ValueError("message must be a string or null")

        default_messages = {
            "denied": "Approval request denied",
            "already_resolved": "Approval request already resolved on PC",
            "delivery_failed": "Failed to deliver decision; handle on PC",
        }
        clean_message = (
            message.strip() if isinstance(message, str) and message.strip() else default_messages[clean_outcome]
        )

        with self._lock:
            record = self._records.get(approval_ref)
            if record is None:
                return None, None

            resolved_at = format_utc_iso(self._wall_clock())
            record.status = clean_outcome
            record.outcome = clean_outcome
            if clean_outcome == "denied" and record.decision is None:
                record.decision = "deny"
            record.resolved_at = resolved_at
            record.message = clean_message
            record.notify_waiters()

            self.audit.write(
                approval_ref=record.approval_ref,
                source=record.source,
                agent=record.agent,
                dispatch_ref=record.dispatch_ref,
                kind=record.kind,
                full_content=record.full_content,
                content_sha256=record.content_sha256,
                decision=record.decision,
                outcome=clean_outcome,
                client_ip=None,
                error_summary=clean_message if clean_outcome == "delivery_failed" else None,
                timestamp=resolved_at,
            )
            return record, record.to_ws_resolved()
