"""Unit and integration tests for read-only OrcaInboxWatcher (Option A+C hybrid)."""

from __future__ import annotations

import json
import logging
import subprocess
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

import pytest
import yaml
from fastapi.testclient import TestClient

from agent import DEFAULT_THEME, create_app
from agy_usage import AgyUsageCache
from approvals import ApprovalStore
from orca_watcher import OrcaInboxWatcher, PC_RESOLVED_MESSAGE


def _inbox_msg(
    *,
    sequence: int,
    approval_id: str,
    state: str = "open",
    dispatch_id: str = "ctx_disp_1",
    task_id: str = "task_1",
    task_title: str = "Deploy APK",
    title: str = "Run adb install",
    detail: str | None = "adb install -r app.apk",
    reason: str | None = None,
    created_at: datetime | None = None,
    outcome_by: str | None = None,
) -> dict[str, Any]:
    approval: dict[str, Any] = {
        "v": 1,
        "approvalId": approval_id,
        "state": state,
        "worker": {
            "handle": "orca_session_id:worker-1",
            "dispatchId": dispatch_id,
            "taskId": task_id,
        },
        "summary": {
            "title": title,
            "detail": detail,
            "reason": reason,
        },
        "allowedActions": ["allow", "deny"],
    }
    if outcome_by is not None:
        approval["outcome"] = {"by": outcome_by}

    msg: dict[str, Any] = {
        "id": f"msg_stop_{sequence}",
        "run_id": "run_test",
        "type": "escalation",
        "subject": "Worker is waiting for permission",
        "body": f'Worker antigravity is waiting for permission while running task "{task_title}" ({task_id}): {title}',
        "payload": json.dumps(
            {
                "taskId": task_id,
                "dispatchId": dispatch_id,
                "handle": "orca_session_id:worker-1",
                "stopReason": "needs-input",
                "approval": approval,
            },
            ensure_ascii=False,
        ),
        "sequence": sequence,
    }
    if created_at is not None:
        msg["created_at"] = created_at.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    return msg


def _wrap_inbox(messages: list[dict[str, Any]]) -> str:
    return json.dumps(
        {
            "id": "req_inbox",
            "ok": True,
            "result": {"messages": messages, "count": len(messages)},
        },
        ensure_ascii=False,
    )


def _make_app(
    tmp_path: Path,
    *,
    store: ApprovalStore | None = None,
    watcher: OrcaInboxWatcher | None = None,
    server_token: str = "watcher-ws-secret-xyz",
    relay_token: str = "watcher-relay-secret-abc",
):
    cfg_path = tmp_path / "config.yaml"
    cfg_path.write_text(
        yaml.safe_dump(
            {
                "server": {"host": "127.0.0.1", "port": 8765, "token": server_token},
                "theme": DEFAULT_THEME,
                "buttons": [],
                "approvals": {
                    "relay_token": relay_token,
                    "ttl_seconds": 60,
                    "auto_deny_on_timeout": False,
                },
            },
            allow_unicode=True,
            sort_keys=False,
        ),
        encoding="utf-8",
    )
    cfg = yaml.safe_load(cfg_path.read_text(encoding="utf-8"))
    cfg["_config_path"] = str(cfg_path)
    usage = AgyUsageCache(fetch=lambda: [], time_fn=time.monotonic)
    usage.fetch_now()
    audit_path = tmp_path / "audit" / "approvals.jsonl"
    app = create_app(
        cfg,
        metrics_interval=10.0,
        ai_sessions_interval=10.0,
        agy_usage_cache=usage,
        approval_store=store,
        audit_log_path=audit_path,
        orca_watcher=watcher,
    )
    return app, audit_path, server_token, relay_token


