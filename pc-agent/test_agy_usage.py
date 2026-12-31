import json
import subprocess
from pathlib import Path

import pytest

from agy_usage import AgyUsageCache, parse_agy_usage, run_agy_usage
from agent import create_app

FIXTURE = Path(__file__).parent / "tests" / "fixtures" / "agy_usage_sample.json"


def test_parser_fixture_sanitizes_and_converts_remaining_fraction():
    result = parse_agy_usage(FIXTURE.read_text(encoding="utf-8"))
    assert len(result) == 2
    first_bucket = result[0]["buckets"][0]
    assert first_bucket["remaining_fraction"] == pytest.approx(0.5649)
    assert first_bucket["remaining_percent"] == 56
    assert first_bucket["reset_time"] == "2027-01-05T12:00:00Z"
    full_bucket = result[1]["buckets"][0]
    assert full_bucket["remaining_fraction"] == 1.0
    assert full_bucket["remaining_percent"] == 100
    assert full_bucket["reset_time"] is None
    assert full_bucket["description"] is None


def test_parser_handles_null_description_and_clamps_fraction():
    raw = {
        "status": "SUCCESS",
        "command": {
            "data": {
                "groups": [
                    {
                        "name": "Custom Group",
                        "description": None,
                        "buckets": [
                            {
                                "id": "b-over",
                                "name": "Over",
                                "window": "weekly",
                                "remaining_fraction": 1.5,
                                "description": None,
                            },
                            {
                                "id": "b-neg",
                                "name": "Neg",
                                "window": "5h",
                                "remaining_fraction": -0.2,
                                "description": "   ",
                            },
                        ],
                    }
                ]
            }
        },
    }
    result = parse_agy_usage(raw)
    assert result[0]["description"] is None
    assert result[0]["buckets"][0]["remaining_fraction"] == 1.0
    assert result[0]["buckets"][0]["remaining_percent"] == 100
    assert result[0]["buckets"][0]["description"] is None
    assert result[0]["buckets"][1]["remaining_fraction"] == 0.0
    assert result[0]["buckets"][1]["remaining_percent"] == 0
    assert result[0]["buckets"][1]["description"] is None


@pytest.mark.parametrize("raw", ["{", "[]", '{"status":"FAILURE"}', '{"status":"SUCCESS"}'])
def test_parser_rejects_bad_status_or_shape(raw):
    with pytest.raises((ValueError, json.JSONDecodeError)):
        parse_agy_usage(raw)


def test_runner_uses_argv_no_shell_and_timeout():
    calls = []
    def runner(args, **kwargs):
        calls.append((args, kwargs))
        return subprocess.CompletedProcess(args, 0, stdout=FIXTURE.read_text(encoding="utf-8"))
    assert run_agy_usage(lambda name: "agy.exe", runner)
    assert calls[0][0] == ["agy.exe", "usage", "--json"]
    assert calls[0][1]["shell"] is False and calls[0][1]["timeout"] == 10


def test_runner_nonzero_and_timeout_fail_safely():
    def fail(*args, **kwargs):
        raise subprocess.TimeoutExpired(args[0], 10)
    with pytest.raises(RuntimeError):
        run_agy_usage(lambda _: "agy", lambda *a, **k: subprocess.CompletedProcess(a, 1, stdout=""))
    with pytest.raises(subprocess.TimeoutExpired):
        run_agy_usage(lambda _: "agy", fail)


