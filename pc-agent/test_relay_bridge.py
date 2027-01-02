"""Unit and end-to-end tests for pc-agent/relay_bridge.py (Option A local approval relay bridge)."""

from __future__ import annotations

import json
import socket
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Any

import pytest
import uvicorn
import yaml
from fastapi.testclient import TestClient

import relay_bridge
from agent import DEFAULT_THEME, create_app
from agy_usage import AgyUsageCache
from approvals import ApprovalStore


def _write_bridge_config(
    tmp_path: Path,
    *,
    port: int = 8765,
    server_token: str = "bridge-ws-secret-token-111",
    relay_token: str = "bridge-relay-secret-token-222",
    ttl_seconds: int = 60,
) -> tuple[Path, str, str]:
    cfg_path = tmp_path / "config.yaml"
    cfg_path.write_text(
        yaml.safe_dump(
            {
                "server": {"host": "127.0.0.1", "port": port, "token": server_token},
                "theme": DEFAULT_THEME,
                "buttons": [],
                "approvals": {
                    "relay_token": relay_token,
                    "ttl_seconds": ttl_seconds,
                    "auto_deny_on_timeout": False,
                },
            },
            allow_unicode=True,
            sort_keys=False,
        ),
        encoding="utf-8",
    )
    return cfg_path, server_token, relay_token


def _make_testclient_http_adapter(client: TestClient):
    """Bridge relay_bridge.HttpResult calls directly to a FastAPI TestClient."""

    def _adapter(
        method: str,
        url: str,
        *,
        relay_token: str,
        payload: dict[str, Any] | None = None,
        timeout: float = 15.0,
    ) -> relay_bridge.HttpResult:
        # Strip scheme + host to route via TestClient
        parsed = relay_bridge.urllib.parse.urlparse(url)
        path_with_query = parsed.path
        if parsed.query:
            path_with_query = f"{path_with_query}?{parsed.query}"
        headers = {"X-Relay-Token": relay_token}
        resp = client.request(method, path_with_query, json=payload, headers=headers)
        try:
            body = resp.json()
        except ValueError:
            body = {"detail": resp.text}
        return relay_bridge.HttpResult(resp.status_code, body, resp.text)

    return _adapter


def _make_app_and_client(
    tmp_path: Path,
    *,
    server_token: str = "bridge-ws-secret-token-111",
    relay_token: str = "bridge-relay-secret-token-222",
    store: ApprovalStore | None = None,
):
    cfg_path, s_tok, r_tok = _write_bridge_config(
        tmp_path,
        server_token=server_token,
        relay_token=relay_token,
    )
    audit_path = tmp_path / "audit" / "approvals.jsonl"
    usage = AgyUsageCache(fetch=lambda: [], time_fn=time.monotonic)
    usage.fetch_now()
    cfg = yaml.safe_load(cfg_path.read_text(encoding="utf-8"))
    cfg["_config_path"] = str(cfg_path)
    app = create_app(
        cfg,
        metrics_interval=10.0,
        ai_sessions_interval=10.0,
        agy_usage_cache=usage,
        approval_store=store,
        audit_log_path=audit_path,
    )
    client = TestClient(app, client=("127.0.0.1", 8900))
    return app, client, cfg_path, audit_path, s_tok, r_tok


def _find_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def test_loopback_base_url_validation():
    assert relay_bridge.validate_loopback_base_url("http://127.0.0.1:8765/") == "http://127.0.0.1:8765"
    assert relay_bridge.validate_loopback_base_url("http://localhost:8765") == "http://localhost:8765"
    assert relay_bridge.validate_loopback_base_url("http://[::1]:8765") == "http://[::1]:8765"

    for bad_url in [
        "http://192.168.1.10:8765",
        "http://10.0.0.5:8765",
        "http://example.com:8765",
        "ftp://127.0.0.1:8765",
        "http://0.0.0.0:8765",
    ]:
        with pytest.raises(ValueError):
            relay_bridge.validate_loopback_base_url(bad_url)