def test_startup_baseline_blocks_old_open_escalations_and_pushes_only_new_ones(tmp_path):
    t0 = datetime(2027, 1, 2, 7, 30, 0, tzinfo=timezone.utc)
    now_utc = [t0]
    audit_path = tmp_path / "audit" / "approvals.jsonl"
    store = ApprovalStore(audit_log_path=audit_path, default_ttl_seconds=60)

    old_id = "legacy:antigravity:old-before-start"
    new_id = "legacy:antigravity:new-after-start"
    stale_new_id = "legacy:antigravity:old-timestamp-after-start"

    inbox_messages = [
        _inbox_msg(sequence=100, approval_id=old_id, state="open", created_at=t0 - timedelta(seconds=10)),
    ]

    def fake_runner(cmd, **kwargs):
        assert kwargs.get("shell") is False
        assert cmd[1:] == ["orchestration", "inbox", "--limit", cmd[4], "--full", "--json"]
        return subprocess.CompletedProcess(cmd, 0, _wrap_inbox(list(inbox_messages)), "")

    watcher = OrcaInboxWatcher(
        store,
        ttl_seconds=60,
        which_fn=lambda name: "C:\\Tools\\orca.exe" if name == "orca" else None,
        runner=fake_runner,
        now_utc_fn=lambda: now_utc[0],
    )

    assert watcher.initialize_baseline() is True
    assert old_id in watcher.baseline_ids
    assert watcher.baseline_max_seq == 100

    # Polling with only the baseline item produces zero broadcasts
    assert watcher.poll_once() == []
    assert store.get_by_source_approval_id(old_id) is None

    # Add one genuinely new escalation and one with an old created_at (< startup_utc - 5s)
    now_utc[0] = t0 + timedelta(seconds=3)
    inbox_messages.insert(
        0,
        _inbox_msg(
            sequence=101,
            approval_id=new_id,
            state="open",
            title="Run flutter test",
            detail="flutter test",
            created_at=t0 + timedelta(seconds=2),
        ),
    )
    inbox_messages.insert(
        0,
        _inbox_msg(
            sequence=102,
            approval_id=stale_new_id,
            state="open",
            title="Old history",
            detail="echo old",
            created_at=t0 - timedelta(seconds=30),
        ),
    )

    broadcasts = watcher.poll_once()
    assert len(broadcasts) == 1
    msg = broadcasts[0]
    assert msg["type"] == "approval_request"
    assert msg["title"] == "Run flutter test"
    assert msg["full_content"] == "flutter test"
    assert msg["allowed_actions"] == ["allow", "deny"]
    assert new_id not in json.dumps(msg)

    # Second poll does not duplicate
    assert watcher.poll_once() == []
    assert store.get_by_source_approval_id(new_id) is not None
    assert store.get_by_source_approval_id(stale_new_id) is None

    raw_audit = audit_path.read_text(encoding="utf-8")
    assert new_id in raw_audit
    assert old_id not in raw_audit


