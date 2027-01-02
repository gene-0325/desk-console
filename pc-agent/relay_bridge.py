"""Local Phase A (Deny-Only) Orca approval relay bridge CLI.

Strictly local-only helper for Option A approval forwarding:
- Uses only Python standard library + PyYAML (already installed in pc-agent/.venv).
- Never calls `orca orchestration deny` and never forges `--from`.
- Never outputs `relay_token` or `server.token` to stdout, stderr, logs, or state files.
- Enforces loopback-only HTTP endpoints when talking to local pc-agent.
"""

from __future__ import annotations

import argparse
import ipaddress
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable

import yaml

from approvals import evaluate_content_completeness
from orca_watcher import (
    KNOWN_AGENTS,
    VALID_KINDS,
    build_approval_entry,
    extract_approval_state,
    extract_dispatch_id,
    extract_inbox_items,
    extract_outcome_by,
    extract_task_title_from_body,
    infer_agent_from_approval_id,
    infer_approval_kind,
    item_sort_key,
    parse_payload,
    sanitize_session_label,
)

BASE_DIR = Path(__file__).resolve().parent
DEFAULT_CONFIG_PATH = BASE_DIR / "config.yaml"
DEFAULT_STATE_FILE_PATH = BASE_DIR / "audit" / "relay_bridge_state.json"

TERMINAL_STATUSES = frozenset({"allowed", "denied", "already_resolved", "delivery_failed", "expired"})
VALID_OUTCOMES = ("allowed", "denied", "already_resolved", "delivery_failed", "expired")

STATE_RETENTION_SECONDS = 24 * 60 * 60
DEFAULT_DENY_REASON = "Denied from desk-console"
DEFAULT_ALLOW_REASON = "Allowed from desk-console"
WAIT_FALLBACK_MESSAGE = "轉交等待異常或逾時，請直接於電腦端處理"


def _utc_now_iso(epoch_seconds: float | None = None) -> str:
    ts = time.time() if epoch_seconds is None else epoch_seconds
    return datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _redact_secrets(text: str, secrets_to_hide: tuple[str, ...]) -> str:
    result = text
    for secret in secrets_to_hide:
        if secret and secret in result:
            result = result.replace(secret, "[REDACTED]")
    return result


def _sanitize_obj(obj: Any, secrets_to_hide: tuple[str, ...]) -> Any:
    if isinstance(obj, str):
        return _redact_secrets(obj, secrets_to_hide)
    if isinstance(obj, list):
        return [_sanitize_obj(item, secrets_to_hide) for item in obj]
    if isinstance(obj, dict):
        return {str(k): _sanitize_obj(v, secrets_to_hide) for k, v in obj.items()}
    return obj


def _parse_bool_flag(raw: Any, *, default: bool = True) -> bool:
    if isinstance(raw, bool):
        return raw
    if raw is None:
        return default
    text = str(raw).strip().lower()
    if text in {"1", "true", "yes", "y"}:
        return True
    if text in {"0", "false", "no", "n"}:
        return False
    raise ValueError(f"Invalid boolean value: {raw!r} (expected true or false)")


def validate_loopback_base_url(base_url: str) -> str:
    """Validate that base_url strictly points to a loopback HTTP(S) host."""
    cleaned = base_url.strip().rstrip("/")
    parsed = urllib.parse.urlparse(cleaned)
    if parsed.scheme not in {"http", "https"}:
        raise ValueError(f"Unsupported URL scheme: {parsed.scheme!r} (expected http)")
    host = (parsed.hostname or "").strip().lower()
    if not host:
        raise ValueError("base_url must include a loopback host")
    if host != "localhost":
        try:
            addr = ipaddress.ip_address(host)
        except ValueError as exc:
            raise ValueError(f"Non-loopback host is forbidden: {host!r}") from exc
        if not addr.is_loopback:
            raise ValueError(f"Non-loopback host is forbidden: {host!r}")
    return cleaned


def load_bridge_config(config_path: Path | str) -> dict[str, Any]:
    """Read relay_token, server.port, ttl_seconds, and secret list from pc-agent config.yaml."""
    path = Path(config_path)
    if not path.is_file():
        raise FileNotFoundError(f"Config file not found: {path}")
    raw = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
    if not isinstance(raw, dict):
        raise ValueError("Config file must contain a YAML mapping")

    server_cfg = raw.get("server") if isinstance(raw.get("server"), dict) else {}
    approvals_cfg = raw.get("approvals") if isinstance(raw.get("approvals"), dict) else {}

    port_raw = server_cfg.get("port", raw.get("port", 8765))
    try:
        port = int(port_raw)
    except (TypeError, ValueError):
        port = 8765

    server_token = str(server_cfg.get("token") or raw.get("token") or "").strip()
    relay_token = str(approvals_cfg.get("relay_token") or "").strip()
    if not relay_token:
        raise ValueError("approvals.relay_token is missing from config.yaml")

    ttl_raw = approvals_cfg.get("ttl_seconds", 60)
    try:
        ttl_seconds = int(ttl_raw)
    except (TypeError, ValueError):
        ttl_seconds = 60

    secrets_tuple = tuple(s for s in (relay_token, server_token) if s)
    return {
        "port": port,
        "relay_token": relay_token,
        "ttl_seconds": ttl_seconds,
        "secrets": secrets_tuple,
    }