def test_forward_from_inbox_dedup_special_chars_and_already_answered(tmp_path):
    app, client, cfg_path, audit_path, server_token, relay_token = _make_app_and_client(tmp_path)
    state_file = tmp_path / "audit" / "relay_bridge_state.json"
    adapter = _make_testclient_http_adapter(client)
    parser = relay_bridge.build_parser()

    tricky_cmd = (
        'powershell -Command "Write-Host \'quotes & `backticks` $env:USER %PATH% 中文測試\'"\n'
        "git status --short"
    )
    approval_id = "legacy:antigravity:req-inbox-001"
    answered_id = "legacy:codex:req-already-answered"

    mock_inbox_payload = {
        "items": [
            {
                "id": "msg_1",
                "state": "open",
                "dispatchId": "ctx_dispatch_inbox_1",
                "taskId": "task_alpha",
                "handle": "orca_session_id:worker-1",
                "body": "Worker needs approval\nTask: Deploy Desk Console APK",
                "createdAt": "2027-01-02T05:00:00Z",
                "payload": {
                    "approval": {
                        "approvalId": approval_id,
                        "summary": {
                            "title": "Run tricky command",
                            "detail": tricky_cmd,
                            "reason": "Need sandbox bypass for adb",
                        },
                    }
                },
            },
            {
                "id": "msg_2",
                "state": "answered",
                "dispatchId": "ctx_dispatch_answered",
                "taskId": "task_beta",
                "handle": "orca_session_id:worker-2",
                "body": "Task: Already Handled",
                "createdAt": "2027-01-02T05:01:00Z",
                "payload": {
                    "approval": {
                        "approvalId": answered_id,
                        "summary": {
                            "title": "Edit config file",
                            "detail": "edit_file shared/protocol.md",
                            "reason": "Already handled on PC",
                        },
                    }
                },
            },
        ]
    }

    seen_cmds: list[list[str]] = []

    def fake_inbox_runner(cmd, **kwargs):
        seen_cmds.append(list(cmd))
        assert kwargs.get("shell") is False
        assert kwargs.get("encoding") == "utf-8"
        return subprocess.CompletedProcess(cmd, 0, json.dumps(mock_inbox_payload), "")

    # 1. Forward open inbox item -> succeeds, preserves tricky chars, infers agent="antigravity"
    args_open = parser.parse_args(
        [
            "forward",
            "--config",
            str(cfg_path),
            "--state-file",
            str(state_file),
            "--from-inbox",
            "--approval-id",
            approval_id,
            "--inbox-limit",
            "50",
        ]
    )
    with client.websocket_connect("/ws") as ws:
        ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.8"})
        assert ws.receive_json()["type"] == "welcome"
        assert ws.receive_json()["type"] == "agy_usage"

        code, out = relay_bridge.cmd_forward(
            args_open,
            http_request=adapter,
            inbox_runner=fake_inbox_runner,
        )
        assert code == 0
        assert out["ok"] is True
        assert out["deduped"] is False
        assert out["approval_id"] == approval_id
        assert out["dispatch_id"] == "ctx_dispatch_inbox_1"
        assert out["notified_clients"] == 1
        assert len(seen_cmds) == 1
        assert Path(seen_cmds[0][0]).stem.lower() == "orca"
        assert seen_cmds[0][1:] == ["orchestration", "inbox", "--full", "--json", "--limit", "50"]

        ws_req = ws.receive_json()
        assert ws_req["type"] == "approval_request"
        assert ws_req["approval_ref"] == out["approval_ref"]
        assert ws_req["agent"] == "antigravity"
        assert ws_req["session_label"] == "Deploy Desk Console APK"
        assert ws_req["kind"] == "command"
        assert tricky_cmd in ws_req["full_content"]
        assert "Need sandbox bypass for adb" in ws_req["full_content"]
        assert approval_id not in json.dumps(ws_req)
        assert relay_token not in json.dumps(ws_req)
        assert server_token not in json.dumps(ws_req)

        # 2. Second forward with same approval_id -> deduped, NO second POST and NO second WS push!
        code_dup, out_dup = relay_bridge.cmd_forward(
            args_open,
            http_request=adapter,
            inbox_runner=fake_inbox_runner,
        )
        assert code_dup == 0
        assert out_dup == {
            "ok": True,
            "deduped": True,
            "approval_id": approval_id,
            "approval_ref": out["approval_ref"],
            "dispatch_id": "ctx_dispatch_inbox_1",
            "status": "forwarded",
        }
        ws.send_json({"type": "ping", "timestamp": 7})
        assert ws.receive_json() == {"type": "pong", "timestamp": 7}

        # 3. Inbox item already answered -> skipped, NO POST and NO WS push!
        args_answered = parser.parse_args(
            [
                "forward",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--from-inbox",
                "--approval-id",
                answered_id,
            ]
        )
        code_ans, out_ans = relay_bridge.cmd_forward(
            args_answered,
            http_request=adapter,
            inbox_runner=fake_inbox_runner,
        )
        assert code_ans == 0
        assert out_ans["ok"] is True
        assert out_ans["skipped"] is True
        assert out_ans["reason"] == "already_answered"
        assert out_ans["approval_id"] == answered_id

        ws.send_json({"type": "ping", "timestamp": 8})
        assert ws.receive_json() == {"type": "pong", "timestamp": 8}

    # Verify zero secret leakage in state file & audit log, and local-only approval_id recorded
    raw_state = state_file.read_text(encoding="utf-8")
    assert relay_token not in raw_state
    assert server_token not in raw_state
    assert approval_id in raw_state
    assert answered_id not in raw_state

    raw_audit = audit_path.read_text(encoding="utf-8")
    assert approval_id in raw_audit
    assert relay_token not in raw_audit
    assert server_token not in raw_audit