def test_cross_path_dedup_watcher_then_post_api_approvals_reuses_ref_and_status(tmp_path):
    t0 = datetime(2027, 1, 2, 7, 35, 0, tzinfo=timezone.utc)
    now_utc = [t0]
    audit_path = tmp_path / "audit" / "approvals.jsonl"
    store = ApprovalStore(audit_log_path=audit_path, default_ttl_seconds=60)
    source_id = "legacy:antigravity:shared-dedup-001"

    inbox_messages: list[dict[str, Any]] = []
    watcher = OrcaInboxWatcher(
        store,
        ttl_seconds=60,
        which_fn=lambda _: "orca.exe",
        runner=lambda cmd, **kw: subprocess.CompletedProcess(cmd, 0, _wrap_inbox(list(inbox_messages)), ""),
        now_utc_fn=lambda: now_utc[0],
    )
    watcher.initialize_baseline()

    app, _, server_token, relay_token = _make_app(tmp_path, store=store)
    auth = {"X-Relay-Token": relay_token}

    with TestClient(app, client=("127.0.0.1", 8810)) as client:
        with client.websocket_connect("/ws") as ws:
            ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.8"})
            assert ws.receive_json()["type"] == "welcome"
            assert ws.receive_json()["type"] == "agy_usage"

            # 1. Watcher sees new open escalation and creates approval in store
            now_utc[0] = t0 + timedelta(seconds=2)
            inbox_messages.append(
                _inbox_msg(
                    sequence=10,
                    approval_id=source_id,
                    state="open",
                    title="Run deploy script",
                    detail="deploy.ps1",
                    created_at=t0 + timedelta(seconds=2),
                )
            )
            broadcasts = watcher.poll_once()
            assert len(broadcasts) == 1
            watcher_ref = broadcasts[0]["approval_ref"]
            watcher_sha = broadcasts[0]["content_sha256"]

            # 2. Coordinator calls POST /api/approvals with same source_approval_id -> reuses existing, 0 WS push!
            r_reuse = client.post(
                "/api/approvals",
                json={
                    "source": "orca_worker",
                    "agent": "antigravity",
                    "session_label": "Deploy APK",
                    "dispatch_ref": "ctx_disp_1",
                    "source_approval_id": source_id,
                    "kind": "command",
                    "title": "Run deploy script",
                    "full_content": "deploy.ps1",
                    "content_complete": True,
                    "ttl_seconds": 60,
                },
                headers=auth,
            )
            assert r_reuse.status_code == 200
            body = r_reuse.json()
            assert body["ok"] is True
            assert body["reused_existing"] is True
            assert body["approval_ref"] == watcher_ref
            assert body["notified_clients"] == 0
            assert body["status"] == "pending"
            assert body["outcome"] is None

            # Confirm WS client did NOT receive a duplicate approval_request
            ws.send_json({"type": "ping", "timestamp": 1})
            assert ws.receive_json() == {"type": "pong", "timestamp": 1}

            # 3. Phone taps Deny before coordinator's forward arrives -> POST /api/approvals reports deny_requested!
            ws.send_json(
                {
                    "type": "approval_decision",
                    "request_id": "req-early-deny",
                    "approval_ref": watcher_ref,
                    "decision": "deny",
                    "content_sha256": watcher_sha,
                    "reason": "Denied from desk-console",
                }
            )
            assert ws.receive_json()["outcome"] == "deny_requested"

            r_reuse_after_deny = client.post(
                "/api/approvals",
                json={
                    "source": "orca_worker",
                    "agent": "antigravity",
                    "session_label": "Deploy APK",
                    "dispatch_ref": "ctx_disp_1",
                    "source_approval_id": source_id,
                    "kind": "command",
                    "title": "Run deploy script",
                    "full_content": "deploy.ps1",
                    "content_complete": True,
                    "ttl_seconds": 60,
                },
                headers=auth,
            )
            assert r_reuse_after_deny.status_code == 200
            body2 = r_reuse_after_deny.json()
            assert body2["reused_existing"] is True
            assert body2["approval_ref"] == watcher_ref
            assert body2["notified_clients"] == 0
            assert body2["status"] == "deny_requested"
            assert body2["outcome"] == "deny_requested"