def _resolve_base_url(cfg: dict[str, Any], base_url_arg: str | None) -> str:
    if base_url_arg and base_url_arg.strip():
        return validate_loopback_base_url(base_url_arg)
    return validate_loopback_base_url(f"http://127.0.0.1:{cfg['port']}")


def _prune_old_terminal_entries(entries: dict[str, dict[str, Any]], now_epoch: float) -> dict[str, dict[str, Any]]:
    kept: dict[str, dict[str, Any]] = {}
    for key, entry in entries.items():
        if not isinstance(entry, dict):
            continue
        status = str(entry.get("status") or "")
        updated_epoch = entry.get("updated_epoch")
        if status in TERMINAL_STATUSES and isinstance(updated_epoch, (int, float)):
            if (now_epoch - float(updated_epoch)) > STATE_RETENTION_SECONDS:
                continue
        kept[str(key)] = dict(entry)
    return kept


def load_state(state_file: Path | str, *, now_epoch: float | None = None) -> dict[str, Any]:
    path = Path(state_file)
    now = time.time() if now_epoch is None else now_epoch
    if not path.is_file():
        return {"version": 1, "entries": {}}
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {"version": 1, "entries": {}}
    if not isinstance(raw, dict):
        return {"version": 1, "entries": {}}
    raw_entries = raw.get("entries")
    if not isinstance(raw_entries, dict):
        return {"version": 1, "entries": {}}
    return {
        "version": 1,
        "entries": _prune_old_terminal_entries(raw_entries, now),
    }


def save_state(
    state_file: Path | str,
    state: dict[str, Any],
    *,
    secrets_to_hide: tuple[str, ...] = (),
    now_epoch: float | None = None,
) -> None:
    """Atomically write state JSON (tmp + os.replace), pruning >24h terminal records and redacting secrets."""
    path = Path(state_file)
    path.parent.mkdir(parents=True, exist_ok=True)
    now = time.time() if now_epoch is None else now_epoch
    raw_entries = state.get("entries") if isinstance(state.get("entries"), dict) else {}
    cleaned_state = {
        "version": 1,
        "entries": _prune_old_terminal_entries(raw_entries, now),
    }
    safe_state = _sanitize_obj(cleaned_state, secrets_to_hide)
    encoded = json.dumps(safe_state, ensure_ascii=False, indent=2) + "\n"

    fd, tmp_name = tempfile.mkstemp(dir=path.parent, prefix=".relay_bridge_state.", suffix=".tmp")
    try:
        with open(fd, "w", encoding="utf-8", closefd=True) as handle:
            handle.write(encoded)
            handle.flush()
            try:
                os.fsync(handle.fileno())
            except OSError:
                pass
        os.replace(tmp_name, path)
    finally:
        Path(tmp_name).unlink(missing_ok=True)


def _find_entry_by_ref(state: dict[str, Any], approval_ref: str) -> tuple[str | None, dict[str, Any] | None]:
    entries = state.get("entries", {})
    for approval_id, entry in entries.items():
        if isinstance(entry, dict) and entry.get("approval_ref") == approval_ref:
            return approval_id, entry
    return None, None


def _update_state_entry(
    state_file: Path | str,
    *,
    approval_id: str | None,
    approval_ref: str | None,
    status: str,
    outcome: str | None = None,
    secrets_to_hide: tuple[str, ...] = (),
    now_epoch: float | None = None,
) -> None:
    now = time.time() if now_epoch is None else now_epoch
    state = load_state(state_file, now_epoch=now)
    entries = state["entries"]
    target_key: str | None = None
    if approval_id and approval_id in entries:
        target_key = approval_id
    elif approval_ref:
        found_id, _ = _find_entry_by_ref(state, approval_ref)
        target_key = found_id

    if target_key is None:
        return

    entry = dict(entries[target_key])
    # Do not overwrite an already-terminal entry with a non-terminal status.
    if entry.get("status") in TERMINAL_STATUSES and status not in TERMINAL_STATUSES:
        return
    entry["status"] = status
    if outcome is not None:
        entry["outcome"] = outcome
    entry["updated_at"] = _utc_now_iso(now)
    entry["updated_epoch"] = now
    entries[target_key] = entry
    save_state(state_file, state, secrets_to_hide=secrets_to_hide, now_epoch=now)


