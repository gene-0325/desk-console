"""Unit and integration tests for Protocol v0.8 Phase A (Deny-Only) two-phase approvals."""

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
    DENY_EXECUTION_GRACE_SECONDS,
    DENY_REQUESTED_MESSAGE,
    DENY_TIMEOUT_MESSAGE,
    ApprovalStore,
    compute_content_sha256,
)

EXPECTED_VECTOR_SHA256 = "16229871c2e372109fafb220179abd7ddc9a7512bf5bc365d3e255f07c3b43d1"
REQUIRED_AUDIT_FIELDS = {
    "timestamp",
    "event",
    "prev_status",
    "status",
    "approval_ref",
    "source_approval_id",
    "source",
    "agent",
    "dispatch_ref",
    "kind",
    "full_content",
    "content_sha256",
    "decision",
    "outcome",
    "reason",
    "message",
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
    assert local.post("/api/approvals", json=_sample_approval_payload(source_approval_id=123), headers=auth).status_code == 400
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


def test_e2e_two_phase_deny_requested_then_resolved_denied_and_audit(tmp_path):
    app, _, audit_path, server_token, relay_token = _make_test_app(tmp_path)
    auth = {"X-Relay-Token": relay_token}
    source_id = "legacy:antigravity:local-secret-approval-id-12345"

    with TestClient(app, client=("127.0.0.1", 8300)) as client:
        with client.websocket_connect("/ws") as ws1, client.websocket_connect("/ws") as ws2:
            for ws in (ws1, ws2):
                ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.8"})
                welcome = ws.receive_json()
                assert welcome["type"] == "welcome"
                assert welcome["protocol_version"] == "0.8"
                assert welcome["pending_approval_refs"] == []
                assert ws.receive_json()["type"] == "agy_usage"

            # 1. Coordinator registers approval with local-only source_approval_id
            r_post = client.post(
                "/api/approvals",
                json=_sample_approval_payload(source_approval_id=source_id),
                headers=auth,
            )
            assert r_post.status_code == 200
            assert source_id not in r_post.text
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
                assert "source_approval_id" not in req_msg
                dumped = json.dumps(req_msg)
                assert source_id not in dumped
                assert relay_token not in dumped
                assert server_token not in dumped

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

            # 5. Phone sends valid deny -> intermediate deny_requested (NO approval_resolved broadcast yet!)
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
            assert deny_res == {
                "type": "approval_result",
                "request_id": "req-deny-1",
                "approval_ref": ref,
                "ok": True,
                "outcome": "deny_requested",
                "message": DENY_REQUESTED_MESSAGE,
            }

            # Verify neither ws1 nor ws2 received approval_resolved yet by ping/pong round-trip
            for idx, ws in enumerate((ws1, ws2)):
                ws.send_json({"type": "ping", "timestamp": 100 + idx})
                assert ws.receive_json() == {"type": "pong", "timestamp": 100 + idx}

            # GET /api/approvals/{ref} reports intermediate deny_requested with resolved_at=None
            status_mid = client.get(f"/api/approvals/{ref}", headers=auth).json()
            assert status_mid["status"] == "deny_requested"
            assert status_mid["decision"] == "deny"
            assert status_mid["outcome"] == "deny_requested"
            assert status_mid["reason"] == "Denied from desk-console"
            assert status_mid["resolved_at"] is None
            assert source_id not in json.dumps(status_mid)

            # 6. Duplicate decision while in deny_requested -> rejected with already_resolved
            ws2.send_json(
                {
                    "type": "approval_decision",
                    "request_id": "req-dup-mid",
                    "approval_ref": ref,
                    "decision": "deny",
                    "content_sha256": sha,
                }
            )
            dup_mid = ws2.receive_json()
            assert dup_mid["ok"] is False
            assert dup_mid["outcome"] == "already_resolved"

            # 7. Coordinator runs real `orca orchestration deny` and reports POST /resolved(outcome="denied")
            r_resolved = client.post(
                f"/api/approvals/{ref}/resolved",
                json={"outcome": "denied", "message": "Coordinator executed orca deny"},
                headers=auth,
            )
            assert r_resolved.status_code == 200
            resolved_body = r_resolved.json()
            assert resolved_body["status"] == "denied"
            assert resolved_body["outcome"] == "denied"
            assert resolved_body["notified_clients"] == 2
            assert resolved_body["idempotent"] is False
            first_resolved_at = resolved_body["resolved_at"]
            assert first_resolved_at is not None

            for ws in (ws1, ws2):
                msg = ws.receive_json()
                assert msg["type"] == "approval_resolved"
                assert msg["approval_ref"] == ref
                assert msg["outcome"] == "denied"
                assert msg["resolved_at"] == first_resolved_at
                assert msg["message"] == "Coordinator executed orca deny"
                assert source_id not in json.dumps(msg)

            # 8. Duplicate decision after terminal denied -> rejected with already_resolved
            ws1.send_json(
                {
                    "type": "approval_decision",
                    "request_id": "req-dup-after",
                    "approval_ref": ref,
                    "decision": "deny",
                    "content_sha256": sha,
                }
            )
            dup_after = ws1.receive_json()
            assert dup_after["ok"] is False
            assert dup_after["outcome"] == "already_resolved"

            # 9. CAS guard: repeating same terminal outcome is idempotent 200 (no broadcast, same resolved_at)
            r_idem = client.post(
                f"/api/approvals/{ref}/resolved",
                json={"outcome": "denied", "message": "Retry same outcome"},
                headers=auth,
            )
            assert r_idem.status_code == 200
            assert r_idem.json()["idempotent"] is True
            assert r_idem.json()["notified_clients"] == 0
            assert r_idem.json()["resolved_at"] == first_resolved_at

            # 10. CAS guard: different terminal outcome returns 409 Conflict and does NOT overwrite state
            r_conflict = client.post(
                f"/api/approvals/{ref}/resolved",
                json={"outcome": "delivery_failed", "message": "Late failure must not overwrite"},
                headers=auth,
            )
            assert r_conflict.status_code == 409
            assert "detail" in r_conflict.json()
            final_status = client.get(f"/api/approvals/{ref}", headers=auth).json()
            assert final_status["status"] == "denied"
            assert final_status["outcome"] == "denied"
            assert final_status["resolved_at"] == first_resolved_at

            # Confirm no spurious approval_resolved broadcast happened on idempotent or 409 calls
            ws1.send_json({"type": "ping", "timestamp": 999})
            assert ws1.receive_json() == {"type": "pong", "timestamp": 999}

    # Verify audit log integrity, source_approval_id local-only presence, and zero token leakage
    raw_audit = audit_path.read_text(encoding="utf-8")
    assert server_token not in raw_audit
    assert relay_token not in raw_audit
    assert source_id in raw_audit

    entries = _read_audit_entries(audit_path)
    events = [e["event"] for e in entries]
    outcomes = [e["outcome"] for e in entries]
    assert events == [
        "created",
        "allow_disabled",
        "invalid_hash",
        "unknown_ref",
        "deny_requested",
        "already_resolved",
        "denied",
        "already_resolved",
    ]
    assert outcomes == [
        "pending",
        "allow_disabled",
        "invalid_hash",
        "unknown_ref",
        "deny_requested",
        "already_resolved",
        "denied",
        "already_resolved",
    ]
    for entry in entries:
        assert REQUIRED_AUDIT_FIELDS <= set(entry.keys())
        assert entry["timestamp"].endswith("Z")

    assert entries[0]["source_approval_id"] == source_id
    assert entries[4]["event"] == "deny_requested"
    assert entries[4]["prev_status"] == "pending"
    assert entries[4]["status"] == "deny_requested"
    assert entries[4]["source_approval_id"] == source_id
    assert entries[4]["client_ip"] is not None
    assert entries[4]["reason"] == "Denied from desk-console"

    assert entries[6]["event"] == "denied"
    assert entries[6]["prev_status"] == "deny_requested"
    assert entries[6]["status"] == "denied"
    assert entries[6]["source_approval_id"] == source_id


def test_deny_requested_delivery_failed_and_timeout_fallback(tmp_path):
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

    with TestClient(app, client=("127.0.0.1", 8305)) as client:
        with client.websocket_connect("/ws") as ws:
            ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.8"})
            assert ws.receive_json()["type"] == "welcome"
            assert ws.receive_json()["type"] == "agy_usage"

            # Case A: deny_requested -> explicit POST /resolved(delivery_failed) -> audit event="deny_failed"
            r1 = client.post(
                "/api/approvals",
                json=_sample_approval_payload(title="Case A", source_approval_id="orca-id-A"),
                headers=auth,
            )
            ref_a = r1.json()["approval_ref"]
            sha_a = r1.json()["content_sha256"]
            assert ws.receive_json()["type"] == "approval_request"

            ws.send_json(
                {
                    "type": "approval_decision",
                    "request_id": "req-a",
                    "approval_ref": ref_a,
                    "decision": "deny",
                    "content_sha256": sha_a,
                }
            )
            assert ws.receive_json()["outcome"] == "deny_requested"

            r_fail = client.post(
                f"/api/approvals/{ref_a}/resolved",
                json={"outcome": "delivery_failed", "message": "orca CLI exited 1"},
                headers=auth,
            )
            assert r_fail.status_code == 200
            assert r_fail.json()["outcome"] == "delivery_failed"

            resolved_a = ws.receive_json()
            assert resolved_a["type"] == "approval_resolved"
            assert resolved_a["approval_ref"] == ref_a
            assert resolved_a["outcome"] == "delivery_failed"
            assert resolved_a["message"] == "orca CLI exited 1"

            # Case B: deny_requested -> TTL expiry -> transitions to delivery_failed (NOT denied, NOT expired)
            r2 = client.post(
                "/api/approvals",
                json=_sample_approval_payload(title="Case B", source_approval_id="orca-id-B"),
                headers=auth,
            )
            ref_b = r2.json()["approval_ref"]
            sha_b = r2.json()["content_sha256"]
            assert ws.receive_json()["type"] == "approval_request"

            ws.send_json(
                {
                    "type": "approval_decision",
                    "request_id": "req-b",
                    "approval_ref": ref_b,
                    "decision": "deny",
                    "content_sha256": sha_b,
                }
            )
            assert ws.receive_json()["outcome"] == "deny_requested"

            now_mono[0] += 61.0
            now_wall[0] += 61.0

            resolved_b = ws.receive_json()
            assert resolved_b["type"] == "approval_resolved"
            assert resolved_b["approval_ref"] == ref_b
            assert resolved_b["outcome"] == "delivery_failed"
            assert resolved_b["message"] == DENY_TIMEOUT_MESSAGE

            status_b = client.get(f"/api/approvals/{ref_b}", headers=auth).json()
            assert status_b["status"] == "delivery_failed"
            assert status_b["outcome"] == "delivery_failed"

            # Subsequent /resolved(denied) must get 409 Conflict (already locked at delivery_failed)
            assert (
                client.post(
                    f"/api/approvals/{ref_b}/resolved",
                    json={"outcome": "denied"},
                    headers=auth,
                ).status_code
                == 409
            )

    entries = _read_audit_entries(audit_path)
    case_a_entries = [e for e in entries if e["approval_ref"] == ref_a]
    case_b_entries = [e for e in entries if e["approval_ref"] == ref_b]
    assert [e["event"] for e in case_a_entries] == ["created", "deny_requested", "deny_failed"]
    assert case_a_entries[-1]["prev_status"] == "deny_requested"
    assert case_a_entries[-1]["status"] == "delivery_failed"
    assert [e["event"] for e in case_b_entries] == ["created", "deny_requested", "deny_failed"]
    assert case_b_entries[-1]["prev_status"] == "deny_requested"
    assert case_b_entries[-1]["status"] == "delivery_failed"
    assert case_b_entries[-1]["message"] == DENY_TIMEOUT_MESSAGE


def test_deny_requested_extends_grace_window_for_late_deny_and_still_expires_after_grace(tmp_path):
    assert DENY_EXECUTION_GRACE_SECONDS == 60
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

    with TestClient(app, client=("127.0.0.1", 8306)) as client:
        with client.websocket_connect("/ws") as ws:
            ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.8"})
            assert ws.receive_json()["type"] == "welcome"
            assert ws.receive_json()["type"] == "agy_usage"

            # Case 1: Late deny with 1s left on 60s TTL -> grace window extends deadline by 60s
            r1 = client.post(
                "/api/approvals",
                json=_sample_approval_payload(title="Late Deny Success"),
                headers=auth,
            )
            ref1 = r1.json()["approval_ref"]
            sha1 = r1.json()["content_sha256"]
            orig_expires_at = r1.json()["expires_at"]
            assert ws.receive_json()["type"] == "approval_request"

            # Advance 59s (only 1s left) and press Deny
            now_mono[0] += 59.0
            now_wall[0] += 59.0
            ws.send_json(
                {
                    "type": "approval_decision",
                    "request_id": "req-late-1",
                    "approval_ref": ref1,
                    "decision": "deny",
                    "content_sha256": sha1,
                }
            )
            assert ws.receive_json()["outcome"] == "deny_requested"

            mid_status = client.get(f"/api/approvals/{ref1}", headers=auth).json()
            assert mid_status["status"] == "deny_requested"
            assert mid_status["expires_at"] > orig_expires_at

            # Advance 2s past original 60s TTL -> MUST NOT expire to delivery_failed yet
            now_mono[0] += 2.0
            now_wall[0] += 2.0
            assert store.expire_due() == []
            assert client.get(f"/api/approvals/{ref1}", headers=auth).json()["status"] == "deny_requested"

            # Coordinator completes real `orca orchestration deny` -> /resolved(denied) succeeds (200, no 409)
            r_done = client.post(
                f"/api/approvals/{ref1}/resolved",
                json={"outcome": "denied", "message": "Denied within grace window"},
                headers=auth,
            )
            assert r_done.status_code == 200
            assert r_done.json()["outcome"] == "denied"
            ws_done = ws.receive_json()
            assert ws_done["type"] == "approval_resolved"
            assert ws_done["approval_ref"] == ref1
            assert ws_done["outcome"] == "denied"

            # Case 2: Late deny where coordinator never finishes -> expires to delivery_failed after 60s grace
            r2 = client.post(
                "/api/approvals",
                json=_sample_approval_payload(title="Late Deny Stuck"),
                headers=auth,
            )
            ref2 = r2.json()["approval_ref"]
            sha2 = r2.json()["content_sha256"]
            assert ws.receive_json()["type"] == "approval_request"

            now_mono[0] += 59.0
            now_wall[0] += 59.0
            ws.send_json(
                {
                    "type": "approval_decision",
                    "request_id": "req-late-2",
                    "approval_ref": ref2,
                    "decision": "deny",
                    "content_sha256": sha2,
                }
            )
            assert ws.receive_json()["outcome"] == "deny_requested"

            # Advance 59s (still inside 60s grace window)
            now_mono[0] += 59.0
            now_wall[0] += 59.0
            assert store.expire_due() == []
            assert client.get(f"/api/approvals/{ref2}", headers=auth).json()["status"] == "deny_requested"

            # Advance another 2s (past 60s grace window) -> fail-closed delivery_failed + audit deny_failed
            now_mono[0] += 2.0
            now_wall[0] += 2.0
            ws_fail = ws.receive_json()
            assert ws_fail["type"] == "approval_resolved"
            assert ws_fail["approval_ref"] == ref2
            assert ws_fail["outcome"] == "delivery_failed"
            assert ws_fail["message"] == DENY_TIMEOUT_MESSAGE
            assert (
                client.post(
                    f"/api/approvals/{ref2}/resolved",
                    json={"outcome": "denied"},
                    headers=auth,
                ).status_code
                == 409
            )

    entries = _read_audit_entries(audit_path)
    case2_entries = [e for e in entries if e["approval_ref"] == ref2]
    assert [e["event"] for e in case2_entries] == ["created", "deny_requested", "deny_failed"]


def test_welcome_pending_approval_refs_and_reconnect_replay_excludes_deny_requested(tmp_path):
    app, _, _, server_token, relay_token = _make_test_app(tmp_path)
    auth = {"X-Relay-Token": relay_token}

    with TestClient(app, client=("127.0.0.1", 8310)) as client:
        r_pending = client.post("/api/approvals", json=_sample_approval_payload(title="Pending One"), headers=auth)
        r_deny_req = client.post("/api/approvals", json=_sample_approval_payload(title="Deny Requested One"), headers=auth)
        r_resolved = client.post("/api/approvals", json=_sample_approval_payload(title="Resolved One"), headers=auth)

        ref_pending = r_pending.json()["approval_ref"]
        ref_deny_req = r_deny_req.json()["approval_ref"]
        sha_deny_req = r_deny_req.json()["content_sha256"]
        ref_resolved = r_resolved.json()["approval_ref"]

        # Move second request to deny_requested and third request to already_resolved
        app.state.approval_store.handle_decision(
            approval_ref=ref_deny_req,
            decision="deny",
            content_sha256=sha_deny_req,
            client_ip="192.168.1.55",
        )
        client.post(
            f"/api/approvals/{ref_resolved}/resolved",
            json={"outcome": "already_resolved"},
            headers=auth,
        )

        # Reconnecting client gets welcome.pending_approval_refs containing pending + deny_requested,
        # and ONLY receives approval_request replay for pending (NOT deny_requested, NOT already_resolved).
        with client.websocket_connect("/ws") as ws:
            ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.8"})
            welcome = ws.receive_json()
            assert welcome["type"] == "welcome"
            assert welcome["pending_approval_refs"] == [ref_pending, ref_deny_req]
            assert ref_resolved not in welcome["pending_approval_refs"]

            assert ws.receive_json()["type"] == "agy_usage"

            replayed = ws.receive_json()
            assert replayed["type"] == "approval_request"
            assert replayed["approval_ref"] == ref_pending
            assert replayed["title"] == "Pending One"
            assert replayed["allowed_actions"] == ["deny"]
            assert "server_now" in replayed

            # Confirm deny_requested was NOT replayed as clickable pending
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
    assert [e["event"] for e in entries] == ["created", "expired", "expired"]
    assert [e["outcome"] for e in entries] == ["pending", "expired", "expired"]
    assert entries[1]["decision"] is None
    assert entries[2]["decision"] == "deny"
    assert entries[2]["client_ip"] is not None


def test_long_poll_wait_wakes_immediately_on_deny_requested(tmp_path):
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
                reason="Stop immediately",
            )

        trigger_task = asyncio.create_task(_trigger_deny())
        resolved_rec, _ = await store.wait_for_resolution(record.approval_ref, timeout=10.0)
        await trigger_task
        elapsed = time.monotonic() - started
        return resolved_rec, elapsed

    resolved_rec, elapsed = asyncio.run(_run_long_poll())
    assert resolved_rec is not None
    assert resolved_rec.status == "deny_requested"
    assert resolved_rec.decision == "deny"
    assert resolved_rec.outcome == "deny_requested"
    assert resolved_rec.resolved_at is None
    assert elapsed < 2.0