def test_forward_from_inbox_real_orca_json_string_payload_and_sequence_ordering(tmp_path):
    """Regression test for real `orca orchestration inbox --full --json` result.messages + stringified payload."""
    _, client, cfg_path, audit_path, server_token, relay_token = _make_app_and_client(tmp_path)
    state_file = tmp_path / "audit" / "relay_bridge_state.json"
    adapter = _make_testclient_http_adapter(client)
    parser = relay_bridge.build_parser()

    answered_pair_id = (
        "legacy:antigravity:9382f5d6-3ae2-4daa-b33c-1d9e6156c7ee:"
        "request%3Ag%3Ab1468756-0d77-4d9d-b9db-58bdbf79f1e0%3Asession%252Frequest_permission%253A%25221%2522"
    )
    open_only_id = "legacy:antigravity:open-only-777:request%3Aperm%3A2"

    real_inbox_json = {
        "id": "req_real_inbox_01",
        "ok": True,
        "result": {
            "messages": [
                # Newer message (sequence 230) marks answered for answered_pair_id (newest-to-oldest order)
                {
                    "id": "msg_stop_230",
                    "run_id": "run_abc",
                    "type": "escalation",
                    "subject": "Worker permission answered",
                    "body": 'Worker antigravity answered permission while running task "Smoke Test" (task_smoke): done',
                    "payload": json.dumps(
                        {
                            "taskId": "task_smoke",
                            "dispatchId": "ctx_smoke_disp",
                            "handle": "orca_session_id:worker-smoke",
                            "stopReason": "needs-input",
                            "approval": {
                                "v": 1,
                                "approvalId": answered_pair_id,
                                "state": "answered",
                                "worker": {
                                    "handle": "orca_session_id:worker-smoke",
                                    "dispatchId": "ctx_smoke_disp",
                                    "taskId": "task_smoke",
                                },
                                "summary": {
                                    "title": "Run pytest outside sandbox",
                                    "detail": None,
                                    "reason": None,
                                },
                                "allowedActions": ["allow", "deny"],
                            },
                        },
                        ensure_ascii=False,
                    ),
                    "sequence": 230,
                },
                # Older message (sequence 229) for the same approvalId still had state: "open"
                {
                    "id": "msg_stop_229",
                    "run_id": "run_abc",
                    "type": "escalation",
                    "subject": "Worker is waiting for permission",
                    "body": 'Worker antigravity is waiting for permission while running task "Smoke Test" (task_smoke): Run pytest outside sandbox',
                    "payload": json.dumps(
                        {
                            "taskId": "task_smoke",
                            "dispatchId": "ctx_smoke_disp",
                            "handle": "orca_session_id:worker-smoke",
                            "stopReason": "needs-input",
                            "approval": {
                                "v": 1,
                                "approvalId": answered_pair_id,
                                "state": "open",
                                "worker": {
                                    "handle": "orca_session_id:worker-smoke",
                                    "dispatchId": "ctx_smoke_disp",
                                    "taskId": "task_smoke",
                                },
                                "summary": {
                                    "title": "Run pytest outside sandbox",
                                    "detail": None,
                                    "reason": None,
                                },
                                "allowedActions": ["allow", "deny"],
                            },
                        },
                        ensure_ascii=False,
                    ),
                    "sequence": 229,
                },
                # Open-only message with stringified payload and null detail/reason
                {
                    "id": "msg_stop_228",
                    "run_id": "run_abc",
                    "type": "escalation",
                    "subject": "Worker is waiting for permission",
                    "body": 'Worker antigravity is waiting for permission while running task "Build APK" (task_apk): Execute gradle assemble',
                    "payload": json.dumps(
                        {
                            "taskId": "task_apk",
                            "dispatchId": "ctx_apk_disp",
                            "handle": "orca_session_id:worker-apk",
                            "stopReason": "needs-input",
                            "approval": {
                                "v": 1,
                                "approvalId": open_only_id,
                                "state": "open",
                                "worker": {
                                    "handle": "orca_session_id:worker-apk",
                                    "dispatchId": "ctx_apk_disp",
                                    "taskId": "task_apk",
                                },
                                "summary": {
                                    "title": "Execute gradle assemble",
                                    "detail": None,
                                    "reason": None,
                                },
                                "allowedActions": ["allow", "deny"],
                            },
                        },
                        ensure_ascii=False,
                    ),
                    "sequence": 228,
                },
            ],
            "count": 3,
        },
    }

    seen_cmds: list[list[str]] = []

    def fake_runner(cmd, **kwargs):
        seen_cmds.append(list(cmd))
        assert kwargs.get("shell") is False
        return subprocess.CompletedProcess(cmd, 0, json.dumps(real_inbox_json), "")

    fake_which = lambda name: "C:\\Tools\\orca.cmd" if name == "orca" else None

    with client.websocket_connect("/ws") as ws:
        ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.8"})
        assert ws.receive_json()["type"] == "welcome"
        assert ws.receive_json()["type"] == "agy_usage"

        # 1. Dual open+answered messages -> must detect newer state == "answered" and skip without pushing!
        args_pair = parser.parse_args(
            [
                "forward",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--from-inbox",
                "--approval-id",
                answered_pair_id,
            ]
        )
        code_pair, out_pair = relay_bridge.cmd_forward(
            args_pair,
            http_request=adapter,
            inbox_runner=fake_runner,
            which_fn=fake_which,
        )
        assert code_pair == 0
        assert out_pair == {
            "ok": True,
            "skipped": True,
            "reason": "already_answered",
            "approval_id": answered_pair_id,
            "dispatch_id": "ctx_smoke_disp",
        }
        assert seen_cmds[0][0] == "C:\\Tools\\orca.cmd"

        # Verify nothing was pushed over WS
        ws.send_json({"type": "ping", "timestamp": 11})
        assert ws.receive_json() == {"type": "pong", "timestamp": 11}

        # 2. Open-only stringified payload with null detail/reason -> forwards properly!
        args_open = parser.parse_args(
            [
                "forward",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--from-inbox",
                "--approval-id",
                open_only_id,
            ]
        )
        code_open, out_open = relay_bridge.cmd_forward(
            args_open,
            http_request=adapter,
            inbox_runner=fake_runner,
            which_fn=fake_which,
        )
        assert code_open == 0
        assert out_open["ok"] is True
        assert out_open["deduped"] is False
        assert out_open["dispatch_id"] == "ctx_apk_disp"

        ws_req = ws.receive_json()
        assert ws_req["type"] == "approval_request"
        assert ws_req["approval_ref"] == out_open["approval_ref"]
        assert ws_req["agent"] == "antigravity"
        assert ws_req["session_label"] == "Build APK"
        assert ws_req["title"] == "Execute gradle assemble"
        assert ws_req["full_content"] == "Execute gradle assemble"
        assert ws_req["content_complete"] is True
        assert ws_req["allowed_actions"] == ["allow", "deny"]
        assert out_open["content_complete"] is True
        assert out_open["allowed_actions"] == ["allow", "deny"]
        assert open_only_id not in json.dumps(ws_req)

    assert open_only_id in audit_path.read_text(encoding="utf-8")
    assert answered_pair_id not in audit_path.read_text(encoding="utf-8")


