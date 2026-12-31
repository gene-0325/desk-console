"""Unit and integration tests for Protocol v0.8 Phase A (Deny-Only) approvals."""

from __future__ import annotations

import asyncio
import json
import re
import threading
import time
from pathlib import Path

import pytest
import yaml
from fastapi.testclient import TestClient

from agent import DEFAULT_THEME, create_app, load_config
from agy_usage import AgyUsageCache
from approvals import (
    ALLOW_DISABLED_MESSAGE,
    ApprovalStore,
    compute_content_sha256,
)

EXPECTED_VECTOR_SHA256 = "16229871c2e372109fafb220179abd7ddc9a7512bf5bc365d3e255f07c3b43d1"
REQUIRED_AUDIT_FIELDS = {
    "timestamp",
    "approval_ref",
    "source",
    "agent",
    "dispatch_ref",
    "kind",
    "full_content",
    "content_sha256",
    "decision",
    "outcome",
    "client_ip",
    "error_summary",
}
HEX32_RE = re.compile(r"^[0-9a-f]{32}$")


def _read_audit_entries(audit_path: Path) -> list[dict]:
    if not audit_path.exists():
        return []
    lines = [line for line in audit_path.read_text(encoding="utf-8").splitlines() if line.strip()]
    return [json.loads(line) for line in lines]


def _make_usage() -> AgyUsageCache:
    usage = AgyUsageCache(fetch=lambda: [], time_fn=time.monotonic)
    usage.fetch_now()
    return usage


def _sample_approval_payload(**overrides):
    payload = {
        "source": "orca_worker",
        "agent": "antigravity",
        "session_label": "desk-console",
        "dispatch_ref": "ctx_test_dispatch",
        "kind": "command",
        "title": "Run test: echo",
        "full_content": 'echo "hello:世界"\nline2',
        "content_complete": True,
        "ttl_seconds": 60,
    }
    payload.update(overrides)
    return payload