class HttpResult:
    def __init__(self, status_code: int, body: Any, raw_text: str = "") -> None:
        self.status_code = status_code
        self.body = body
        self.raw_text = raw_text


def _http_json_request(
    method: str,
    url: str,
    *,
    relay_token: str,
    payload: dict[str, Any] | None = None,
    timeout: float = 15.0,
) -> HttpResult:
    headers = {
        "X-Relay-Token": relay_token,
        "Accept": "application/json",
    }
    data: bytes | None = None
    if payload is not None:
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        headers["Content-Type"] = "application/json"

    req = urllib.request.Request(url, data=data, headers=headers, method=method.upper())
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read().decode("utf-8", errors="replace")
            try:
                parsed = json.loads(raw) if raw.strip() else {}
            except ValueError:
                parsed = {}
            return HttpResult(int(resp.status), parsed, raw)
    except urllib.error.HTTPError as exc:
        raw = ""
        try:
            raw = exc.read().decode("utf-8", errors="replace")
        except Exception:
            pass
        try:
            parsed = json.loads(raw) if raw.strip() else {}
        except ValueError:
            parsed = {"detail": raw.strip() or str(exc.reason)}
        return HttpResult(int(exc.code), parsed, raw)


def fetch_inbox_approval(
    *,
    approval_id: str,
    dispatch_hint: str | None = None,
    inbox_limit: int = 50,
    runner: Callable[..., subprocess.CompletedProcess[str]] = subprocess.run,
    which_fn: Callable[[str], str | None] = shutil.which,
) -> dict[str, Any]:
    """Query `orca orchestration inbox --full --json --limit <N>` and locate matching approvalId."""
    orca_bin = which_fn("orca") or "orca"
    completed = runner(
        [orca_bin, "orchestration", "inbox", "--full", "--json", "--limit", str(int(inbox_limit))],
        shell=False,
        capture_output=True,
        text=True,
        encoding="utf-8",
        timeout=15,
    )
    if completed.returncode != 0:
        err = (completed.stderr or completed.stdout or "").strip() or f"exit code {completed.returncode}"
        raise RuntimeError(f"orca orchestration inbox failed: {err}")

    try:
        parsed = json.loads(completed.stdout or "")
    except ValueError as exc:
        raise RuntimeError(f"Failed to parse orca inbox JSON: {exc}") from exc

    items = extract_inbox_items(parsed)
    matches: list[tuple[int, dict[str, Any], dict[str, Any], dict[str, Any]]] = []
    for idx, item in enumerate(items):
        payload = parse_payload(item.get("payload"))
        approval = payload.get("approval") if isinstance(payload.get("approval"), dict) else {}
        item_approval_id = approval.get("approvalId") or approval.get("approval_id")
        if item_approval_id == approval_id:
            matches.append((idx, item, payload, approval))

    if not matches:
        raise LookupError(f"approvalId not found in Orca inbox: {approval_id}")

    if dispatch_hint:
        dispatch_matches = [
            entry
            for entry in matches
            if extract_dispatch_id(entry[1], entry[2], entry[3]) == dispatch_hint
        ]
        if dispatch_matches:
            matches = dispatch_matches

    # Order oldest -> newest by sequence (preferred) or timestamp
    matches_sorted = sorted(matches, key=lambda entry: item_sort_key(entry[1], entry[0]))

    # Check latest status first: if any matching record (especially newest) is already answered, skip forwarding
    answered_entries = [
        entry
        for entry in matches_sorted
        if extract_approval_state(entry[1], entry[2], entry[3]) == "answered"
    ]
    if answered_entries:
        _, latest, payload, approval = answered_entries[-1]
        is_answered = True
        outcome_by = extract_outcome_by(latest, payload, approval)
    else:
        open_entries = [
            entry
            for entry in matches_sorted
            if extract_approval_state(entry[1], entry[2], entry[3]) == "open"
        ]
        _, latest, payload, approval = open_entries[-1] if open_entries else matches_sorted[-1]
        is_answered = False
        outcome_by = ""

    return build_approval_entry(
        approval_id=approval_id,
        item=latest,
        payload=payload,
        approval=approval,
        is_answered=is_answered,
        outcome_by=outcome_by,
        dispatch_hint=dispatch_hint,
    )