def test_forward_reuses_watcher_existing_record_for_pending_and_deny_requested(tmp_path):
    """Verify relay_bridge forward surfaces reused_existing and live server status (pending / deny_requested)."""
    app, client, cfg_path, _, server_token, _ = _make_app_and_client(tmp_path)
    state_file = tmp_path / "audit" / "relay_bridge_state.json"
    adapter = _make_testclient_http_adapter(client)
    parser = relay_bridge.build_parser()

    store = app.state.approval_store
    id_pending = "legacy:antigravity:watcher-first-pending"
    id_denied = "legacy:antigravity:watcher-first-deny-requested"

    # Simulate OrcaInboxWatcher having already created both approvals in pc-agent store
    created_p = store.create_approval(
        source="orca_worker",
        agent="antigravity",
        session_label="Watcher Task",
        dispatch_ref="ctx_w1",
        source_approval_id=id_pending,
        kind="command",
        title="Run build",
        full_content="pytest",
        content_complete=True,
    )
    created_d = store.create_approval(
        source="orca_worker",
        agent="antigravity",
        session_label="Watcher Task",
        dispatch_ref="ctx_w2",
        source_approval_id=id_denied,
        kind="command",
        title="Run risky cmd",
        full_content="rm -rf dist",
        content_complete=True,
    )
    # User already pressed Deny on phone before coordinator ran forward!
    store.handle_decision(
        approval_ref=created_d.record.approval_ref,
        decision="deny",
        content_sha256=created_d.record.content_sha256,
        client_ip="192.168.1.33",
        reason="Denied from desk-console",
    )

    with client.websocket_connect("/ws") as ws:
        ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.8"})
        assert ws.receive_json()["type"] == "welcome"
        assert ws.receive_json()["type"] == "agy_usage"
        # Consume initial pending replay for id_pending
        assert ws.receive_json()["approval_ref"] == created_p.record.approval_ref

        # 1. Forward for id_pending -> deduped=False, reused_existing=True, status="pending", notified_clients=0
        args_p = parser.parse_args(
            [
                "forward",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--approval-id",
                id_pending,
                "--dispatch",
                "ctx_w1",
                "--title",
                "Run build",
                "--detail",
                "pytest",
            ]
        )
        code_p, out_p = relay_bridge.cmd_forward(args_p, http_request=adapter)
        assert code_p == 0
        assert out_p["ok"] is True
        assert out_p["deduped"] is False
        assert out_p["reused_existing"] is True
        assert out_p["status"] == "pending"
        assert out_p["notified_clients"] == 0
        assert out_p["approval_ref"] == created_p.record.approval_ref

        # 2. Forward for id_denied -> deduped=False, reused_existing=True, status="deny_requested", notified_clients=0
        args_d = parser.parse_args(
            [
                "forward",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--approval-id",
                id_denied,
                "--dispatch",
                "ctx_w2",
                "--title",
                "Run risky cmd",
                "--detail",
                "rm -rf dist",
            ]
        )
        code_d, out_d = relay_bridge.cmd_forward(args_d, http_request=adapter)
        assert code_d == 0
        assert out_d["ok"] is True
        assert out_d["deduped"] is False
        assert out_d["reused_existing"] is True
        assert out_d["status"] == "deny_requested"
        assert out_d["notified_clients"] == 0
        assert out_d["approval_ref"] == created_d.record.approval_ref

        # Verify no duplicate WS pushes occurred
        ws.send_json({"type": "ping", "timestamp": 77})
        assert ws.receive_json() == {"type": "pong", "timestamp": 77}

    saved = json.loads(state_file.read_text(encoding="utf-8"))
    assert saved["entries"][id_pending]["approval_ref"] == created_p.record.approval_ref
    assert saved["entries"][id_pending]["status"] == "forwarded"
    assert saved["entries"][id_denied]["approval_ref"] == created_d.record.approval_ref
    assert saved["entries"][id_denied]["status"] == "deny_requested"


def test_forward_direct_mode_payload_file_and_kind_detection(tmp_path):
    _, client, cfg_path, _, server_token, relay_token = _make_app_and_client(tmp_path)
    state_file = tmp_path / "audit" / "relay_bridge_state.json"
    adapter = _make_testclient_http_adapter(client)
    parser = relay_bridge.build_parser()

    payload_file = tmp_path / "escalation.json"
    payload_file.write_text(
        json.dumps(
            {
                "approval_id": "legacy:claude:edit-42",
                "dispatch_id": "ctx_edit_42",
                "title": "Apply patch to shared/protocol.md",
                "full_content": 'diff --git a/x b/x\n+"quoted \'line\' with $VAR & %TEMP%"',
                "content_complete": True,
                "ttl_seconds": 45,
            },
            ensure_ascii=False,
        ),
        encoding="utf-8",
    )

    args = parser.parse_args(
        [
            "forward",
            "--config",
            str(cfg_path),
            "--state-file",
            str(state_file),
            "--payload-file",
            str(payload_file),
        ]
    )

    with client.websocket_connect("/ws") as ws:
        ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.8"})
        assert ws.receive_json()["type"] == "welcome"
        assert ws.receive_json()["type"] == "agy_usage"

        code, out = relay_bridge.cmd_forward(args, http_request=adapter)
        assert code == 0
        assert out["ok"] is True
        assert out["deduped"] is False

        ws_req = ws.receive_json()
        assert ws_req["kind"] == "file_edit"
        assert ws_req["agent"] == "claude"
        assert "$VAR & %TEMP%" in ws_req["full_content"]
        assert "legacy:claude:edit-42" not in json.dumps(ws_req)

    assert relay_token not in json.dumps(out)
    assert server_token not in json.dumps(out)