def test_answered_by_worker_chat_resolves_immediately_while_coordinator_deny_is_not_preempted(tmp_path):
    t0 = datetime(2027, 1, 2, 7, 40, 0, tzinfo=timezone.utc)
    now_utc = [t0]
    store = ApprovalStore(audit_log_path=tmp_path / "audit" / "approvals.jsonl", default_ttl_seconds=60)

    id_pc_pending = "legacy:antigravity:pc-answered-pending"
    id_pc_deny_req = "legacy:antigravity:pc-answered-deny-req"
    id_coord_deny = "legacy:antigravity:coord-answered-deny-req"

    inbox_messages: list[dict[str, Any]] = []
    watcher = OrcaInboxWatcher(
        store,
        ttl_seconds=60,
        which_fn=lambda _: "orca.exe",
        runner=lambda cmd, **kw: subprocess.CompletedProcess(cmd, 0, _wrap_inbox(list(inbox_messages)), ""),
        now_utc_fn=lambda: now_utc[0],
    )
    watcher.initialize_baseline()

    now_utc[0] = t0 + timedelta(seconds=1)
    inbox_messages.extend(
        [
            _inbox_msg(sequence=1, approval_id=id_pc_pending, state="open", created_at=now_utc[0]),
            _inbox_msg(sequence=2, approval_id=id_pc_deny_req, state="open", created_at=now_utc[0]),
            _inbox_msg(sequence=3, approval_id=id_coord_deny, state="open", created_at=now_utc[0]),
        ]
    )
    initial_broadcasts = watcher.poll_once()
    assert len(initial_broadcasts) == 3

    rec_pending = store.get_by_source_approval_id(id_pc_pending)
    rec_pc_deny = store.get_by_source_approval_id(id_pc_deny_req)
    rec_coord_deny = store.get_by_source_approval_id(id_coord_deny)
    assert rec_pending and rec_pc_deny and rec_coord_deny

    # Put second and third records into deny_requested
    store.handle_decision(
        approval_ref=rec_pc_deny.approval_ref,
        decision="deny",
        content_sha256=rec_pc_deny.content_sha256,
        client_ip="192.168.1.50",
    )
    store.handle_decision(
        approval_ref=rec_coord_deny.approval_ref,
        decision="deny",
        content_sha256=rec_coord_deny.content_sha256,
        client_ip="192.168.1.50",
    )

    # Now inbox receives answered messages:
    # - id_pc_pending answered by worker-chat -> MUST resolve to already_resolved
    # - id_pc_deny_req answered by worker-chat -> MUST resolve to already_resolved
    # - id_coord_deny answered by coordinator while in deny_requested -> MUST NOT be flipped to already_resolved!
    now_utc[0] = t0 + timedelta(seconds=4)
    inbox_messages.extend(
        [
            _inbox_msg(
                sequence=4,
                approval_id=id_pc_pending,
                state="answered",
                outcome_by="worker-chat",
                created_at=now_utc[0],
            ),
            _inbox_msg(
                sequence=5,
                approval_id=id_pc_deny_req,
                state="answered",
                outcome_by="worker-chat",
                created_at=now_utc[0],
            ),
            _inbox_msg(
                sequence=6,
                approval_id=id_coord_deny,
                state="answered",
                outcome_by="coordinator",
                created_at=now_utc[0],
            ),
        ]
    )

    resolved_broadcasts = watcher.poll_once()
    resolved_by_ref = {m["approval_ref"]: m for m in resolved_broadcasts}
    assert set(resolved_by_ref.keys()) == {rec_pending.approval_ref, rec_pc_deny.approval_ref}

    for ref in (rec_pending.approval_ref, rec_pc_deny.approval_ref):
        assert resolved_by_ref[ref]["type"] == "approval_resolved"
        assert resolved_by_ref[ref]["outcome"] == "already_resolved"
        assert resolved_by_ref[ref]["message"] == PC_RESOLVED_MESSAGE

    # id_coord_deny stayed deny_requested so coordinator can finalize with outcome="denied"
    assert rec_coord_deny.status == "deny_requested"
    rec_final, denied_bcast, idem = store.resolve_external(
        approval_ref=rec_coord_deny.approval_ref,
        outcome="denied",
        message="Coordinator executed orca deny",
    )
    assert rec_final is not None and rec_final.status == "denied"
    assert idem is False and denied_bcast is not None and denied_bcast["outcome"] == "denied"

    # Subsequent watcher poll never overwrites terminal denied
    assert watcher.poll_once() == []
    assert rec_coord_deny.status == "denied"