def cmd_forward(
    args: argparse.Namespace,
    *,
    http_request: Callable[..., HttpResult] = _http_json_request,
    inbox_runner: Callable[..., subprocess.CompletedProcess[str]] = subprocess.run,
    which_fn: Callable[[str], str | None] = shutil.which,
    now_fn: Callable[[], float] = time.time,
) -> tuple[int, dict[str, Any]]:
    cfg = load_bridge_config(args.config)
    secrets_tuple: tuple[str, ...] = cfg["secrets"]
    base_url = _resolve_base_url(cfg, args.base_url)

    file_data: dict[str, Any] = {}
    if getattr(args, "payload_file", None):
        payload_path = Path(args.payload_file)
        loaded_payload = json.loads(payload_path.read_text(encoding="utf-8"))
        if not isinstance(loaded_payload, dict):
            raise ValueError("--payload-file must contain a JSON object")
        file_data = loaded_payload

    approval_id = str(
        args.approval_id
        or file_data.get("approval_id")
        or file_data.get("source_approval_id")
        or ""
    ).strip()
    if not approval_id:
        return 1, {"ok": False, "error": "--approval-id is required"}

    # Check persistent deduplication by approval_id before forwarding
    now_epoch = now_fn()
    state = load_state(args.state_file, now_epoch=now_epoch)
    existing = state["entries"].get(approval_id)
    if isinstance(existing, dict) and existing.get("approval_ref"):
        return 0, {
            "ok": True,
            "deduped": True,
            "approval_id": approval_id,
            "approval_ref": existing.get("approval_ref"),
            "dispatch_id": existing.get("dispatch_id") or "",
            "status": existing.get("status") or "forwarded",
        }

    ttl_seconds: int | None = args.ttl
    if ttl_seconds is None and file_data.get("ttl_seconds") is not None:
        ttl_seconds = int(file_data["ttl_seconds"])
    elif ttl_seconds is None and file_data.get("ttl") is not None:
        ttl_seconds = int(file_data["ttl"])
    elif ttl_seconds is None:
        ttl_seconds = cfg["ttl_seconds"]

    if args.from_inbox:
        inbox_item = fetch_inbox_approval(
            approval_id=approval_id,
            dispatch_hint=args.dispatch,
            inbox_limit=args.inbox_limit,
            runner=inbox_runner,
            which_fn=which_fn,
        )
        if inbox_item["already_answered"]:
            return 0, {
                "ok": True,
                "skipped": True,
                "reason": "already_answered",
                "approval_id": approval_id,
                "dispatch_id": inbox_item["dispatch_id"],
            }
        dispatch_id = args.dispatch or inbox_item["dispatch_id"]
        agent = (args.agent or "").strip() or inbox_item["agent"]
        session_label = (
            sanitize_session_label(args.session_label)
            if args.session_label
            else inbox_item["session_label"]
        )
        kind = (args.kind or "").strip() or inbox_item["kind"]
        title = inbox_item["title"]
        detail_opt: str | None = inbox_item.get("detail")
        full_content = inbox_item["full_content"]
        evaluated_complete, _ = evaluate_content_completeness(kind, title, detail_opt, full_content)
        if args.content_complete is not None:
            content_complete = _parse_bool_flag(args.content_complete) and evaluated_complete
        else:
            content_complete = bool(inbox_item["content_complete"]) and evaluated_complete
    else:
        dispatch_id = str(
            args.dispatch
            or file_data.get("dispatch_id")
            or file_data.get("dispatch")
            or file_data.get("dispatch_ref")
            or ""
        ).strip()
        title = str(args.title or file_data.get("title") or "").strip()
        if not dispatch_id:
            return 1, {"ok": False, "error": "--dispatch is required in direct mode"}
        if not title:
            return 1, {"ok": False, "error": "--title is required in direct mode"}

        raw_detail_val = args.detail if args.detail is not None else file_data.get("detail")
        detail_opt = str(raw_detail_val) if raw_detail_val is not None else None
        raw_full = (
            args.full_content
            if args.full_content is not None
            else (
                args.detail
                if args.detail is not None
                else (
                    file_data.get("full_content")
                    if file_data.get("full_content") is not None
                    else file_data.get("detail")
                )
            )
        )
        full_content = str(raw_full) if raw_full is not None else title

        raw_agent = args.agent or file_data.get("agent")
        agent = str(raw_agent).strip() if raw_agent else infer_agent_from_approval_id(approval_id)

        raw_session = args.session_label or file_data.get("session_label")
        session_label = sanitize_session_label(
            str(raw_session) if raw_session is not None else None,
            fallback="orca-worker",
        )

        raw_kind = args.kind or file_data.get("kind")
        kind = infer_approval_kind(
            title,
            detail_opt,
            explicit_kind=str(raw_kind).strip() if raw_kind else None,
            full_content=full_content,
        )

        evaluated_complete, _ = evaluate_content_completeness(kind, title, detail_opt, full_content)
        if args.content_complete is not None:
            content_complete = _parse_bool_flag(args.content_complete) and evaluated_complete
        elif "content_complete" in file_data:
            content_complete = _parse_bool_flag(file_data["content_complete"]) and evaluated_complete
        else:
            content_complete = evaluated_complete

    post_payload: dict[str, Any] = {
        "source": "orca_worker",
        "agent": agent,
        "session_label": session_label,
        "dispatch_ref": dispatch_id,
        "source_approval_id": approval_id,
        "kind": kind if kind in VALID_KINDS else "command",
        "title": title,
        "detail": detail_opt,
        "full_content": full_content,
        "content_complete": content_complete,
        "ttl_seconds": ttl_seconds,
    }

    try:
        resp = http_request(
            "POST",
            f"{base_url}/api/approvals",
            relay_token=cfg["relay_token"],
            payload=post_payload,
            timeout=15.0,
        )
    except Exception as exc:
        return 1, _sanitize_obj(
            {
                "ok": False,
                "error": f"Failed to forward approval: {exc or exc.__class__.__name__}",
                "approval_id": approval_id,
                "dispatch_id": dispatch_id,
            },
            secrets_tuple,
        )
    if resp.status_code != 200 or not isinstance(resp.body, dict) or not resp.body.get("approval_ref"):
        detail = (
            resp.body.get("detail")
            if isinstance(resp.body, dict) and resp.body.get("detail")
            else f"HTTP {resp.status_code}"
        )
        return 1, _sanitize_obj(
            {
                "ok": False,
                "error": f"Failed to forward approval: {detail}",
                "status_code": resp.status_code,
                "approval_id": approval_id,
                "dispatch_id": dispatch_id,
            },
            secrets_tuple,
        )

    approval_ref = str(resp.body["approval_ref"])
    expires_at = resp.body.get("expires_at")
    notified_clients = int(resp.body.get("notified_clients", 0))
    reused_existing = bool(resp.body.get("reused_existing", False))
    server_status = str(resp.body.get("status") or "pending")
    server_outcome = resp.body.get("outcome")
    server_content_complete = bool(resp.body.get("content_complete", content_complete))
    raw_allowed_actions = resp.body.get("allowed_actions")
    allowed_actions = (
        [str(a) for a in raw_allowed_actions]
        if isinstance(raw_allowed_actions, list)
        else ["deny"]
    )
    now_iso = _utc_now_iso(now_epoch)

    local_status = "forwarded" if server_status == "pending" else server_status
    state["entries"][approval_id] = {
        "approval_id": approval_id,
        "approval_ref": approval_ref,
        "dispatch_id": dispatch_id,
        "status": local_status,
        "outcome": server_outcome,
        "created_at": resp.body.get("created_at") or now_iso,
        "expires_at": expires_at,
        "updated_at": now_iso,
        "updated_epoch": now_epoch,
    }
    save_state(args.state_file, state, secrets_to_hide=secrets_tuple, now_epoch=now_epoch)

    return 0, _sanitize_obj(
        {
            "ok": True,
            "deduped": False,
            "reused_existing": reused_existing,
            "status": server_status,
            "approval_id": approval_id,
            "approval_ref": approval_ref,
            "dispatch_id": dispatch_id,
            "content_complete": server_content_complete,
            "allowed_actions": allowed_actions,
            "expires_at": expires_at,
            "notified_clients": notified_clients,
        },
        secrets_tuple,
    )