def test_http_long_poll_endpoint_wakes_on_ws_deny_requested(tmp_path):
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
            assert ws.receive_json()["outcome"] == "deny_requested"

            poll_thread.join(timeout=5.0)
            assert not poll_thread.is_alive()
            assert poll_result["status_code"] == 200
            assert poll_result["body"]["status"] == "deny_requested"
            assert poll_result["body"]["decision"] == "deny"
            assert poll_result["body"]["outcome"] == "deny_requested"
            assert poll_result["body"]["resolved_at"] is None
            assert poll_result["elapsed"] < 2.5

            # Coordinator finishes deny -> POST /resolved(denied) broadcasts approval_resolved
            r_fin = client.post(
                f"/api/approvals/{ref}/resolved",
                json={"outcome": "denied"},
                headers=auth,
            )
            assert r_fin.status_code == 200
            resolved_ws = ws.receive_json()
            assert resolved_ws["type"] == "approval_resolved"
            assert resolved_ws["outcome"] == "denied"


def test_resolved_endpoint_cas_outcomes_and_audit_redaction(tmp_path):
    app, _, audit_path, server_token, relay_token = _make_test_app(tmp_path)
    auth = {"X-Relay-Token": relay_token}

    with TestClient(app, client=("127.0.0.1", 8340)) as client:
        # Pending -> delivery_failed with secret tokens in message -> redacted in audit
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
        assert r_res.json()["idempotent"] is False

        # Idempotent same outcome -> 200
        r_same = client.post(
            f"/api/approvals/{ref}/resolved",
            json={"outcome": "delivery_failed"},
            headers=auth,
        )
        assert r_same.status_code == 200
        assert r_same.json()["idempotent"] is True
        assert r_same.json()["resolved_at"] == r_res.json()["resolved_at"]

        # Conflicting outcome -> 409
        r_diff = client.post(
            f"/api/approvals/{ref}/resolved",
            json={"outcome": "expired"},
            headers=auth,
        )
        assert r_diff.status_code == 409

        # Pending -> explicit expired via /resolved -> 200
        r_post2 = client.post("/api/approvals", json=_sample_approval_payload(title="Expire via API"), headers=auth)
        ref2 = r_post2.json()["approval_ref"]
        r_exp = client.post(
            f"/api/approvals/{ref2}/resolved",
            json={"outcome": "expired"},
            headers=auth,
        )
        assert r_exp.status_code == 200
        assert r_exp.json()["outcome"] == "expired"
        assert (
            client.post(
                f"/api/approvals/{ref2}/resolved",
                json={"outcome": "denied"},
                headers=auth,
            ).status_code
            == 409
        )

    raw_audit = audit_path.read_text(encoding="utf-8")
    assert server_token not in raw_audit
    assert relay_token not in raw_audit
    entries = _read_audit_entries(audit_path)
    delivery_entry = next(e for e in entries if e["approval_ref"] == ref and e["outcome"] == "delivery_failed")
    assert delivery_entry["event"] == "delivery_failed"
    assert "[REDACTED]" in delivery_entry["error_summary"]
    assert "[REDACTED]" in delivery_entry["message"]