def test_lifespan_pauses_polling_when_no_clients_connected_and_resumes_on_connect(tmp_path):
    t0 = datetime(2027, 1, 2, 7, 45, 0, tzinfo=timezone.utc)
    now_utc = [t0]
    store = ApprovalStore(audit_log_path=tmp_path / "audit" / "approvals.jsonl", default_ttl_seconds=60)

    inbox_messages: list[dict[str, Any]] = []
    poll_limits: list[int] = []

    def tracking_runner(cmd, **kwargs):
        limit_idx = cmd.index("--limit") + 1
        poll_limits.append(int(cmd[limit_idx]))
        return subprocess.CompletedProcess(cmd, 0, _wrap_inbox(list(inbox_messages)), "")

    watcher = OrcaInboxWatcher(
        store,
        ttl_seconds=60,
        poll_interval=0.05,
        inbox_limit=20,
        baseline_limit=50,
        which_fn=lambda _: "orca.exe",
        runner=tracking_runner,
        now_utc_fn=lambda: now_utc[0],
    )
    app, _, server_token, _ = _make_app(tmp_path, store=store, watcher=watcher)

    with TestClient(app, client=("127.0.0.1", 8820)) as client:
        # Startup baseline ran once with limit=50; with 0 connected clients, zero limit=20 polls occur!
        time.sleep(0.18)
        assert poll_limits == [50]

        # Add a new escalation and connect an authenticated phone -> watcher resumes and pushes it immediately!
        now_utc[0] = t0 + timedelta(seconds=2)
        new_id = "legacy:antigravity:live-push-1"
        inbox_messages.append(
            _inbox_msg(
                sequence=55,
                approval_id=new_id,
                state="open",
                title="Live Watcher Push",
                detail="echo live",
                created_at=now_utc[0],
            )
        )

        with client.websocket_connect("/ws") as ws:
            ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.8"})
            assert ws.receive_json()["type"] == "welcome"
            assert ws.receive_json()["type"] == "agy_usage"

            pushed = ws.receive_json()
            assert pushed["type"] == "approval_request"
            assert pushed["title"] == "Live Watcher Push"
            assert pushed["full_content"] == "echo live"
            assert new_id not in json.dumps(pushed)
            assert 20 in poll_limits

            # Now answer on PC (worker-chat) -> phone receives approval_resolved(already_resolved) automatically!
            now_utc[0] = t0 + timedelta(seconds=3)
            inbox_messages.insert(
                0,
                _inbox_msg(
                    sequence=56,
                    approval_id=new_id,
                    state="answered",
                    outcome_by="worker-chat",
                    created_at=now_utc[0],
                ),
            )
            resolved = ws.receive_json()
            assert resolved["type"] == "approval_resolved"
            assert resolved["approval_ref"] == pushed["approval_ref"]
            assert resolved["outcome"] == "already_resolved"
            assert resolved["message"] == PC_RESOLVED_MESSAGE