def _best_effort_fallback_resolve(
    *,
    base_url: str,
    relay_token: str,
    approval_ref: str,
    http_request: Callable[..., HttpResult],
) -> None:
    try:
        http_request(
            "POST",
            f"{base_url}/api/approvals/{urllib.parse.quote(approval_ref, safe='')}/resolved",
            relay_token=relay_token,
            payload={
                "outcome": "delivery_failed",
                "message": WAIT_FALLBACK_MESSAGE,
            },
            timeout=10.0,
        )
    except Exception:
        # Best-effort cleanup; ignore 409 or network failures.
        pass


def cmd_wait(
    args: argparse.Namespace,
    *,
    http_request: Callable[..., HttpResult] = _http_json_request,
    monotonic_fn: Callable[[], float] = time.monotonic,
    now_fn: Callable[[], float] = time.time,
) -> tuple[int, dict[str, Any]]:
    cfg = load_bridge_config(args.config)
    secrets_tuple: tuple[str, ...] = cfg["secrets"]
    base_url = _resolve_base_url(cfg, args.base_url)

    state = load_state(args.state_file, now_epoch=now_fn())
    approval_id: str | None = args.approval_id.strip() if args.approval_id else None
    approval_ref: str | None = args.approval_ref.strip() if args.approval_ref else None
    dispatch_id: str = ""

    if approval_id:
        entry = state["entries"].get(approval_id)
        if not isinstance(entry, dict) or not entry.get("approval_ref"):
            return 2, {
                "ok": False,
                "action": "fallback_pc",
                "error": f"approval_id not found in state file: {approval_id}",
                "approval_ref": None,
                "approval_id": approval_id,
                "dispatch_id": "",
            }
        approval_ref = str(entry["approval_ref"])
        dispatch_id = str(entry.get("dispatch_id") or "")
    elif approval_ref:
        found_id, entry = _find_entry_by_ref(state, approval_ref)
        if found_id and isinstance(entry, dict):
            approval_id = found_id
            dispatch_id = str(entry.get("dispatch_id") or "")
    else:
        return 2, {
            "ok": False,
            "action": "fallback_pc",
            "error": "Either --approval-ref or --approval-id is required",
            "approval_ref": None,
            "approval_id": None,
            "dispatch_id": "",
        }

    poll_timeout = max(0.1, float(args.poll_timeout))
    max_wait = max(0.0, float(args.max_wait))
    deadline = monotonic_fn() + max_wait

    settled = False
    fallback_error = "Timed out waiting for mobile approval decision"

    try:
        while True:
            remaining = deadline - monotonic_fn()
            if remaining <= 0:
                fallback_error = f"Exceeded max_wait ({max_wait:g}s) while still pending"
                break

            step_timeout = min(poll_timeout, remaining)
            query = urllib.parse.urlencode({"wait": "1", "timeout": f"{step_timeout:.3f}"})
            url = f"{base_url}/api/approvals/{urllib.parse.quote(approval_ref, safe='')}?{query}"
            resp = http_request(
                "GET",
                url,
                relay_token=cfg["relay_token"],
                timeout=step_timeout + 10.0,
            )

            if resp.status_code != 200 or not isinstance(resp.body, dict):
                detail = (
                    resp.body.get("detail")
                    if isinstance(resp.body, dict) and resp.body.get("detail")
                    else f"HTTP {resp.status_code}"
                )
                raise RuntimeError(f"GET /api/approvals failed ({resp.status_code}): {detail}")

            status = str(resp.body.get("status") or "")
            outcome = resp.body.get("outcome")

            if status == "allow_requested":
                settled = True
                _update_state_entry(
                    args.state_file,
                    approval_id=approval_id,
                    approval_ref=approval_ref,
                    status="allow_requested",
                    outcome="allow_requested",
                    secrets_to_hide=secrets_tuple,
                    now_epoch=now_fn(),
                )
                reason = str(resp.body.get("reason") or "").strip() or DEFAULT_ALLOW_REASON
                return 0, _sanitize_obj(
                    {
                        "ok": True,
                        "action": "allow",
                        "approval_ref": approval_ref,
                        "approval_id": approval_id,
                        "dispatch_id": dispatch_id,
                        "content_complete": bool(resp.body.get("content_complete", True)),
                        "reason": reason,
                    },
                    secrets_tuple,
                )

            if status == "deny_requested":
                settled = True
                _update_state_entry(
                    args.state_file,
                    approval_id=approval_id,
                    approval_ref=approval_ref,
                    status="deny_requested",
                    outcome="deny_requested",
                    secrets_to_hide=secrets_tuple,
                    now_epoch=now_fn(),
                )
                reason = str(resp.body.get("reason") or "").strip() or DEFAULT_DENY_REASON
                return 0, _sanitize_obj(
                    {
                        "ok": True,
                        "action": "deny",
                        "approval_ref": approval_ref,
                        "approval_id": approval_id,
                        "dispatch_id": dispatch_id,
                        "reason": reason,
                    },
                    secrets_tuple,
                )

            if status in TERMINAL_STATUSES:
                settled = True
                final_outcome = str(outcome or status)
                _update_state_entry(
                    args.state_file,
                    approval_id=approval_id,
                    approval_ref=approval_ref,
                    status=status,
                    outcome=final_outcome,
                    secrets_to_hide=secrets_tuple,
                    now_epoch=now_fn(),
                )
                return 0, _sanitize_obj(
                    {
                        "ok": True,
                        "action": "noop",
                        "status": status,
                        "outcome": final_outcome,
                        "approval_ref": approval_ref,
                        "approval_id": approval_id,
                        "dispatch_id": dispatch_id,
                    },
                    secrets_tuple,
                )

            if status != "pending":
                raise RuntimeError(f"Unexpected approval status: {status!r}")
    except KeyboardInterrupt:
        fallback_error = "Interrupted while waiting for mobile approval decision"
    except Exception as exc:
        fallback_error = str(exc) or exc.__class__.__name__
    finally:
        if not settled and approval_ref:
            _best_effort_fallback_resolve(
                base_url=base_url,
                relay_token=cfg["relay_token"],
                approval_ref=approval_ref,
                http_request=http_request,
            )
            _update_state_entry(
                args.state_file,
                approval_id=approval_id,
                approval_ref=approval_ref,
                status="delivery_failed",
                outcome="delivery_failed",
                secrets_to_hide=secrets_tuple,
                now_epoch=now_fn(),
            )

    return 2, _sanitize_obj(
        {
            "ok": False,
            "action": "fallback_pc",
            "error": fallback_error,
            "approval_ref": approval_ref,
            "approval_id": approval_id,
            "dispatch_id": dispatch_id,
        },
        secrets_tuple,
    )