def test_wait_returns_deny_action_on_phone_deny_and_noop_on_pc_resolve(tmp_path):
    app, client, cfg_path, _, server_token, relay_token = _make_app_and_client(tmp_path)
    state_file = tmp_path / "audit" / "relay_bridge_state.json"
    adapter = _make_testclient_http_adapter(client)
    parser = relay_bridge.build_parser()

    with client.websocket_connect("/ws") as ws:
        ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.8"})
        assert ws.receive_json()["type"] == "welcome"
        assert ws.receive_json()["type"] == "agy_usage"

        # Scenario 1: Phone presses Deny -> wait wakes and returns action="deny"
        fwd_args = parser.parse_args(
            [
                "forward",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--approval-id",
                "legacy:antigravity:wait-deny-1",
                "--dispatch",
                "ctx_wait_1",
                "--title",
                "Run risky command",
                "--detail",
                "rm -rf ./build",
            ]
        )
        code, fwd = relay_bridge.cmd_forward(fwd_args, http_request=adapter)
        assert code == 0
        ref1 = fwd["approval_ref"]
        req1 = ws.receive_json()
        sha1 = req1["content_sha256"]

        wait_holder: dict[str, Any] = {}

        def _run_wait():
            w_args = parser.parse_args(
                [
                    "wait",
                    "--config",
                    str(cfg_path),
                    "--state-file",
                    str(state_file),
                    "--approval-id",
                    "legacy:antigravity:wait-deny-1",
                    "--poll-timeout",
                    "5",
                    "--max-wait",
                    "10",
                ]
            )
            c, o = relay_bridge.cmd_wait(w_args, http_request=adapter)
            wait_holder["code"] = c
            wait_holder["out"] = o

        t = threading.Thread(target=_run_wait)
        t.start()
        time.sleep(0.08)

        ws.send_json(
            {
                "type": "approval_decision",
                "request_id": "req-phone-deny",
                "approval_ref": ref1,
                "decision": "deny",
                "content_sha256": sha1,
                "reason": "Denied from desk-console",
            }
        )
        assert ws.receive_json()["outcome"] == "deny_requested"

        t.join(timeout=5.0)
        assert not t.is_alive()
        assert wait_holder["code"] == 0
        assert wait_holder["out"] == {
            "ok": True,
            "action": "deny",
            "approval_ref": ref1,
            "approval_id": "legacy:antigravity:wait-deny-1",
            "dispatch_id": "ctx_wait_1",
            "reason": "Denied from desk-console",
        }
        state_after_wait = json.loads(state_file.read_text(encoding="utf-8"))
        assert state_after_wait["entries"]["legacy:antigravity:wait-deny-1"]["status"] == "deny_requested"

        # Scenario 2: PC answers first (already_resolved) -> wait returns action="noop"
        fwd_args2 = parser.parse_args(
            [
                "forward",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--approval-id",
                "legacy:antigravity:wait-pc-2",
                "--dispatch",
                "ctx_wait_2",
                "--title",
                "PC answered first",
                "--detail",
                "echo hi",
            ]
        )
        code2, fwd2 = relay_bridge.cmd_forward(fwd_args2, http_request=adapter)
        assert code2 == 0
        ref2 = fwd2["approval_ref"]
        assert ws.receive_json()["type"] == "approval_request"

        client.post(
            f"/api/approvals/{ref2}/resolved",
            json={"outcome": "already_resolved"},
            headers={"X-Relay-Token": relay_token},
        )
        assert ws.receive_json()["outcome"] == "already_resolved"

        w_args2 = parser.parse_args(
            [
                "wait",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--approval-ref",
                ref2,
                "--poll-timeout",
                "2",
                "--max-wait",
                "5",
            ]
        )
        code_noop, out_noop = relay_bridge.cmd_wait(w_args2, http_request=adapter)
        assert code_noop == 0
        assert out_noop == {
            "ok": True,
            "action": "noop",
            "status": "already_resolved",
            "outcome": "already_resolved",
            "approval_ref": ref2,
            "approval_id": "legacy:antigravity:wait-pc-2",
            "dispatch_id": "ctx_wait_2",
        }