def test_watcher_error_backoff_cap_warning_throttling_and_recovery(tmp_path, caplog):
    t0 = datetime(2027, 1, 2, 7, 50, 0, tzinfo=timezone.utc)
    mono = [100.0]
    secret = "super-secret-relay-token-999"
    store = ApprovalStore(audit_log_path=tmp_path / "audit" / "approvals.jsonl")

    mode = ["missing"]

    def fake_which(name):
        if mode[0] == "missing":
            return None
        return "orca.exe"

    def fake_runner(cmd, **kwargs):
        if mode[0] == "timeout":
            raise subprocess.TimeoutExpired(cmd, timeout=5)
        if mode[0] == "nonzero":
            return subprocess.CompletedProcess(cmd, 1, "", f"boom with {secret}")
        if mode[0] == "badjson":
            return subprocess.CompletedProcess(cmd, 0, "{not valid json", "")
        return subprocess.CompletedProcess(cmd, 0, _wrap_inbox([]), "")

    watcher = OrcaInboxWatcher(
        store,
        poll_interval=1.0,
        backoff_base=2.0,
        max_backoff=30.0,
        warn_throttle_seconds=60.0,
        which_fn=fake_which,
        runner=fake_runner,
        now_utc_fn=lambda: t0,
        monotonic_fn=lambda: mono[0],
        redacted_secrets=lambda: (secret,),
    )
    watcher.baseline_initialized = True
    watcher.baseline_succeeded = True

    with caplog.at_level(logging.WARNING, logger="pc_agent.orca_watcher"):
        # Failure 1: missing orca -> 2s
        assert watcher.poll_once() == []
        assert watcher.current_interval == 2.0

        # Failure 2: timeout -> 4s
        mode[0] = "timeout"
        assert watcher.poll_once() == []
        assert watcher.current_interval == 4.0

        # Failure 3: non-zero exit with secret in stderr -> 8s (secret redacted in logs)
        mode[0] = "nonzero"
        assert watcher.poll_once() == []
        assert watcher.current_interval == 8.0

        # Failure 4: bad JSON -> 16s
        mode[0] = "badjson"
        assert watcher.poll_once() == []
        assert watcher.current_interval == 16.0

        # Failure 5: bad JSON again -> capped at 30s (throttled warning because same key within 60s)
        warns_before = len(caplog.records)
        assert watcher.poll_once() == []
        assert watcher.current_interval == 30.0
        assert len(caplog.records) == warns_before

        # Failure 6: still capped at 30s
        assert watcher.poll_once() == []
        assert watcher.current_interval == 30.0

        # Recovery: success resets interval immediately back to 1.0s
        mode[0] = "ok"
        assert watcher.poll_once() == []
        assert watcher.consecutive_failures == 0
        assert watcher.current_interval == 1.0

    combined_logs = "\n".join(r.getMessage() for r in caplog.records)
    assert secret not in combined_logs
    assert "[REDACTED]" in combined_logs