def cmd_resolve(
    args: argparse.Namespace,
    *,
    http_request: Callable[..., HttpResult] = _http_json_request,
    now_fn: Callable[[], float] = time.time,
) -> tuple[int, dict[str, Any]]:
    cfg = load_bridge_config(args.config)
    secrets_tuple: tuple[str, ...] = cfg["secrets"]
    base_url = _resolve_base_url(cfg, args.base_url)

    state = load_state(args.state_file, now_epoch=now_fn())
    approval_id: str | None = args.approval_id.strip() if args.approval_id else None
    approval_ref: str | None = args.approval_ref.strip() if args.approval_ref else None
    dispatch_id: str = ""

    if approval_id:
        entry = state["entries"].get(approval_id)
        if not isinstance(entry, dict) or not entry.get("approval_ref"):
            return 0, {
                "ok": True,
                "skipped": True,
                "reason": "not_forwarded",
                "approval_id": approval_id,
            }
        approval_ref = str(entry["approval_ref"])
        dispatch_id = str(entry.get("dispatch_id") or "")
    elif approval_ref:
        found_id, entry = _find_entry_by_ref(state, approval_ref)
        if found_id and isinstance(entry, dict):
            approval_id = found_id
            dispatch_id = str(entry.get("dispatch_id") or "")
    else:
        return 1, {"ok": False, "error": "Either --approval-ref or --approval-id is required"}

    payload: dict[str, Any] = {"outcome": args.outcome}
    if args.message is not None and args.message.strip():
        payload["message"] = args.message.strip()

    try:
        resp = http_request(
            "POST",
            f"{base_url}/api/approvals/{urllib.parse.quote(approval_ref, safe='')}/resolved",
            relay_token=cfg["relay_token"],
            payload=payload,
            timeout=15.0,
        )
    except Exception as exc:
        return 1, _sanitize_obj(
            {
                "ok": False,
                "error": str(exc) or exc.__class__.__name__,
                "approval_ref": approval_ref,
                "approval_id": approval_id,
                "dispatch_id": dispatch_id,
            },
            secrets_tuple,
        )

    if resp.status_code == 200 and isinstance(resp.body, dict):
        final_outcome = str(resp.body.get("outcome") or args.outcome)
        final_status = str(resp.body.get("status") or final_outcome)
        _update_state_entry(
            args.state_file,
            approval_id=approval_id,
            approval_ref=approval_ref,
            status=final_status,
            outcome=final_outcome,
            secrets_to_hide=secrets_tuple,
            now_epoch=now_fn(),
        )
        return 0, _sanitize_obj(
            {
                "ok": True,
                "outcome": final_outcome,
                "status": final_status,
                "approval_ref": approval_ref,
                "approval_id": approval_id,
                "dispatch_id": dispatch_id,
                "idempotent": bool(resp.body.get("idempotent", False)),
                "notified_clients": int(resp.body.get("notified_clients", 0)),
            },
            secrets_tuple,
        )

    if resp.status_code == 409:
        detail = (
            resp.body.get("detail")
            if isinstance(resp.body, dict) and resp.body.get("detail")
            else "Approval already in a different terminal state"
        )
        # Ensure local state reflects terminal lock if it was still active
        current_entry = state["entries"].get(approval_id) if approval_id else None
        if isinstance(current_entry, dict) and current_entry.get("status") not in TERMINAL_STATUSES:
            _update_state_entry(
                args.state_file,
                approval_id=approval_id,
                approval_ref=approval_ref,
                status="already_resolved",
                outcome="already_resolved",
                secrets_to_hide=secrets_tuple,
                now_epoch=now_fn(),
            )
        return 0, _sanitize_obj(
            {
                "ok": True,
                "conflict_ignored": True,
                "outcome": args.outcome,
                "approval_ref": approval_ref,
                "approval_id": approval_id,
                "dispatch_id": dispatch_id,
                "detail": detail,
            },
            secrets_tuple,
        )

    detail = (
        resp.body.get("detail")
        if isinstance(resp.body, dict) and resp.body.get("detail")
        else f"HTTP {resp.status_code}"
    )
    return 1, _sanitize_obj(
        {
            "ok": False,
            "error": f"Failed to resolve approval ({resp.status_code}): {detail}",
            "status_code": resp.status_code,
            "approval_ref": approval_ref,
            "approval_id": approval_id,
            "dispatch_id": dispatch_id,
        },
        secrets_tuple,
    )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Local Phase A (Deny-Only) Orca approval relay bridge CLI"
    )
    subparsers = parser.add_subparsers(dest="subcommand", required=True)

    def _add_common(sub: argparse.ArgumentParser) -> None:
        sub.add_argument("--config", default=str(DEFAULT_CONFIG_PATH), help="Path to pc-agent config.yaml")
        sub.add_argument(
            "--state-file",
            default=str(DEFAULT_STATE_FILE_PATH),
            help="Path to local relay bridge JSON state file",
        )
        sub.add_argument(
            "--base-url",
            default=None,
            help="Optional loopback pc-agent base URL (defaults to http://127.0.0.1:<port>)",
        )

    # forward
    p_fwd = subparsers.add_parser("forward", help="Forward an Orca approval escalation to local pc-agent")
    _add_common(p_fwd)
    p_fwd.add_argument("--from-inbox", action="store_true", help="Load escalation details from orca orchestration inbox")
    p_fwd.add_argument("--inbox-limit", type=int, default=50, help="Limit passed to orca orchestration inbox")
    p_fwd.add_argument("--approval-id", default=None, help="Orca approvalId (local-only, used for dedup & audit)")
    p_fwd.add_argument("--dispatch", default=None, help="Orca dispatchId")
    p_fwd.add_argument("--title", default=None, help="Approval title (direct mode)")
    p_fwd.add_argument("--detail", default=None, help="Approval detail text (direct mode)")
    p_fwd.add_argument("--full-content", default=None, help="Full approval content (direct mode)")
    p_fwd.add_argument("--agent", default=None, help="Agent name (e.g. antigravity, codex)")
    p_fwd.add_argument("--session-label", default=None, help="Short session/task label (no local paths)")
    p_fwd.add_argument("--kind", default=None, choices=sorted(VALID_KINDS), help="Approval kind")
    p_fwd.add_argument("--content-complete", default=None, help="true or false")
    p_fwd.add_argument("--ttl", type=int, default=None, help="TTL seconds (30-120)")
    p_fwd.add_argument("--payload-file", default=None, help="Optional JSON file providing direct mode fields")

    # wait
    p_wait = subparsers.add_parser("wait", help="Long-poll pc-agent until deny_requested or terminal state")
    _add_common(p_wait)
    p_wait.add_argument("--approval-ref", default=None, help="pc-agent approval_ref")
    p_wait.add_argument("--approval-id", default=None, help="Orca approvalId (looked up in state file)")
    p_wait.add_argument("--poll-timeout", type=float, default=25.0, help="Per-request wait timeout in seconds")
    p_wait.add_argument("--max-wait", type=float, default=75.0, help="Total maximum wait duration in seconds")

    # resolve
    p_res = subparsers.add_parser("resolve", help="Report terminal outcome back to local pc-agent")
    _add_common(p_res)
    p_res.add_argument("--approval-ref", default=None, help="pc-agent approval_ref")
    p_res.add_argument("--approval-id", default=None, help="Orca approvalId (looked up in state file)")
    p_res.add_argument("--outcome", required=True, choices=VALID_OUTCOMES, help="Terminal approval outcome")
    p_res.add_argument("--message", default=None, help="Optional human-readable outcome message")

    return parser


def main(argv: list[str] | None = None) -> int:
    if hasattr(sys.stdout, "reconfigure"):
        try:
            sys.stdout.reconfigure(encoding="utf-8", errors="replace")
        except Exception:
            pass

    parser = build_parser()
    args = parser.parse_args(argv)

    secrets_to_hide: tuple[str, ...] = ()
    try:
        cfg_preview = load_bridge_config(args.config)
        secrets_to_hide = cfg_preview["secrets"]
    except Exception:
        pass

    try:
        if args.subcommand == "forward":
            code, result = cmd_forward(args)
        elif args.subcommand == "wait":
            code, result = cmd_wait(args)
        elif args.subcommand == "resolve":
            code, result = cmd_resolve(args)
        else:
            code, result = 1, {"ok": False, "error": f"Unknown subcommand: {args.subcommand}"}
    except KeyboardInterrupt:
        code, result = 2, {"ok": False, "error": "Interrupted"}
    except Exception as exc:
        code, result = 1, {"ok": False, "error": str(exc) or exc.__class__.__name__}

    safe_result = _sanitize_obj(result, secrets_to_hide)
    print(json.dumps(safe_result, ensure_ascii=False))
    return code


if __name__ == "__main__":
    raise SystemExit(main())