def test_queued_approval_ttl_activates_on_approval_displayed_and_blocks_repeat_extension(tmp_path):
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
        approval_expiry_interval=10.0,
    )
    auth = {"X-Relay-Token": relay_token}

    with TestClient(app, client=("127.0.0.1", 8350)) as client:
        with client.websocket_connect("/ws") as ws:
            ws.send_json({"type": "hello", "token": server_token, "protocol_version": "0.8"})
            assert ws.receive_json()["type"] == "welcome"
            assert ws.receive_json()["type"] == "agy_usage"

            # 1. First request -> displayed_activated=True (60s TTL)
            r1 = client.post("/api/approvals", json=_sample_approval_payload(title="First"), headers=auth)
            ref1 = r1.json()["approval_ref"]
            assert ws.receive_json()["approval_ref"] == ref1
            rec1, _ = store.get_record(ref1)
            assert rec1 is not None and rec1.displayed_activated is True

            # 2. Second request created while first is active -> queued (displayed_activated=False, 180s cap)
            r2 = client.post("/api/approvals", json=_sample_approval_payload(title="Second"), headers=auth)
            ref2 = r2.json()["approval_ref"]
            sha2 = r2.json()["content_sha256"]
            assert ws.receive_json()["approval_ref"] == ref2
            rec2, _ = store.get_record(ref2)
            assert rec2 is not None and rec2.displayed_activated is False

            # Advance 65s (> single 60s TTL, < 180s queue cap): first expires, second stays pending!
            now_mono[0] += 65.0
            now_wall[0] += 65.0
            expired_list = store.expire_due()
            assert [m["approval_ref"] for m in expired_list] == [ref1]
            assert client.get(f"/api/approvals/{ref2}", headers=auth).json()["status"] == "pending"

            # Mobile displays second request -> sends WS approval_displayed -> starts 60s countdown
            ws.send_json({"type": "approval_displayed", "approval_ref": ref2})
            ws.send_json({"type": "ping", "timestamp": 1})
            assert ws.receive_json() == {"type": "pong", "timestamp": 1}

            status_after_disp = client.get(f"/api/approvals/{ref2}", headers=auth).json()
            assert status_after_disp["displayed_activated"] is True
            activated_expires_at = status_after_disp["expires_at"]
            activated_expires_mono = rec2.expires_monotonic
            assert activated_expires_mono == pytest.approx(now_mono[0] + 60.0)

            # Advance 10s and send duplicate approval_displayed -> strict no-op, MUST NOT extend TTL!
            now_mono[0] += 10.0
            now_wall[0] += 10.0
            ws.send_json({"type": "approval_displayed", "approval_ref": ref2})
            ws.send_json({"type": "ping", "timestamp": 2})
            assert ws.receive_json() == {"type": "pong", "timestamp": 2}
            assert rec2.expires_monotonic == pytest.approx(activated_expires_mono)
            assert client.get(f"/api/approvals/{ref2}", headers=auth).json()["expires_at"] == activated_expires_at

            # Advance another 20s (30s after display activation) -> Deny still succeeds!
            now_mono[0] += 20.0
            now_wall[0] += 20.0
            ws.send_json(
                {
                    "type": "approval_decision",
                    "request_id": "req-deny-second",
                    "approval_ref": ref2,
                    "decision": "deny",
                    "content_sha256": sha2,
                }
            )
            deny_res = ws.receive_json()
            assert deny_res["ok"] is True
            assert deny_res["outcome"] == "deny_requested"

            # 3. Third request queued while second is active (deny_requested), then activated and let expire at 61s
            r3 = client.post("/api/approvals", json=_sample_approval_payload(title="Third"), headers=auth)
            ref3 = r3.json()["approval_ref"]
            assert ws.receive_json()["approval_ref"] == ref3
            rec3, _ = store.get_record(ref3)
            assert rec3 is not None and rec3.displayed_activated is False

            now_mono[0] += 25.0
            now_wall[0] += 25.0
            ws.send_json({"type": "approval_displayed", "approval_ref": ref3})
            ws.send_json({"type": "ping", "timestamp": 3})
            assert ws.receive_json() == {"type": "pong", "timestamp": 3}
            assert rec3.displayed_activated is True

            # 59s after activation -> still pending
            now_mono[0] += 59.0
            now_wall[0] += 59.0
            assert store.expire_due() == [] or all(m["approval_ref"] != ref3 for m in store.expire_due())
            assert client.get(f"/api/approvals/{ref3}", headers=auth).json()["status"] == "pending"

            # 61s after activation -> expires cleanly
            now_mono[0] += 2.0
            now_wall[0] += 2.0
            expired3 = store.expire_due()
            assert any(m["approval_ref"] == ref3 and m["outcome"] == "expired" for m in expired3)
            assert client.get(f"/api/approvals/{ref3}", headers=auth).json()["status"] == "expired"

    raw_audit = audit_path.read_text(encoding="utf-8")
    assert server_token not in raw_audit
    assert relay_token not in raw_audit
    entries = _read_audit_entries(audit_path)
    disp_events_ref2 = [e for e in entries if e["approval_ref"] == ref2 and e["event"] == "displayed_activated"]
    assert len(disp_events_ref2) == 1