def test_watcher_completeness_evaluation_and_allow_requested_answered_handling(tmp_path):
    t0 = datetime(2027, 1, 2, 8, 25, 0, tzinfo=timezone.utc)
    now_utc = [t0]
    store = ApprovalStore(audit_log_path=tmp_path / "audit" / "approvals.jsonl", allow_enabled=True)

    id_small_diff = "legacy:antigravity:watcher-small-diff"
    id_trunc_diff = "legacy:antigravity:watcher-trunc-diff"
    id_pc_allow = "legacy:antigravity:watcher-pc-answered-allow"
    valid_diff = "--- a/a.py\n+++ b/a.py\n@@ -1,1 +1,1 @@\n-a = 1\n+a = 2\n"
    trunc_diff = "--- a/b.py\n+++ b/b.py\n@@ -1,4 +1,4 @@\n-x\n+y\n\u2026"

    inbox_messages: list[dict[str, Any]] = []
    watcher = OrcaInboxWatcher(
        store,
        ttl_seconds=60,
        which_fn=lambda _: "orca.exe",
        runner=lambda cmd, **kw: subprocess.CompletedProcess(cmd, 0, _wrap_inbox(list(inbox_messages)), ""),
        now_utc_fn=lambda: now_utc[0],
    )
    watcher.initialize_baseline()

    now_utc[0] = t0 + timedelta(seconds=2)
    inbox_messages.extend(
        [
            _inbox_msg(
                sequence=1,
                approval_id=id_small_diff,
                state="open",
                title="edit_file a.py",
                detail=valid_diff,
                created_at=now_utc[0],
            ),
            _inbox_msg(
                sequence=2,
                approval_id=id_trunc_diff,
                state="open",
                title="edit_file b.py",
                detail=trunc_diff,
                created_at=now_utc[0],
            ),
            _inbox_msg(
                sequence=3,
                approval_id=id_pc_allow,
                state="open",
                title="Run echo ok",
                detail="echo ok",
                created_at=now_utc[0],
            ),
        ]
    )
    broadcasts = watcher.poll_once()
    by_title = {b["title"]: b for b in broadcasts}
    assert by_title["edit_file a.py"]["content_complete"] is True
    assert by_title["edit_file a.py"]["allowed_actions"] == ["allow", "deny"]
    assert by_title["edit_file b.py"]["content_complete"] is False
    assert by_title["edit_file b.py"]["allowed_actions"] == ["deny"]

    rec_coord_allow = store.get_by_source_approval_id(id_small_diff)
    rec_pc_allow = store.get_by_source_approval_id(id_pc_allow)
    assert rec_coord_allow and rec_pc_allow

    # Move both into allow_requested
    store.handle_decision(
        approval_ref=rec_coord_allow.approval_ref,
        decision="allow",
        content_sha256=rec_coord_allow.content_sha256,
        client_ip="192.168.1.50",
    )
    store.handle_decision(
        approval_ref=rec_pc_allow.approval_ref,
        decision="allow",
        content_sha256=rec_pc_allow.content_sha256,
        client_ip="192.168.1.50",
    )

    # Coordinator answered id_small_diff -> watcher MUST NOT overwrite allow_requested!
    # worker-chat answered id_pc_allow -> watcher MUST immediately resolve to already_resolved!
    now_utc[0] = t0 + timedelta(seconds=4)
    inbox_messages.extend(
        [
            _inbox_msg(
                sequence=4,
                approval_id=id_small_diff,
                state="answered",
                outcome_by="coordinator",
                created_at=now_utc[0],
            ),
            _inbox_msg(
                sequence=5,
                approval_id=id_pc_allow,
                state="answered",
                outcome_by="worker-chat",
                created_at=now_utc[0],
            ),
        ]
    )
    resolved = watcher.poll_once()
    assert len(resolved) == 1
    assert resolved[0]["approval_ref"] == rec_pc_allow.approval_ref
    assert resolved[0]["outcome"] == "already_resolved"
    assert rec_coord_allow.status == "allow_requested"

    # Coordinator finishes /resolved(allowed) cleanly
    final_rec, allowed_bcast, idem = store.resolve_external(
        approval_ref=rec_coord_allow.approval_ref,
        outcome="allowed",
    )
    assert final_rec is not None and final_rec.status == "allowed"
    assert idem is False and allowed_bcast is not None and allowed_bcast["outcome"] == "allowed"