def test_cache_ttl_stale_and_reentrancy():
    clock = [1.0]
    calls = []
    def fetch():
        calls.append(1)
        if len(calls) > 1:
            raise RuntimeError("D:\\Home\\secret\\private path must not leak")
        return parse_agy_usage(FIXTURE.read_text(encoding="utf-8"))
    cache = AgyUsageCache(fetch, lambda: clock[0])
    assert cache.needs_auto_refresh()
    assert cache.fetch_now() and cache.fresh()
    assert not cache.needs_auto_refresh()
    ok_payload = cache.payload()
    assert ok_payload["ok"] is True
    assert ok_payload["error"] is None
    assert ok_payload["cooldown_remaining_seconds"] == 0
    assert ok_payload["fetched_at"] is not None
    saved_fetched_at = ok_payload["fetched_at"]
    clock[0] = 182.0
    assert not cache.fresh()
    assert cache.needs_auto_refresh()
    assert not cache.fetch_now()
    stale_payload = cache.payload()
    assert stale_payload["stale"] is True
    assert stale_payload["fetched_at"] == saved_fetched_at
    assert len(stale_payload["groups"]) == 2
    assert stale_payload["error"] == "Usage refresh failed"
    assert "private path" not in str(stale_payload)
    assert "Users" not in str(stale_payload)
    # Backoff prevents 1Hz CLI hammering right after a failed attempt.
    clock[0] = 183.0
    assert not cache.needs_auto_refresh()
    clock[0] = 243.0
    assert cache.needs_auto_refresh()


def test_authenticated_manual_refresh_broadcast_and_cooldown():
    calls = []
    def fetch():
        calls.append(1)
        return parse_agy_usage(FIXTURE.read_text(encoding="utf-8"))
    cache = AgyUsageCache(fetch)
    cache.fetch_now()
    app = create_app({"server": {"token": "test-secret"}, "buttons": []}, agy_usage_cache=cache)
    from fastapi.testclient import TestClient
    with TestClient(app) as client:
        with client.websocket_connect("/ws") as first, client.websocket_connect("/ws") as second:
            for ws in (first, second):
                ws.send_json({"type": "hello", "token": "test-secret", "protocol_version": "0.5"})
                assert ws.receive_json()["type"] == "welcome"
                initial_usage = ws.receive_json()
                assert initial_usage["type"] == "agy_usage"
                assert initial_usage["ok"] is True
                assert "remaining_fraction" in initial_usage["groups"][0]["buckets"][0]
            first.send_json({"type": "refresh_agy_usage", "request_id": "refresh-1"})
            pushed_first = first.receive_json()
            assert pushed_first["type"] == "agy_usage"
            assert pushed_first["cooldown_remaining_seconds"] > 0
            assert second.receive_json()["type"] == "agy_usage"
            result = first.receive_json()
            assert result["type"] == "agy_usage_refresh_result"
            assert result["request_id"] == "refresh-1" and result["ok"] is True
            assert result["cooldown_remaining_seconds"] > 0
            assert isinstance(result["message"], str) and result["message"]
            first.send_json({"type": "refresh_agy_usage", "request_id": "refresh-2"})
            cooldown = first.receive_json()
            assert cooldown["type"] == "agy_usage_refresh_result"
            assert cooldown["ok"] is False
            assert cooldown["error_code"] == "COOLDOWN"
            assert cooldown["request_id"] == "refresh-2"
            assert cooldown["cooldown_remaining_seconds"] > 0
            assert isinstance(cooldown["message"], str) and cooldown["message"]
            assert len(calls) == 2


def test_ai_sessions_keeps_codex_and_drops_claude_and_antigravity():
    from ai_sessions import AiSessionCollector
    class Orca:
        def collect(self, now_seconds=None):
            return [
                {"agent": "codex", "workspace": "work", "state": "working", "source": "orca"},
                {"agent": "antigravity", "workspace": "work", "state": "working", "source": "orca"},
                {"agent": "claude", "workspace": "work", "state": "working", "source": "orca"},
            ]
    class Codex:
        def collect_with_quota(self, now_seconds=None):
            return [], None
    class Claude:
        def collect(self, now_seconds=None):
            raise AssertionError("Claude collection must be removed")
    payload = AiSessionCollector(orca_provider=Orca(), codex_provider=Codex(), claude_provider=Claude()).collect()
    assert [session["agent"] for session in payload["sessions"]] == ["codex"]