def _make_test_app(
    tmp_path: Path,
    *,
    server_token: str = "ws-server-secret-token-xyz",
    relay_token: str = "relay-local-secret-token-abc",
    approval_store: ApprovalStore | None = None,
    approval_expiry_interval: float = 1.0,
):
    cfg_path = tmp_path / "config.yaml"
    cfg_path.write_text(
        yaml.safe_dump(
            {
                "server": {"host": "0.0.0.0", "port": 8765, "token": server_token},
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
    loaded = load_config(cfg_path, Path(__file__).with_name("config.example.yaml"))
    audit_path = tmp_path / "audit" / "approvals.jsonl"
    app = create_app(
        loaded,
        metrics_interval=10.0,
        ai_sessions_interval=10.0,
        agy_usage_cache=_make_usage(),
        approval_store=approval_store,
        audit_log_path=audit_path,
        approval_expiry_interval=approval_expiry_interval,
    )
    return app, cfg_path, audit_path, server_token, relay_token


def test_compute_content_sha256_matches_cross_language_vector():
    digest = compute_content_sha256(
        source="orca_worker",
        agent="antigravity",
        session_label="desk-console",
        kind="command",
        title="Run test: echo",
        full_content='echo "hello:世界"\nline2',
    )
    assert digest == EXPECTED_VECTOR_SHA256
    assert len(digest) == 64

    # Length-prefix prevents delimiter/newline collision across adjacent fields.
    d1 = compute_content_sha256("a", "b\n1:c", "d", "command", "t", "x")
    d2 = compute_content_sha256("a", "b", "c\n1:d", "command", "t", "x")
    assert d1 != d2

    # Non-string input raises TypeError.
    with pytest.raises(TypeError):
        compute_content_sha256("orca_worker", "antigravity", "desk", "command", "t", None)  # type: ignore[arg-type]


def test_approval_ref_is_32_hex_random_and_unique(tmp_path):
    store = ApprovalStore(audit_log_path=tmp_path / "audit" / "approvals.jsonl")
    refs = set()
    for i in range(100):
        record, _ = store.create_request(
            source="orca_worker",
            agent="antigravity",
            session_label="desk-console",
            kind="command",
            title=f"Command {i}",
            full_content=f"echo {i}",
            content_complete=True,
        )
        assert HEX32_RE.match(record.approval_ref), f"Invalid ref format: {record.approval_ref}"
        refs.add(record.approval_ref)
    assert len(refs) == 100


def test_load_config_auto_generates_relay_token_and_put_buttons_preserves_approvals(tmp_path):
    cfg_path = tmp_path / "config.yaml"
    cfg_path.write_text(
        yaml.safe_dump(
            {
                "server": {"host": "0.0.0.0", "port": 8765, "token": "existing-ws-token"},
                "theme": {"style": "dark_glass", "accent": "#22C55E"},
                "buttons": [
                    {
                        "id": "site",
                        "label": "Site",
                        "icon": "🌐",
                        "color": "#2563EB",
                        "action": {"type": "url", "target": "https://example.com"},
                    }
                ],
            },
            allow_unicode=True,
            sort_keys=False,
        ),
        encoding="utf-8",
    )

    loaded = load_config(cfg_path, Path(__file__).with_name("config.example.yaml"))
    relay_token = loaded["approvals"]["relay_token"]
    assert isinstance(relay_token, str) and len(relay_token) >= 40
    assert relay_token != "existing-ws-token"

    # Existing server, theme, and buttons preserved on disk alongside generated approvals.relay_token
    on_disk = yaml.safe_load(cfg_path.read_text(encoding="utf-8"))
    assert on_disk["server"]["token"] == "existing-ws-token"
    assert on_disk["theme"] == {"style": "dark_glass", "accent": "#22C55E"}
    assert [b["id"] for b in on_disk["buttons"]] == ["site"]
    assert on_disk["approvals"]["relay_token"] == relay_token

    # Reloading does not regenerate relay_token
    reloaded = load_config(cfg_path, Path(__file__).with_name("config.example.yaml"))
    assert reloaded["approvals"]["relay_token"] == relay_token

    app = create_app(reloaded, agy_usage_cache=_make_usage())
    local = TestClient(app, client=("127.0.0.1", 8100))

    # GET /api/buttons never leaks approvals or relay_token
    r_get = local.get("/api/buttons")
    assert r_get.status_code == 200
    assert relay_token not in r_get.text
    assert "existing-ws-token" not in r_get.text
    assert "approvals" not in r_get.json()

    # PUT /api/buttons preserves approvals block completely and never leaks relay_token
    r_put = local.put(
        "/api/buttons",
        json={
            "buttons": [
                {
                    "id": "updated",
                    "label": "Updated",
                    "icon": "⭐",
                    "color": "#7C3AED",
                    "action": {"type": "url", "target": "https://updated.example.com"},
                }
            ]
        },
    )
    assert r_put.status_code == 200
    assert relay_token not in r_put.text
    assert "approvals" not in r_put.json()

    after_put = yaml.safe_load(cfg_path.read_text(encoding="utf-8"))
    assert after_put["approvals"]["relay_token"] == relay_token
    assert after_put["approvals"]["ttl_seconds"] == 60
    assert after_put["approvals"]["auto_deny_on_timeout"] is False
    assert after_put["server"]["token"] == "existing-ws-token"


def test_relay_api_dual_layer_auth_loopback_and_relay_token(tmp_path):
    app, _, _, server_token, relay_token = _make_test_app(tmp_path)
    local = TestClient(app, client=("127.0.0.1", 8201))
    local_v6 = TestClient(app, client=("::1", 8202))
    remote = TestClient(app, client=("192.168.1.99", 8203))

    body = _sample_approval_payload()

    # Layer 1: non-loopback always gets 403 even with valid relay_token or spoofed X-Forwarded-For
    for headers in [
        {},
        {"X-Relay-Token": relay_token},
        {"Authorization": f"Bearer {relay_token}"},
        {"X-Forwarded-For": "127.0.0.1", "X-Relay-Token": relay_token},
    ]:
        assert remote.post("/api/approvals", json=body, headers=headers).status_code == 403
        assert remote.get("/api/approvals/deadbeef", headers=headers).status_code == 403
        assert (
            remote.post(
                "/api/approvals/deadbeef/resolved",
                json={"outcome": "already_resolved"},
                headers=headers,
            ).status_code
            == 403
        )

    # Layer 2: loopback without token, wrong token, or server.token -> 401
    for bad_headers in [
        {},
        {"X-Relay-Token": "wrong-token"},
        {"X-Relay-Token": server_token},
        {"Authorization": f"Bearer {server_token}"},
        {"Authorization": "Bearer wrong-token"},
        {"Authorization": f"Basic {relay_token}"},
        {"X-Relay-Token": "wrong", "Authorization": f"Bearer {relay_token}"},
    ]:
        assert local.post("/api/approvals", json=body, headers=bad_headers).status_code == 401
        assert local.get("/api/approvals/deadbeef", headers=bad_headers).status_code == 401
        assert (
            local.post(
                "/api/approvals/deadbeef/resolved",
                json={"outcome": "already_resolved"},
                headers=bad_headers,
            ).status_code
            == 401
        )

    # Valid X-Relay-Token -> 200
    r_create_x = local.post("/api/approvals", json=body, headers={"X-Relay-Token": relay_token})
    assert r_create_x.status_code == 200
    assert relay_token not in r_create_x.text
    assert server_token not in r_create_x.text
    data_x = r_create_x.json()
    assert data_x["ok"] is True
    assert HEX32_RE.match(data_x["approval_ref"])
    assert data_x["content_sha256"] == EXPECTED_VECTOR_SHA256

    # Valid Authorization: Bearer <relay_token> on IPv6 loopback -> 200
    r_get_bearer = local_v6.get(
        f"/api/approvals/{data_x['approval_ref']}",
        headers={"Authorization": f"Bearer {relay_token}"},
    )
    assert r_get_bearer.status_code == 200
    assert r_get_bearer.json()["status"] == "pending"

    r_create_bearer = local.post(
        "/api/approvals",
        json=body,
        headers={"Authorization": f"Bearer {relay_token}"},
    )
    assert r_create_bearer.status_code == 200

    # Validation checks on POST /api/approvals (TTL range 30..120, kind, missing fields)
    auth = {"X-Relay-Token": relay_token}
    assert local.post("/api/approvals", json=_sample_approval_payload(ttl_seconds=29), headers=auth).status_code == 400
    assert local.post("/api/approvals", json=_sample_approval_payload(ttl_seconds=121), headers=auth).status_code == 400
    assert local.post("/api/approvals", json=_sample_approval_payload(kind="shell"), headers=auth).status_code == 400
    assert local.post("/api/approvals", json=_sample_approval_payload(content_complete="yes"), headers=auth).status_code == 400
    assert local.get("/api/approvals/nonexistent_ref", headers=auth).status_code == 404
    assert (
        local.post(
            "/api/approvals/nonexistent_ref/resolved",
            json={"outcome": "already_resolved"},
            headers=auth,
        ).status_code
        == 404
    )
    assert (
        local.post(
            f"/api/approvals/{data_x['approval_ref']}/resolved",
            json={"outcome": "allow"},
            headers=auth,
        ).status_code
        == 400
    )

    # Empty/missing relay_token config fails closed with 401
    app_no_relay = create_app(
        {"server": {"token": "ws-tok"}, "buttons": []},
        agy_usage_cache=_make_usage(),
        audit_log_path=tmp_path / "audit_empty" / "approvals.jsonl",
    )
    local_no_relay = TestClient(app_no_relay, client=("127.0.0.1", 8204))
    assert local_no_relay.post("/api/approvals", json=body, headers={"X-Relay-Token": "anything"}).status_code == 401


def test_e2e_ws_approval_deny_duplicate_allow_invalid_hash_and_audit(tmp_path):
    app, _, audit_path, server_token, relay_token = _make_test_app(tmp_path)
    auth = {"X-Relay-Token": relay_token}

    with TestClient(app, client=("127.0.0.1", 8300)) as client:
        with client.websocket_connect("/ws") as ws1, client.websocket_connect("/ws") as ws2:
            for ws in (ws1, ws2):
                ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.8"})
                welcome = ws.receive_json()
                assert welcome["type"] == "welcome"
                assert welcome["protocol_version"] == "0.8"
                assert ws.receive_json()["type"] == "agy_usage"

            # 1. Coordinator registers approval -> both connected phones receive approval_request
            r_post = client.post("/api/approvals", json=_sample_approval_payload(), headers=auth)
            assert r_post.status_code == 200
            created = r_post.json()
            assert created["notified_clients"] == 2
            ref = created["approval_ref"]
            sha = created["content_sha256"]
            assert sha == EXPECTED_VECTOR_SHA256

            for ws in (ws1, ws2):
                req_msg = ws.receive_json()
                assert req_msg["type"] == "approval_request"
                assert req_msg["approval_ref"] == ref
                assert req_msg["allowed_actions"] == ["deny"]
                assert req_msg["content_sha256"] == EXPECTED_VECTOR_SHA256
                assert req_msg["full_content"] == 'echo "hello:世界"\nline2'
                assert req_msg["content_complete"] is True
                assert "server_now" in req_msg
                assert "dispatch_ref" not in req_msg
                assert relay_token not in json.dumps(req_msg)
                assert server_token not in json.dumps(req_msg)

            # 2. Phone sends "allow" -> rejected with allow_disabled, request stays pending!
            ws1.send_json(
                {
                    "type": "approval_decision",
                    "request_id": "req-allow",
                    "approval_ref": ref,
                    "decision": "allow",
                    "content_sha256": sha,
                }
            )
            allow_res = ws1.receive_json()
            assert allow_res == {
                "type": "approval_result",
                "request_id": "req-allow",
                "approval_ref": ref,
                "ok": False,
                "outcome": "allow_disabled",
                "message": ALLOW_DISABLED_MESSAGE,
            }
            assert client.get(f"/api/approvals/{ref}", headers=auth).json()["status"] == "pending"

            # 3. Phone sends wrong content_sha256 -> rejected with invalid_hash, request stays pending!
            ws1.send_json(
                {
                    "type": "approval_decision",
                    "request_id": "req-bad-hash",
                    "approval_ref": ref,
                    "decision": "deny",
                    "content_sha256": "0" * 64,
                }
            )
            bad_hash_res = ws1.receive_json()
            assert bad_hash_res["type"] == "approval_result"
            assert bad_hash_res["request_id"] == "req-bad-hash"
            assert bad_hash_res["ok"] is False
            assert bad_hash_res["outcome"] == "invalid_hash"
            assert client.get(f"/api/approvals/{ref}", headers=auth).json()["status"] == "pending"

            # 4. Phone sends unknown approval_ref -> unknown_ref + audit
            ws1.send_json(
                {
                    "type": "approval_decision",
                    "request_id": "req-unknown",
                    "approval_ref": "ffffffffffffffffffffffffffffffff",
                    "decision": "deny",
                    "content_sha256": sha,
                }
            )
            unknown_res = ws1.receive_json()
            assert unknown_res["ok"] is False
            assert unknown_res["outcome"] == "unknown_ref"

            # 5. Phone sends valid deny -> approval_result(denied) + approval_resolved broadcast to all
            ws1.send_json(
                {
                    "type": "approval_decision",
                    "request_id": "req-deny-1",
                    "approval_ref": ref,
                    "decision": "deny",
                    "content_sha256": sha,
                    "reason": "Denied from desk-console",
                }
            )
            deny_res = ws1.receive_json()
            assert deny_res["type"] == "approval_result"
            assert deny_res["request_id"] == "req-deny-1"
            assert deny_res["approval_ref"] == ref
            assert deny_res["ok"] is True
            assert deny_res["outcome"] == "denied"

            resolved_ws1 = ws1.receive_json()
            resolved_ws2 = ws2.receive_json()
            for resolved_msg in (resolved_ws1, resolved_ws2):
                assert resolved_msg["type"] == "approval_resolved"
                assert resolved_msg["approval_ref"] == ref
                assert resolved_msg["outcome"] == "denied"
                assert resolved_msg["resolved_at"] is not None

            # GET /api/approvals/{ref} reports denied
            status = client.get(f"/api/approvals/{ref}", headers=auth).json()
            assert status["status"] == "denied"
            assert status["decision"] == "deny"
            assert status["outcome"] == "denied"
            assert status["content_sha256"] == sha
            assert status["resolved_at"] is not None

            # 6. Duplicate decision from ws1 AND ws2 -> both rejected with already_resolved + audited
            ws1.send_json(
                {
                    "type": "approval_decision",
                    "request_id": "req-dup-1",
                    "approval_ref": ref,
                    "decision": "deny",
                    "content_sha256": sha,
                }
            )
            dup1 = ws1.receive_json()
            assert dup1["ok"] is False
            assert dup1["outcome"] == "already_resolved"

            ws2.send_json(
                {
                    "type": "approval_decision",
                    "request_id": "req-dup-2",
                    "approval_ref": ref,
                    "decision": "deny",
                    "content_sha256": sha,
                }
            )
            dup2 = ws2.receive_json()
            assert dup2["ok"] is False
            assert dup2["outcome"] == "already_resolved"

            # 7. Coordinator reports delivery_failed via /resolved -> audited + broadcast
            r_resolved = client.post(
                f"/api/approvals/{ref}/resolved",
                json={"outcome": "delivery_failed", "message": "orca CLI failed"},
                headers=auth,
            )
            assert r_resolved.status_code == 200
            assert r_resolved.json()["outcome"] == "delivery_failed"
            assert r_resolved.json()["notified_clients"] == 2
            for ws in (ws1, ws2):
                msg = ws.receive_json()
                assert msg["type"] == "approval_resolved"
                assert msg["approval_ref"] == ref
                assert msg["outcome"] == "delivery_failed"
                assert msg["message"] == "orca CLI failed"

    # Verify audit log integrity & secret redaction
    raw_audit = audit_path.read_text(encoding="utf-8")
    assert server_token not in raw_audit
    assert relay_token not in raw_audit

    entries = _read_audit_entries(audit_path)
    outcomes = [e["outcome"] for e in entries]
    assert outcomes == [
        "pending",
        "allow_disabled",
        "invalid_hash",
        "unknown_ref",
        "denied",
        "already_resolved",
        "already_resolved",
        "delivery_failed",
    ]
    for entry in entries:
        assert set(entry.keys()) == REQUIRED_AUDIT_FIELDS
        assert entry["timestamp"].endswith("Z")
    # Client IP recorded on WS decisions
    assert entries[4]["client_ip"] is not None
    assert entries[4]["decision"] == "deny"
    assert entries[4]["dispatch_ref"] == "ctx_test_dispatch"


def test_late_connecting_ws_client_receives_pending_approvals_only(tmp_path):
    app, _, _, server_token, relay_token = _make_test_app(tmp_path)
    auth = {"X-Relay-Token": relay_token}

    with TestClient(app, client=("127.0.0.1", 8310)) as client:
        r1 = client.post("/api/approvals", json=_sample_approval_payload(title="Pending One"), headers=auth)
        r2 = client.post("/api/approvals", json=_sample_approval_payload(title="Resolved One"), headers=auth)
        ref_pending = r1.json()["approval_ref"]
        ref_resolved = r2.json()["approval_ref"]

        client.post(
            f"/api/approvals/{ref_resolved}/resolved",
            json={"outcome": "already_resolved"},
            headers=auth,
        )

        # Client connects after creation -> receives welcome, agy_usage, and ONLY the pending approval
        with client.websocket_connect("/ws") as ws:
            ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.8"})
            assert ws.receive_json()["type"] == "welcome"
            assert ws.receive_json()["type"] == "agy_usage"
            replayed = ws.receive_json()
            assert replayed["type"] == "approval_request"
            assert replayed["approval_ref"] == ref_pending
            assert replayed["title"] == "Pending One"
            assert replayed["allowed_actions"] == ["deny"]
            assert "server_now" in replayed

            # Confirm no second approval was sent by sending ping and immediately getting pong
            ws.send_json({"type": "ping", "timestamp": 42})
            assert ws.receive_json() == {"type": "pong", "timestamp": 42}


def test_timeout_auto_expiry_broadcast_and_post_expiry_deny_rejection(tmp_path):
    now_mono = [1000.0]
    now_wall = [1_767_182_400.0]
    audit_path = tmp_path / "audit" / "approvals.jsonl"
    store = ApprovalStore(
        audit_log_path=audit_path,
        default_ttl_seconds=60,
        clock=lambda: now_mono[0],
        wall_clock=lambda: now_wall[0],
    )
    app, _, _, server_token, relay_token = _make_test_app(
        tmp_path,
        approval_store=store,
        approval_expiry_interval=0.03,
    )
    auth = {"X-Relay-Token": relay_token}

    with TestClient(app, client=("127.0.0.1", 8320)) as client:
        with client.websocket_connect("/ws") as ws:
            ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.8"})
            assert ws.receive_json()["type"] == "welcome"
            assert ws.receive_json()["type"] == "agy_usage"

            r_post = client.post("/api/approvals", json=_sample_approval_payload(), headers=auth)
            assert r_post.status_code == 200
            ref = r_post.json()["approval_ref"]
            sha = r_post.json()["content_sha256"]
            req_msg = ws.receive_json()
            assert req_msg["type"] == "approval_request"

            # Advance monotonic clock past 60s TTL -> background loop expires and broadcasts approval_resolved(expired)
            now_mono[0] += 61.0
            now_wall[0] += 61.0

            expired_msg = ws.receive_json()
            assert expired_msg["type"] == "approval_resolved"
            assert expired_msg["approval_ref"] == ref
            assert expired_msg["outcome"] == "expired"

            assert client.get(f"/api/approvals/{ref}", headers=auth).json()["status"] == "expired"

            # Sending Deny after expiry is rejected with outcome="expired" and audited
            ws.send_json(
                {
                    "type": "approval_decision",
                    "request_id": "req-late-deny",
                    "approval_ref": ref,
                    "decision": "deny",
                    "content_sha256": sha,
                }
            )
            late_res = ws.receive_json()
            assert late_res["type"] == "approval_result"
            assert late_res["request_id"] == "req-late-deny"
            assert late_res["ok"] is False
            assert late_res["outcome"] == "expired"

    entries = _read_audit_entries(audit_path)
    assert [e["outcome"] for e in entries] == ["pending", "expired", "expired"]
    assert entries[1]["decision"] is None
    assert entries[2]["decision"] == "deny"
    assert entries[2]["client_ip"] is not None


def test_long_poll_wait_wakes_immediately_on_deny(tmp_path):
    store = ApprovalStore(audit_log_path=tmp_path / "audit" / "approvals.jsonl")
    record, _ = store.create_request(
        source="orca_worker",
        agent="antigravity",
        session_label="desk-console",
        kind="command",
        title="Long Poll Test",
        full_content="echo wait",
        content_complete=True,
    )

    async def _run_long_poll():
        started = time.monotonic()

        async def _trigger_deny():
            await asyncio.sleep(0.05)
            store.handle_decision(
                approval_ref=record.approval_ref,
                decision="deny",
                content_sha256=record.content_sha256,
                client_ip="192.168.1.25",
            )

        trigger_task = asyncio.create_task(_trigger_deny())
        resolved_rec, _ = await store.wait_for_resolution(record.approval_ref, timeout=10.0)
        await trigger_task
        elapsed = time.monotonic() - started
        return resolved_rec, elapsed

    resolved_rec, elapsed = asyncio.run(_run_long_poll())
    assert resolved_rec is not None
    assert resolved_rec.status == "denied"
    assert resolved_rec.decision == "deny"
    assert elapsed < 2.0


def test_http_long_poll_endpoint_wakes_on_ws_deny(tmp_path):
    app, _, _, server_token, relay_token = _make_test_app(tmp_path)
    auth = {"X-Relay-Token": relay_token}

    with TestClient(app, client=("127.0.0.1", 8330)) as client:
        with client.websocket_connect("/ws") as ws:
            ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.8"})
            assert ws.receive_json()["type"] == "welcome"
            assert ws.receive_json()["type"] == "agy_usage"

            r_post = client.post("/api/approvals", json=_sample_approval_payload(), headers=auth)
            ref = r_post.json()["approval_ref"]
            sha = r_post.json()["content_sha256"]
            assert ws.receive_json()["type"] == "approval_request"

            poll_result: dict = {}

            def _do_poll():
                t0 = time.monotonic()
                resp = client.get(f"/api/approvals/{ref}?wait=1&timeout=5", headers=auth)
                poll_result["status_code"] = resp.status_code
                poll_result["body"] = resp.json()
                poll_result["elapsed"] = time.monotonic() - t0

            poll_thread = threading.Thread(target=_do_poll)
            poll_thread.start()
            time.sleep(0.08)

            ws.send_json(
                {
                    "type": "approval_decision",
                    "request_id": "req-wake",
                    "approval_ref": ref,
                    "decision": "deny",
                    "content_sha256": sha,
                }
            )
            assert ws.receive_json()["outcome"] == "denied"
            assert ws.receive_json()["type"] == "approval_resolved"

            poll_thread.join(timeout=5.0)
            assert not poll_thread.is_alive()
            assert poll_result["status_code"] == 200
            assert poll_result["body"]["status"] == "denied"
            assert poll_result["body"]["decision"] == "deny"
            assert poll_result["elapsed"] < 2.5


def test_audit_log_redacts_tokens_if_passed_in_error_summary(tmp_path):
    app, _, audit_path, server_token, relay_token = _make_test_app(tmp_path)
    auth = {"X-Relay-Token": relay_token}

    with TestClient(app, client=("127.0.0.1", 8340)) as client:
        r_post = client.post("/api/approvals", json=_sample_approval_payload(), headers=auth)
        ref = r_post.json()["approval_ref"]
        r_res = client.post(
            f"/api/approvals/{ref}/resolved",
            json={
                "outcome": "delivery_failed",
                "message": f"failed with {server_token} and {relay_token}",
            },
            headers=auth,
        )
        assert r_res.status_code == 200

    raw_audit = audit_path.read_text(encoding="utf-8")
    assert server_token not in raw_audit
    assert relay_token not in raw_audit
    entries = _read_audit_entries(audit_path)
    assert "[REDACTED]" in entries[-1]["error_summary"]