def test_watcher_real_orca_file_prefix_classification_and_command_with_file_edit_substring(tmp_path):
    """Regression test: 'File ...' escalations classify as file_edit; shell cmds mentioning 'file_edit' stay command."""
    t0 = datetime(2027, 1, 2, 8, 45, 0, tzinfo=timezone.utc)
    now_utc = [t0]
    audit_path = tmp_path / "audit" / "approvals.jsonl"
    store = ApprovalStore(audit_log_path=audit_path, allow_enabled=True)

    id_small = "legacy:antigravity:real-small-txt"
    id_large = "legacy:antigravity:real-large-txt"
    id_short_no_hunk = "legacy:antigravity:short-file-no-hunk"
    id_shell_cmd = "legacy:antigravity:shell-mentioning-file-edit"

    small_detail = (
        "C:\\Temp\\probe\\small.txt\n"
        "C:\\Temp\\probe\\small.txt\n"
        "\n"
        "C:\\Temp\\probe\\small.txt\n"
        "@@ -1,1 +1,1 @@\n"
        "-B2_SMALL_LINE_3: original content alpha beta\n"
        "\\ No newline at end of file\n"
        "+B2_SMALL_LINE_3: allowed via desk-console mobile B2 [OK]\n"
        "\\ No newline at end of file\n"
        "\n"
        "C:\\Temp\\probe\\small.txt\n"
        "@@ -1,1 +1,1 @@\n"
        "-B2_SMALL_LINE_4: original content alpha beta\n"
        "\\ No newline at end of file\n"
        "+B2_SMALL_LINE_4: small file edit verified [OK]\n"
        "\\ No newline at end of file"
    )
    large_detail = (("C:\\Temp\\probe\\large.txt\n" * 100)[:2000]) + "\u2026"
    short_no_hunk_detail = "C:\\Temp\\probe\\notes.txt\n(no unified diff hunk here)"

    inbox_messages: list[dict[str, Any]] = []
    watcher = OrcaInboxWatcher(
        store,
        ttl_seconds=60,
        which_fn=lambda _: "orca.exe",
        runner=lambda cmd, **kw: subprocess.CompletedProcess(cmd, 0, _wrap_inbox(list(inbox_messages)), ""),
        now_utc_fn=lambda: now_utc[0],
    )
    watcher.initialize_baseline()

    now_utc[0] = t0 + timedelta(seconds=2)
    inbox_messages.extend(
        [
            _inbox_msg(
                sequence=10,
                approval_id=id_small,
                state="open",
                title="File ../_desk_console_b2_probe/small.txt",
                detail=small_detail,
                created_at=now_utc[0],
            ),
            _inbox_msg(
                sequence=11,
                approval_id=id_large,
                state="open",
                title="File ../_desk_console_b2_probe/large.txt",
                detail=large_detail,
                created_at=now_utc[0],
            ),
            _inbox_msg(
                sequence=12,
                approval_id=id_short_no_hunk,
                state="open",
                title="File ../_desk_console_b2_probe/notes.txt",
                detail=short_no_hunk_detail,
                created_at=now_utc[0],
            ),
            _inbox_msg(
                sequence=13,
                approval_id=id_shell_cmd,
                state="open",
                title='orca orchestration send --from id --type worker_done --body "Fixed file_edit hunk validation"',
                detail=None,
                created_at=now_utc[0],
            ),
        ]
    )

    broadcasts = watcher.poll_once()
    by_title = {b["title"]: b for b in broadcasts}

    # 1. small.txt -> file_edit, content_complete=True, Allow unlocked
    small_msg = by_title["File ../_desk_console_b2_probe/small.txt"]
    assert small_msg["kind"] == "file_edit"
    assert small_msg["content_complete"] is True
    assert small_msg["allowed_actions"] == ["allow", "deny"]

    # 2. large.txt (2001 chars + ellipsis) -> file_edit, content_complete=False, Allow locked
    large_msg = by_title["File ../_desk_console_b2_probe/large.txt"]
    assert large_msg["kind"] == "file_edit"
    assert large_msg["content_complete"] is False
    assert large_msg["allowed_actions"] == ["deny"]

    # 3. Short (<2000, no ellipsis) file_edit without @@ hunk -> file_edit, fail-closed Allow locked!
    no_hunk_msg = by_title["File ../_desk_console_b2_probe/notes.txt"]
    assert no_hunk_msg["kind"] == "file_edit"
    assert no_hunk_msg["content_complete"] is False
    assert no_hunk_msg["allowed_actions"] == ["deny"]

    # 4. Shell command mentioning 'file_edit' with detail=None -> stays command (NOT file_edit)!
    shell_msg = by_title['orca orchestration send --from id --type worker_done --body "Fixed file_edit hunk validation"']
    assert shell_msg["kind"] == "command"
    assert shell_msg["content_complete"] is True
    assert shell_msg["allowed_actions"] == ["allow", "deny"]

    # Confirm audit log recorded exact kinds
    entries = [json.loads(line) for line in audit_path.read_text(encoding="utf-8").splitlines() if line.strip()]
    kinds_by_source = {e["source_approval_id"]: e["kind"] for e in entries}
    assert kinds_by_source[id_small] == "file_edit"
    assert kinds_by_source[id_large] == "file_edit"
    assert kinds_by_source[id_short_no_hunk] == "file_edit"
    assert kinds_by_source[id_shell_cmd] == "command"