def test_wait_timeout_and_exception_call_delivery_failed_and_never_hang(tmp_path):
    _, client, cfg_path, _, server_token, relay_token = _make_app_and_client(tmp_path)
    state_file = tmp_path / "audit" / "relay_bridge_state.json"
    adapter = _make_testclient_http_adapter(client)
    parser = relay_bridge.build_parser()

    with client.websocket_connect("/ws") as ws:
        ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.8"})
        assert ws.receive_json()["type"] == "welcome"
        assert ws.receive_json()["type"] == "agy_usage"

        # Case 1: max-wait exceeded while still pending -> auto calls /resolved(delivery_failed)
        fwd_args = parser.parse_args(
            [
                "forward",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--approval-id",
                "legacy:antigravity:wait-timeout-1",
                "--dispatch",
                "ctx_timeout_1",
                "--title",
                "Slow approval",
                "--detail",
                "echo slow",
            ]
        )
        code, fwd = relay_bridge.cmd_forward(fwd_args, http_request=adapter)
        assert code == 0
        ref1 = fwd["approval_ref"]
        assert ws.receive_json()["type"] == "approval_request"

        w_args = parser.parse_args(
            [
                "wait",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--approval-id",
                "legacy:antigravity:wait-timeout-1",
                "--poll-timeout",
                "0.15",
                "--max-wait",
                "0.25",
            ]
        )
        t0 = time.monotonic()
        w_code, w_out = relay_bridge.cmd_wait(w_args, http_request=adapter)
        elapsed = time.monotonic() - t0
        assert elapsed < 3.0
        assert w_code == 2
        assert w_out["ok"] is False
        assert w_out["action"] == "fallback_pc"
        assert w_out["approval_ref"] == ref1

        # Server transitioned to delivery_failed and broadcast approval_resolved(delivery_failed)
        resolved_msg = ws.receive_json()
        assert resolved_msg["type"] == "approval_resolved"
        assert resolved_msg["approval_ref"] == ref1
        assert resolved_msg["outcome"] == "delivery_failed"
        assert resolved_msg["message"] == relay_bridge.WAIT_FALLBACK_MESSAGE

        # Case 2: HTTP exception during wait -> best-effort calls /resolved(delivery_failed), redacts secrets
        fwd_args2 = parser.parse_args(
            [
                "forward",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--approval-id",
                "legacy:antigravity:wait-err-2",
                "--dispatch",
                "ctx_err_2",
                "--title",
                "Flaky wait",
                "--detail",
                "echo err",
            ]
        )
        code2, fwd2 = relay_bridge.cmd_forward(fwd_args2, http_request=adapter)
        assert code2 == 0
        ref2 = fwd2["approval_ref"]
        assert ws.receive_json()["type"] == "approval_request"

        def flaky_http(method, url, *, relay_token, payload=None, timeout=15.0):
            if method == "GET":
                raise RuntimeError(f"Connection dropped with secret {relay_token}")
            return adapter(method, url, relay_token=relay_token, payload=payload, timeout=timeout)

        w_args2 = parser.parse_args(
            [
                "wait",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--approval-id",
                "legacy:antigravity:wait-err-2",
                "--poll-timeout",
                "1",
                "--max-wait",
                "5",
            ]
        )
        w_code2, w_out2 = relay_bridge.cmd_wait(w_args2, http_request=flaky_http)
        assert w_code2 == 2
        assert w_out2["ok"] is False
        assert w_out2["action"] == "fallback_pc"
        assert relay_token not in json.dumps(w_out2)
        assert "[REDACTED]" in w_out2["error"]

        resolved_msg2 = ws.receive_json()
        assert resolved_msg2["approval_ref"] == ref2
        assert resolved_msg2["outcome"] == "delivery_failed"

        # Case 3: KeyboardInterrupt during wait -> best-effort calls /resolved(delivery_failed), exits 2
        fwd_args3 = parser.parse_args(
            [
                "forward",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--approval-id",
                "legacy:antigravity:wait-kb-3",
                "--dispatch",
                "ctx_kb_3",
                "--title",
                "Interrupted wait",
                "--detail",
                "echo kb",
            ]
        )
        code3, fwd3 = relay_bridge.cmd_forward(fwd_args3, http_request=adapter)
        assert code3 == 0
        ref3 = fwd3["approval_ref"]
        assert ws.receive_json()["type"] == "approval_request"

        def interrupt_http(method, url, *, relay_token, payload=None, timeout=15.0):
            if method == "GET":
                raise KeyboardInterrupt()
            return adapter(method, url, relay_token=relay_token, payload=payload, timeout=timeout)

        w_args3 = parser.parse_args(
            [
                "wait",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--approval-id",
                "legacy:antigravity:wait-kb-3",
                "--poll-timeout",
                "1",
                "--max-wait",
                "5",
            ]
        )
        w_code3, w_out3 = relay_bridge.cmd_wait(w_args3, http_request=interrupt_http)
        assert w_code3 == 2
        assert w_out3["ok"] is False
        assert w_out3["action"] == "fallback_pc"
        resolved_msg3 = ws.receive_json()
        assert resolved_msg3["approval_ref"] == ref3
        assert resolved_msg3["outcome"] == "delivery_failed"


def test_resolve_outcomes_conflict_ignored_and_not_forwarded(tmp_path):
    _, client, cfg_path, _, _, relay_token = _make_app_and_client(tmp_path)
    state_file = tmp_path / "audit" / "relay_bridge_state.json"
    adapter = _make_testclient_http_adapter(client)
    parser = relay_bridge.build_parser()

    # 1. Unknown approval-id -> skipped (not_forwarded), exit 0
    r_skip_args = parser.parse_args(
        [
            "resolve",
            "--config",
            str(cfg_path),
            "--state-file",
            str(state_file),
            "--approval-id",
            "legacy:antigravity:never-forwarded",
            "--outcome",
            "already_resolved",
        ]
    )
    code_skip, out_skip = relay_bridge.cmd_resolve(r_skip_args, http_request=adapter)
    assert code_skip == 0
    assert out_skip == {
        "ok": True,
        "skipped": True,
        "reason": "not_forwarded",
        "approval_id": "legacy:antigravity:never-forwarded",
    }

    # 2. Forward -> resolve denied -> resolve delivery_failed (409 conflict ignored gracefully, exit 0)
    fwd_args = parser.parse_args(
        [
            "forward",
            "--config",
            str(cfg_path),
            "--state-file",
            str(state_file),
            "--approval-id",
            "legacy:antigravity:res-1",
            "--dispatch",
            "ctx_res_1",
            "--title",
            "Resolve test",
            "--detail",
            "echo resolve",
        ]
    )
    code_fwd, out_fwd = relay_bridge.cmd_forward(fwd_args, http_request=adapter)
    assert code_fwd == 0
    ref1 = out_fwd["approval_ref"]

    res_denied_args = parser.parse_args(
        [
            "resolve",
            "--config",
            str(cfg_path),
            "--state-file",
            str(state_file),
            "--approval-id",
            "legacy:antigravity:res-1",
            "--outcome",
            "denied",
            "--message",
            "Denied via coordinator",
        ]
    )
    code_den, out_den = relay_bridge.cmd_resolve(res_denied_args, http_request=adapter)
    assert code_den == 0
    assert out_den["ok"] is True
    assert out_den["outcome"] == "denied"
    assert out_den["idempotent"] is False

    # Conflicting outcome returns 409 from server -> bridge ignores conflict cleanly and exits 0
    res_conflict_args = parser.parse_args(
        [
            "resolve",
            "--config",
            str(cfg_path),
            "--state-file",
            str(state_file),
            "--approval-ref",
            ref1,
            "--outcome",
            "delivery_failed",
        ]
    )
    code_conf, out_conf = relay_bridge.cmd_resolve(res_conflict_args, http_request=adapter)
    assert code_conf == 0
    assert out_conf["ok"] is True
    assert out_conf["conflict_ignored"] is True
    assert relay_token not in json.dumps(out_conf)

    # Server state remained locked at "denied"
    server_status = client.get(f"/api/approvals/{ref1}", headers={"X-Relay-Token": relay_token}).json()
    assert server_status["status"] == "denied"