def test_queued_approval_never_displayed_expires_at_max_queue_wait_cap_and_pc_resolve_works(tmp_path):
    now_mono = [2000.0]
    now_wall = [1_767_182_400.0]
    audit_path = tmp_path / "audit" / "approvals.jsonl"
    store = ApprovalStore(
        audit_log_path=audit_path,
        default_ttl_seconds=60,
        clock=lambda: now_mono[0],
        wall_clock=lambda: now_wall[0],
    )

    rec1 = store.create_approval(
        source="orca_worker",
        agent="antigravity",
        session_label="desk",
        kind="command",
        title="First",
        full_content="echo 1",
        content_complete=True,
        ttl_seconds=60,
    ).record
    rec2 = store.create_approval(
        source="orca_worker",
        agent="antigravity",
        session_label="desk",
        kind="command",
        title="Queued Never Shown",
        full_content="echo 2",
        content_complete=True,
        ttl_seconds=60,
    ).record
    rec3 = store.create_approval(
        source="orca_worker",
        agent="antigravity",
        session_label="desk",
        kind="command",
        title="Queued Resolved On PC",
        full_content="echo 3",
        content_complete=True,
        ttl_seconds=60,
    ).record

    assert rec1.displayed_activated is True
    assert rec2.displayed_activated is False
    assert rec3.displayed_activated is False

    # PC resolves queued rec3 early -> immediately becomes already_resolved
    resolved3, bcast3, idem3 = store.resolve_external(
        approval_ref=rec3.approval_ref,
        outcome="already_resolved",
        message="Handled on PC",
    )
    assert resolved3 is not None and resolved3.status == "already_resolved"
    assert bcast3 is not None and bcast3["outcome"] == "already_resolved"
    assert idem3 is False
    assert store.mark_displayed(rec3.approval_ref) is None

    # Advance 179s (< 180s queue cap): rec1 expired, rec2 still pending
    now_mono[0] += 179.0
    now_wall[0] += 179.0
    exp_mid = store.expire_due()
    assert [m["approval_ref"] for m in exp_mid] == [rec1.approval_ref]
    assert rec2.status == "pending"

    # Advance 2s (total 181s > 180s queue cap): rec2 fails closed to expired even without approval_displayed
    now_mono[0] += 2.0
    now_wall[0] += 2.0
    exp_cap = store.expire_due()
    assert len(exp_cap) == 1
    assert exp_cap[0]["approval_ref"] == rec2.approval_ref
    assert exp_cap[0]["outcome"] == "expired"
    assert rec2.status == "expired"

    # Late mark_displayed after expiry is a safe no-op
    assert store.mark_displayed(rec2.approval_ref) is None
    assert rec2.status == "expired"