def test_state_file_prunes_terminal_entries_older_than_24_hours(tmp_path):
    state_file = tmp_path / "audit" / "relay_bridge_state.json"
    now_epoch = 2_000_000_000.0
    relay_bridge.save_state(
        state_file,
        {
            "version": 1,
            "entries": {
                "old_terminal": {
                    "approval_id": "old_terminal",
                    "approval_ref": "a" * 32,
                    "dispatch_id": "ctx_old",
                    "status": "denied",
                    "updated_epoch": now_epoch - (25 * 3600),
                },
                "recent_terminal": {
                    "approval_id": "recent_terminal",
                    "approval_ref": "b" * 32,
                    "dispatch_id": "ctx_recent",
                    "status": "denied",
                    "updated_epoch": now_epoch - (2 * 3600),
                },
                "old_active": {
                    "approval_id": "old_active",
                    "approval_ref": "c" * 32,
                    "dispatch_id": "ctx_active",
                    "status": "forwarded",
                    "updated_epoch": now_epoch - (30 * 3600),
                },
            },
        },
        now_epoch=now_epoch,
    )
    loaded = relay_bridge.load_state(state_file, now_epoch=now_epoch)
    assert "old_terminal" not in loaded["entries"]
    assert "recent_terminal" in loaded["entries"]
    assert "old_active" in loaded["entries"]


def test_cli_subprocess_e2e_against_real_local_http_server_zero_token_leak(tmp_path):
    port = _find_free_port()
    cfg_path, server_token, relay_token = _write_bridge_config(tmp_path, port=port)
    state_file = tmp_path / "audit" / "relay_bridge_state.json"
    audit_path = tmp_path / "audit" / "approvals.jsonl"

    usage = AgyUsageCache(fetch=lambda: [], time_fn=time.monotonic)
    usage.fetch_now()
    cfg = yaml.safe_load(cfg_path.read_text(encoding="utf-8"))
    cfg["_config_path"] = str(cfg_path)
    app = create_app(
        cfg,
        metrics_interval=10.0,
        ai_sessions_interval=10.0,
        agy_usage_cache=usage,
        audit_log_path=audit_path,
    )

    server = uvicorn.Server(uvicorn.Config(app, host="127.0.0.1", port=port, log_level="error"))
    server_thread = threading.Thread(target=server.run, daemon=True)
    server_thread.start()

    # Wait until uvicorn is listening
    for _ in range(50):
        if server.started:
            break
        time.sleep(0.05)
    assert server.started

    script_path = Path(__file__).resolve().with_name("relay_bridge.py")

    try:
        # 1. forward via CLI subprocess
        fwd_proc = subprocess.run(
            [
                sys.executable,
                str(script_path),
                "forward",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--approval-id",
                "legacy:antigravity:e2e-cli-1",
                "--dispatch",
                "ctx_e2e_cli_1",
                "--title",
                "Run E2E CLI test",
                "--detail",
                'echo "hello \'world\'" && dir',
            ],
            capture_output=True,
            text=True,
            encoding="utf-8",
            timeout=15,
            shell=False,
        )
        assert fwd_proc.returncode == 0, fwd_proc.stderr
        assert relay_token not in fwd_proc.stdout
        assert server_token not in fwd_proc.stdout
        assert relay_token not in fwd_proc.stderr
        assert server_token not in fwd_proc.stderr
        fwd_json = json.loads(fwd_proc.stdout)
        assert fwd_json["ok"] is True
        assert fwd_json["deduped"] is False
        ref = fwd_json["approval_ref"]

        # Simulate phone denying via in-memory store -> enters deny_requested
        rec, _ = app.state.approval_store.get_record(ref)
        assert rec is not None
        dec = app.state.approval_store.handle_decision(
            approval_ref=ref,
            decision="deny",
            content_sha256=rec.content_sha256,
            client_ip="192.168.1.44",
            reason="Denied from desk-console",
        )
        assert dec.outcome == "deny_requested"

        # 2. wait via CLI subprocess -> returns action="deny" immediately
        wait_proc = subprocess.run(
            [
                sys.executable,
                str(script_path),
                "wait",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--approval-id",
                "legacy:antigravity:e2e-cli-1",
                "--poll-timeout",
                "5",
                "--max-wait",
                "10",
            ],
            capture_output=True,
            text=True,
            encoding="utf-8",
            timeout=15,
            shell=False,
        )
        assert wait_proc.returncode == 0, wait_proc.stderr
        assert relay_token not in wait_proc.stdout
        assert server_token not in wait_proc.stdout
        wait_json = json.loads(wait_proc.stdout)
        assert wait_json["ok"] is True
        assert wait_json["action"] == "deny"
        assert wait_json["approval_ref"] == ref

        # 3. resolve via CLI subprocess -> marks terminal denied
        res_proc = subprocess.run(
            [
                sys.executable,
                str(script_path),
                "resolve",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--approval-id",
                "legacy:antigravity:e2e-cli-1",
                "--outcome",
                "denied",
                "--message",
                "Coordinator executed real orca deny",
            ],
            capture_output=True,
            text=True,
            encoding="utf-8",
            timeout=15,
            shell=False,
        )
        assert res_proc.returncode == 0, res_proc.stderr
        assert relay_token not in res_proc.stdout
        assert server_token not in res_proc.stdout
        res_json = json.loads(res_proc.stdout)
        assert res_json["ok"] is True
        assert res_json["outcome"] == "denied"

        # State file contains zero tokens
        raw_state = state_file.read_text(encoding="utf-8")
        assert relay_token not in raw_state
        assert server_token not in raw_state
        parsed_state = json.loads(raw_state)
        assert parsed_state["entries"]["legacy:antigravity:e2e-cli-1"]["status"] == "denied"
    finally:
        server.should_exit = True
        server_thread.join(timeout=5.0)


def test_bridge_forward_wait_resolve_allow_flow_and_truncated_file_edit_lock(tmp_path):
    app, client, cfg_path, _, server_token, relay_token = _make_app_and_client(tmp_path)
    state_file = tmp_path / "audit" / "relay_bridge_state.json"
    adapter = _make_testclient_http_adapter(client)
    parser = relay_bridge.build_parser()

    with client.websocket_connect("/ws") as ws:
        ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.9"})
        assert ws.receive_json()["type"] == "welcome"
        assert ws.receive_json()["type"] == "agy_usage"

        # 1. Eligible command -> forward exposes content_complete=True & allowed_actions=["allow", "deny"]
        fwd_args = parser.parse_args(
            [
                "forward",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--approval-id",
                "legacy:antigravity:allow-e2e-1",
                "--dispatch",
                "ctx_allow_1",
                "--title",
                "Run pytest",
                "--detail",
                "pytest -q",
            ]
        )
        code, out_fwd = relay_bridge.cmd_forward(fwd_args, http_request=adapter)
        assert code == 0
        assert out_fwd["content_complete"] is True
        assert out_fwd["allowed_actions"] == ["allow", "deny"]
        ref = out_fwd["approval_ref"]
        req_ws = ws.receive_json()
        sha = req_ws["content_sha256"]

        # Start wait in background thread, then send WS allow
        wait_box: dict[str, Any] = {}

        def _do_wait():
            w_args = parser.parse_args(
                [
                    "wait",
                    "--config",
                    str(cfg_path),
                    "--state-file",
                    str(state_file),
                    "--approval-id",
                    "legacy:antigravity:allow-e2e-1",
                    "--poll-timeout",
                    "5",
                    "--max-wait",
                    "10",
                ]
            )
            c, o = relay_bridge.cmd_wait(w_args, http_request=adapter)
            wait_box["code"] = c
            wait_box["out"] = o

        t = threading.Thread(target=_do_wait)
        t.start()
        time.sleep(0.08)

        ws.send_json(
            {
                "type": "approval_decision",
                "request_id": "req-bridge-allow",
                "approval_ref": ref,
                "decision": "allow",
                "content_sha256": sha,
                "reason": "Allowed from desk-console",
            }
        )
        assert ws.receive_json()["outcome"] == "allow_requested"

        t.join(timeout=5.0)
        assert not t.is_alive()
        assert wait_box["code"] == 0
        assert wait_box["out"] == {
            "ok": True,
            "action": "allow",
            "approval_ref": ref,
            "approval_id": "legacy:antigravity:allow-e2e-1",
            "dispatch_id": "ctx_allow_1",
            "content_complete": True,
            "reason": "Allowed from desk-console",
        }

        # Coordinator runs resolve --outcome allowed
        res_args = parser.parse_args(
            [
                "resolve",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--approval-id",
                "legacy:antigravity:allow-e2e-1",
                "--outcome",
                "allowed",
                "--message",
                "Coordinator executed orca approve",
            ]
        )
        r_code, r_out = relay_bridge.cmd_resolve(res_args, http_request=adapter)
        assert r_code == 0
        assert r_out["ok"] is True
        assert r_out["outcome"] == "allowed"
        assert ws.receive_json()["outcome"] == "allowed"

        # 2. Truncated file_edit diff -> forward reports content_complete=False & allowed_actions=["deny"]
        fwd_trunc = parser.parse_args(
            [
                "forward",
                "--config",
                str(cfg_path),
                "--state-file",
                str(state_file),
                "--approval-id",
                "legacy:antigravity:trunc-diff-2",
                "--dispatch",
                "ctx_trunc_2",
                "--kind",
                "file_edit",
                "--title",
                "Edit huge file",
                "--detail",
                "--- a/big.py\n+++ b/big.py\n@@ -1,5 +1,5 @@\n-old\n+new\n\u2026",
                "--content-complete",
                "true",
            ]
        )
        code_t, out_t = relay_bridge.cmd_forward(fwd_trunc, http_request=adapter)
        assert code_t == 0
        assert out_t["content_complete"] is False
        assert out_t["allowed_actions"] == ["deny"]
        assert ws.receive_json()["allowed_actions"] == ["deny"]

    raw_state = state_file.read_text(encoding="utf-8")
    assert relay_token not in raw_state
    assert server_token not in raw_state
