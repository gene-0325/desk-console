import json
import os
import subprocess
import time
from pathlib import Path
from types import SimpleNamespace

import pytest
import yaml
from fastapi.testclient import TestClient

from actions import ActionExecutor
from agent import DEFAULT_THEME, create_app, load_config
from ai_sessions import (
    NOTE_NO_QUOTA,
    NOTE_WITH_QUOTA,
    AiSessionCollector,
    ClaudeLocalProvider,
    CodexLocalProvider,
    OrcaCliProvider,
)
from metrics import MetricsCollector
from agy_usage import AgyUsageCache


class FakePlatform:
    def __init__(self):
        self.calls = []

    def launch(self, args):
        self.calls.append(("launch", args))

    def open_file(self, target):
        self.calls.append(("open_file", target))

    def open_url(self, target):
        self.calls.append(("url", target))

    def open_folder(self, target):
        self.calls.append(("folder", target))


def sample_config(config_path: Path | None = None):
    cfg = {
        "server": {"host": "0.0.0.0", "port": 8765, "token": "test-secret"},
        "token": "test-secret",
        "theme": dict(DEFAULT_THEME),
        "buttons": [
            {
                "id": "editor",
                "label": "Editor",
                "icon": "📝",
                "color": "#123456",
                "action": {"type": "launch", "target": "editor.exe", "args": []},
            },
            {
                "id": "site",
                "label": "Site",
                "icon": "🌐",
                "color": "#2563EB",
                "action": {"type": "url", "target": "https://example.com"},
            },
        ],
    }
    if config_path is not None:
        cfg["_config_path"] = str(config_path)
    return cfg


def test_first_run_copies_example_and_generates_token(tmp_path):
    example = tmp_path / "config.example.yaml"
    example.write_text(
        "host: 127.0.0.1\nport: 8765\ntoken: REPLACE_ON_FIRST_RUN\nbuttons: []\n",
        encoding="utf-8",
    )
    generated = tmp_path / "config.yaml"
    config = load_config(generated, example)
    assert len(config["server"]["token"]) >= 40
    assert config["host"] == "127.0.0.1"
    raw_text = generated.read_text(encoding="utf-8")
    assert "REPLACE_ON_FIRST_RUN" not in raw_text
    stored = yaml.safe_load(raw_text)
    assert "token" not in stored
    assert stored["server"]["token"] == config["server"]["token"]
    assert stored["theme"] == DEFAULT_THEME


def test_m1_legacy_config_upgrade_preserves_token(tmp_path):
    cfg_path = tmp_path / "config.yaml"
    cfg_path.write_text(
        "server:\n"
        "  host: 0.0.0.0\n"
        "  port: 8765\n"
        "  token: REPLACE_ON_FIRST_RUN\n"
        "token: legacy-m1-real-token\n"
        "buttons:\n"
        "  - id: notepad\n"
        "    label: Notepad\n"
        "    icon: 📝\n"
        "    color: '#7C3AED'\n"
        "    action:\n"
        "      type: launch\n"
        "      target: ['notepad.exe', '--new']\n",
        encoding="utf-8",
    )
    config = load_config(cfg_path, Path(__file__).with_name("config.example.yaml"))
    assert config["server"]["token"] == "legacy-m1-real-token"
    assert config["token"] == "legacy-m1-real-token"
    assert config["theme"] == DEFAULT_THEME
    assert config["buttons"][0]["action"] == {"type": "launch", "target": "notepad.exe", "args": ["--new"]}


def test_valid_hello_sends_welcome_v03_and_action_result():
    platform = FakePlatform()
    cfg = sample_config()
    usage = AgyUsageCache(fetch=lambda: [], time_fn=time.monotonic)
    usage.fetch_now()
    client = TestClient(create_app(cfg, ActionExecutor(cfg["buttons"], platform), agy_usage_cache=usage))
    with client.websocket_connect("/ws") as websocket:
        websocket.send_json(
            {"type": "hello", "token": "test-secret", "app_version": "0.2.0", "protocol_version": "0.3"}
        )
        welcome = websocket.receive_json()
        assert welcome["type"] == "welcome"
        assert welcome["protocol_version"] == "0.8"
        assert welcome["pending_approval_refs"] == []
        assert websocket.receive_json()["type"] == "agy_usage"
        assert welcome["theme"] == DEFAULT_THEME
        assert welcome["buttons"] == [
            {"id": "editor", "kind": "action", "label": "Editor", "icon": "📝", "color": "#123456"},
            {"id": "site", "kind": "action", "label": "Site", "icon": "🌐", "color": "#2563EB"},
        ]
        websocket.send_json({"type": "action", "request_id": "req-1", "action_id": "editor"})
        assert websocket.receive_json() == {
            "type": "action_result",
            "request_id": "req-1",
            "action_id": "editor",
            "ok": True,
            "message": "Launched Editor",
        }
        assert platform.calls == [("launch", ["editor.exe"])]


def test_bad_token_is_rejected_with_4001():
    client = TestClient(create_app(sample_config()))
    with client.websocket_connect("/ws") as websocket:
        websocket.send_json({"type": "hello", "token": "wrong"})
        with pytest.raises(Exception) as exc:
            websocket.receive_json()
        assert getattr(exc.value, "code", None) == 4001


def test_unknown_action_never_runs_and_ping_gets_pong():
    platform = FakePlatform()
    cfg = sample_config()
    usage = AgyUsageCache(fetch=lambda: [], time_fn=time.monotonic)
    usage.fetch_now()
    client = TestClient(create_app(cfg, ActionExecutor(cfg["buttons"], platform), agy_usage_cache=usage))
    with client.websocket_connect("/ws") as websocket:
        websocket.send_json({"type": "hello", "token": "test-secret"})
        websocket.receive_json()
        assert websocket.receive_json()["type"] == "agy_usage"
        websocket.send_json({"type": "action", "request_id": "req-2", "action_id": "missing"})
        result = websocket.receive_json()
        assert result["error_code"] == "UNKNOWN_ACTION"
        assert result["ok"] is False
        websocket.send_json({"type": "ping", "timestamp": 123})
        assert websocket.receive_json() == {"type": "pong", "timestamp": 123}
        assert platform.calls == []


def test_url_and_folder_and_launch_args_actions(tmp_path):
    platform = FakePlatform()
    buttons = [
        {"id": "site", "label": "Site", "action": {"type": "url", "target": "https://example.com"}},
        {"id": "folder", "label": "Folder", "action": {"type": "folder", "target": str(tmp_path)}},
        {
            "id": "tool",
            "label": "Tool",
            "action": {"type": "launch", "target": "tool.exe", "args": ["--flag", "two words"]},
        },
        {"id": "legacy", "label": "Legacy", "type": "launch", "target": ["legacy.exe", "-v"]},
    ]
    executor = ActionExecutor(buttons, platform)
    assert executor.execute("site")[0] is True
    assert executor.execute("folder")[0] is True
    assert executor.execute("tool")[0] is True
    assert executor.execute("legacy")[0] is True
    assert platform.calls == [
        ("url", "https://example.com"),
        ("folder", str(tmp_path)),
        ("launch", ["tool.exe", "--flag", "two words"]),
        ("launch", ["legacy.exe", "-v"]),
    ]


def test_real_example_config_schema_and_actions(tmp_path):
    example = Path(__file__).with_name("config.example.yaml")
    generated = tmp_path / "config.yaml"
    config = load_config(generated, example)
    assert config["server"]["host"] == "0.0.0.0"
    assert config["server"]["port"] == 8765
    assert config["server"]["token"] != "REPLACE_ON_FIRST_RUN"
    assert config["theme"] == DEFAULT_THEME

    stored = yaml.safe_load(generated.read_text(encoding="utf-8"))
    assert set(stored.keys()) == {"server", "theme", "buttons", "approvals"}
    assert "token" not in stored
    assert len(stored["approvals"]["relay_token"]) >= 40

    platform = FakePlatform()
    executor = ActionExecutor(config["buttons"], platform)
    assert all(executor.execute(button["id"])[0] for button in config["buttons"])
    assert platform.calls == [
        ("url", "https://example.com"),
        ("launch", ["notepad.exe"]),
        ("folder", "."),
    ]


def test_admin_static_serving_redirect_and_traversal_blocked():
    app = create_app(sample_config())
    local = TestClient(app, client=("127.0.0.1", 1234), follow_redirects=False)

    r_redirect = local.get("/admin")
    assert r_redirect.status_code == 307
    assert r_redirect.headers["location"] == "/admin/"

    r_index = local.get("/admin/")
    assert r_index.status_code == 200
    assert "text/html" in r_index.headers["content-type"]

    assert local.get("/admin/styles.css").status_code == 200
    assert local.get("/admin/app.js").status_code == 200
    assert local.get("/admin/%2e%2e/pc-agent/agent.py").status_code in (400, 403, 404)
    assert local.get("/admin/nonexistent.js").status_code == 404


def test_lan_and_spoofed_xff_blocked_with_403_on_all_admin_and_api_routes(tmp_path):
    cfg = sample_config(tmp_path / "config.yaml")
    app = create_app(cfg)
    remote = TestClient(app, client=("192.168.1.50", 54321), follow_redirects=False)

    for method, route in [
        ("GET", "/admin"),
        ("GET", "/admin/"),
        ("GET", "/admin/styles.css"),
        ("GET", "/admin/app.js"),
        ("GET", "/api/buttons"),
        ("PUT", "/api/buttons"),
        ("GET", "/api/browse"),
    ]:
        kwargs = {"json": {"buttons": []}} if method == "PUT" else {}
        assert remote.request(method, route, **kwargs).status_code == 403
        assert (
            remote.request(method, route, headers={"X-Forwarded-For": "127.0.0.1"}, **kwargs).status_code
            == 403
        )


def test_api_buttons_get_put_validation_backup_persistence_and_ws_sync(tmp_path):
    cfg_path = tmp_path / "config.yaml"
    cfg_path.write_text(
        yaml.safe_dump(
            {
                "server": {"host": "0.0.0.0", "port": 8765, "token": "super-secret-token"},
                "theme": DEFAULT_THEME,
                "buttons": [],
            },
            allow_unicode=True,
            sort_keys=False,
        ),
        encoding="utf-8",
    )
    loaded = load_config(cfg_path, Path(__file__).with_name("config.example.yaml"))
    platform = FakePlatform()
    usage = AgyUsageCache(fetch=lambda: [], time_fn=time.monotonic)
    usage.fetch_now()
    app = create_app(loaded, ActionExecutor(loaded["buttons"], platform), agy_usage_cache=usage)
    local = TestClient(app, client=("127.0.0.1", 2222))

    # GET /api/buttons never leaks token or approvals/relay_token
    r_get = local.get("/api/buttons")
    assert r_get.status_code == 200
    assert "super-secret-token" not in r_get.text
    assert loaded["approvals"]["relay_token"] not in r_get.text
    assert "approvals" not in r_get.json()
    assert r_get.json() == {"buttons": [], "theme": DEFAULT_THEME, "connected_clients": 0}

    # Validation checks (400)
    assert local.put("/api/buttons", json={"buttons": [{"id": "", "label": "X", "action": {"type": "url", "target": "https://a.com"}}]}).status_code == 400
    assert local.put("/api/buttons", json={"buttons": [{"id": "x", "label": "", "action": {"type": "url", "target": "https://a.com"}}]}).status_code == 400
    assert local.put("/api/buttons", json={"buttons": [{"id": "x", "label": "X", "action": {"type": "url", "target": "javascript:alert(1)"}}]}).status_code == 400
    assert local.put("/api/buttons", json={"buttons": [{"id": "x", "label": "X", "action": {"type": "url", "target": "https://a.com"}}, {"id": "x", "label": "Y", "action": {"type": "url", "target": "https://b.com"}}]}).status_code == 400
    assert local.put("/api/buttons", json={"buttons": [], "theme": "dark"}).status_code == 400
    assert local.put("/api/buttons", json={"buttons": [], "theme": {"style": "dark_glass", "accent": "not-hex"}}).status_code == 400

    # Live WS client receives sanitized buttons_updated and executes new launch button with args
    missing_dir = str(tmp_path / "does_not_exist")
    payload = {
        "buttons": [
            {
                "id": "code",
                "label": "Code",
                "icon": "💻",
                "color": "#007acc",
                "action": {"type": "launch", "target": "code.exe", "args": ["--new-window"]},
            },
            {
                "id": "empty_args_app",
                "label": "Notepad",
                "icon": "📝",
                "color": "#7C3AED",
                "action": {"type": "launch", "target": "notepad.exe", "args": []},
            },
            {
                "id": "missing_folder",
                "label": "Missing",
                "icon": "📁",
                "color": "#D97706",
                "action": {"type": "folder", "target": missing_dir},
            },
        ],
        "theme": {"style": "dark_glass", "accent": "#a78bfa"},
    }

    with local.websocket_connect("/ws") as ws:
        ws.send_json({"type": "hello", "token": "super-secret-token", "protocol_version": "0.3"})
        ws.receive_json()
        assert ws.receive_json()["type"] == "agy_usage"
        assert local.get("/api/buttons").json()["connected_clients"] == 1

        r_put = local.put("/api/buttons", json=payload)
        assert r_put.status_code == 200
        assert "super-secret-token" not in r_put.text
        assert loaded["approvals"]["relay_token"] not in r_put.text
        put_data = r_put.json()
        assert put_data["ok"] is True
        assert put_data["notified_clients"] == 1
        assert put_data["theme"] == {"style": "dark_glass", "accent": "#A78BFA"}
        assert len(put_data["warnings"]) == 1
        assert "missing_folder" in put_data["warnings"][0]

        pushed = ws.receive_json()
        assert pushed == {
            "type": "buttons_updated",
            "buttons": [
                {"id": "code", "kind": "action", "label": "Code", "icon": "💻", "color": "#007ACC"},
                {"id": "empty_args_app", "kind": "action", "label": "Notepad", "icon": "📝", "color": "#7C3AED"},
                {"id": "missing_folder", "kind": "action", "label": "Missing", "icon": "📁", "color": "#D97706"},
            ],
            "theme": {"style": "dark_glass", "accent": "#A78BFA"},
        }

        ws.send_json({"type": "action", "request_id": "req-code", "action_id": "code"})
        res = ws.receive_json()
        assert res["ok"] is True
        assert platform.calls == [("launch", ["code.exe", "--new-window"])]

    # Disconnect cleanup verified
    assert local.get("/api/buttons").json()["connected_clients"] == 0

    # Backup created in backups/ and persisted YAML is clean and preserves approvals
    backups = list((tmp_path / "backups").glob("config.*.yaml"))
    assert len(backups) == 1
    persisted = yaml.safe_load(cfg_path.read_text(encoding="utf-8"))
    assert set(persisted.keys()) == {"server", "theme", "buttons", "approvals"}
    assert "token" not in persisted
    assert "host" not in persisted
    assert "port" not in persisted
    assert "_config_path" not in persisted
    assert persisted["server"]["token"] == "super-secret-token"
    assert persisted["approvals"]["relay_token"] == loaded["approvals"]["relay_token"]
    assert persisted["theme"] == {"style": "dark_glass", "accent": "#A78BFA"}


def test_api_browse_roots_folder_mode_and_errors(tmp_path):
    (tmp_path / "sub_folder").mkdir()
    (tmp_path / "app.EXE").write_text("bin", encoding="utf-8")
    (tmp_path / "notes.txt").write_text("hi", encoding="utf-8")

    local = TestClient(create_app(sample_config()), client=("127.0.0.1", 3333))

    r_roots = local.get("/api/browse", params={"path": "", "mode": "all"})
    assert r_roots.status_code == 200
    roots_data = r_roots.json()
    assert roots_data["current_path"] == ""
    assert roots_data["parent_path"] is None
    assert len(roots_data["entries"]) >= 1
    assert all(e["is_dir"] is True and e["ext"] == "" for e in roots_data["entries"])

    r_all = local.get("/api/browse", params={"path": str(tmp_path), "mode": "all"})
    assert r_all.status_code == 200
    all_data = r_all.json()
    assert all_data["current_path"] == str(tmp_path.resolve())
    assert all_data["parent_path"] == str(tmp_path.resolve().parent)
    names = [e["name"] for e in all_data["entries"]]
    assert names[0] == "sub_folder"
    exe_entry = next(e for e in all_data["entries"] if e["name"] == "app.EXE")
    assert exe_entry["is_dir"] is False
    assert exe_entry["ext"] == ".exe"

    r_folder = local.get("/api/browse", params={"path": str(tmp_path), "mode": "folder"})
    assert r_folder.status_code == 200
    assert [e["name"] for e in r_folder.json()["entries"]] == ["sub_folder"]

    assert local.get("/api/browse", params={"path": str(tmp_path / "missing")}).status_code == 404
    assert local.get("/api/browse", params={"path": str(tmp_path / "notes.txt")}).status_code == 400
    assert local.get("/api/browse", params={"path": str(tmp_path), "mode": "bogus"}).status_code == 400


def test_launch_routes_shortcuts_and_general_files_to_open_file_and_executables_to_launch(tmp_path):
    platform = FakePlatform()
    lnk_path = str(tmp_path / "App.lnk")
    url_path = str(tmp_path / "Apex Legends.URL")
    quoted_url_path = f'"{tmp_path / "QuotedGame.url"}"'
    doc_path = str(tmp_path / "readme.pdf")
    folder_path = str(tmp_path)

    buttons = [
        {"id": "lnk_btn", "label": "App Shortcut", "action": {"type": "launch", "target": lnk_path, "args": []}},
        {"id": "url_btn", "label": "Steam Game", "action": {"type": "launch", "target": url_path, "args": []}},
        {"id": "quoted_btn", "label": "Quoted Game", "action": {"type": "launch", "target": quoted_url_path, "args": []}},
        {"id": "doc_btn", "label": "Doc", "action": {"type": "launch", "target": doc_path, "args": []}},
        {"id": "dir_btn", "label": "Folder via Launch", "action": {"type": "launch", "target": folder_path, "args": []}},
        {"id": "exe_btn", "label": "Exe App", "action": {"type": "launch", "target": "C:\\Tools\\app.EXE", "args": ["--fast", "a b"]}},
        {"id": "bat_btn", "label": "Batch Script", "action": {"type": "launch", "target": "C:\\Tools\\run.bat", "args": ["/c"]}},
    ]
    executor = ActionExecutor(buttons, platform)

    for btn in buttons:
        ok, msg, err = executor.execute(btn["id"])
        assert ok is True
        assert err is None
        assert btn["label"] in msg

    assert platform.calls == [
        ("open_file", lnk_path),
        ("open_file", url_path),
        ("open_file", str(tmp_path / "QuotedGame.url")),
        ("open_file", doc_path),
        ("open_file", folder_path),
        ("launch", ["C:\\Tools\\app.EXE", "--fast", "a b"]),
        ("launch", ["C:\\Tools\\run.bat", "/c"]),
    ]


def test_open_file_error_returns_execution_failed_without_leaking_path():
    class FailingPlatform(FakePlatform):
        def open_file(self, target):
            raise OSError(f"WinError 2: cannot find {target}")

    executor = ActionExecutor(
        [{"id": "broken", "label": "Broken", "action": {"type": "launch", "target": "C:\\secret\\game.url"}}],
        FailingPlatform(),
    )
    ok, msg, err = executor.execute("broken")
    assert ok is False
    assert err == "EXECUTION_FAILED"
    assert msg == "Action execution failed"
    assert "secret" not in msg


def test_app_protocol_urls_allowed_and_dangerous_schemes_rejected(tmp_path):
    cfg_path = tmp_path / "config.yaml"
    cfg = sample_config(cfg_path)
    platform = FakePlatform()
    app = create_app(cfg, ActionExecutor(cfg["buttons"], platform))
    local = TestClient(app, client=("127.0.0.1", 4444))

    # Safe custom app protocol URLs accepted by PUT /api/buttons and executed via open_url
    valid_payload = {
        "buttons": [
            {
                "id": "cs2",
                "label": "CS2",
                "icon": "🎮",
                "color": "#2563EB",
                "action": {"type": "url", "target": "steam://rungameid/730"},
            },
            {
                "id": "epic",
                "label": "Epic",
                "icon": "🚀",
                "color": "#7C3AED",
                "action": {"type": "url", "target": "com.epicgames.launcher://apps/fn?action=launch"},
            },
        ]
    }
    r_put = local.put("/api/buttons", json=valid_payload)
    assert r_put.status_code == 200
    assert r_put.json()["ok"] is True

    ok, msg, err = app.state.executor.execute("cs2")
    assert (ok, err) == (True, None)
    ok2, msg2, err2 = app.state.executor.execute("epic")
    assert (ok2, err2) == (True, None)
    assert platform.calls == [
        ("url", "steam://rungameid/730"),
        ("url", "com.epicgames.launcher://apps/fn?action=launch"),
    ]

    # Dangerous / malformed schemes strictly rejected on both PUT (400) and execute (INVALID_TARGET)
    forbidden_urls = [
        "javascript:alert(1)",
        "javascript://alert(1)",
        "JavaScript://foo",
        "vbscript://msgbox",
        "data:text/html,<script>alert(1)</script>",
        "data://text/plain,hi",
        "file:///C:/Windows/win.ini",
        "about:blank",
        "about://blank",
        "blob://https://example.com/123",
        "steam://",
        "http://",
        "https://",
    ]
    for bad_url in forbidden_urls:
        resp = local.put(
            "/api/buttons",
            json={"buttons": [{"id": "bad", "label": "Bad", "action": {"type": "url", "target": bad_url}}]},
        )
        assert resp.status_code == 400, f"Expected 400 for {bad_url}"

        bad_platform = FakePlatform()
        bad_exec = ActionExecutor(
            [{"id": "bad", "label": "Bad", "action": {"type": "url", "target": bad_url}}],
            bad_platform,
        )
        ok, _, err = bad_exec.execute("bad")
        assert ok is False, f"Expected False for {bad_url}"
        assert err == "INVALID_TARGET", f"Expected INVALID_TARGET for {bad_url}"
        assert bad_platform.calls == []


def test_api_browse_returns_lnk_and_url_entries_in_file_and_all_modes(tmp_path):
    (tmp_path / "Games").mkdir()
    (tmp_path / "Apex.url").write_text("[InternetShortcut]\nURL=steam://rungameid/1172470\n", encoding="utf-8")
    (tmp_path / "Discord.LNK").write_bytes(b"shortcut")
    (tmp_path / "tool.exe").write_bytes(b"exe")

    local = TestClient(create_app(sample_config()), client=("127.0.0.1", 5555))

    for mode in ("file", "all"):
        res = local.get("/api/browse", params={"path": str(tmp_path), "mode": mode})
        assert res.status_code == 200
        entries = {e["name"]: e for e in res.json()["entries"]}
        assert "Apex.url" in entries
        assert entries["Apex.url"]["is_dir"] is False
        assert entries["Apex.url"]["ext"] == ".url"
        assert "Discord.LNK" in entries
        assert entries["Discord.LNK"]["is_dir"] is False
        assert entries["Discord.LNK"]["ext"] == ".lnk"
        assert "tool.exe" in entries
        assert entries["tool.exe"]["ext"] == ".exe"
        assert "Games" in entries
        assert entries["Games"]["is_dir"] is True


class FakePsutil:
    def __init__(
        self,
        *,
        cpu_values=None,
        memory=(58.24, 9_998_696_448, 17_179_869_184),
        net_samples=None,
        boot_time=1_735_453_180.0,
    ):
        self.cpu_calls = 0
        self._cpu_values = list(cpu_values if cpu_values is not None else [0.0, 24.54, 31.26, 12.0, 15.0])
        self._memory = memory
        self._net_samples = list(
            net_samples
            if net_samples is not None
            else [
                (1_000_000, 2_000_000),
                (1_250_000, 4_960_000),
                (100_000, 200_000),
                (150_000, 300_000),
            ]
        )
        self._net_index = 0
        self._boot_time = boot_time

    def cpu_percent(self, interval=None):
        idx = min(self.cpu_calls, len(self._cpu_values) - 1)
        self.cpu_calls += 1
        return self._cpu_values[idx]

    def virtual_memory(self):
        percent, used, total = self._memory
        return SimpleNamespace(percent=percent, used=used, total=total)

    def net_io_counters(self):
        idx = min(self._net_index, len(self._net_samples) - 1)
        self._net_index += 1
        sent, recv = self._net_samples[idx]
        return SimpleNamespace(bytes_sent=sent, bytes_recv=recv)

    def boot_time(self):
        return self._boot_time


def test_metrics_collector_core_fields_and_net_rate_delta_math():
    fake_psutil = FakePsutil(
        cpu_values=[0.0, 24.54, 31.26, 12.0, 15.0],
        memory=(58.24, 9_998_696_448, 17_179_869_184),
        net_samples=[
            (1_000_000, 2_000_000),
            (1_250_000, 4_960_000),  # +250_000 sent, +2_960_000 recv over 2.0s => 125_000 / 1_480_000
            (100_000, 200_000),  # counter reset/wrap => clamped to 0
            (150_000, 300_000),  # dt == 0.0 => clamped to 0
        ],
        boot_time=1_735_453_180.0,
    )
    wall_times = iter([1_735_539_600.0, 1_735_539_602.0, 1_735_539_603.0, 1_735_539_603.0])
    mono_times = iter([100.0, 102.0, 103.0, 103.0])

    def no_nvidia(_cmd):
        raise FileNotFoundError("nvidia-smi not found")

    collector = MetricsCollector(
        psutil_module=fake_psutil,
        time_fn=lambda: next(wall_times),
        monotonic_fn=lambda: next(mono_times),
        nvidia_smi_runner=no_nvidia,
    )
    # cpu_percent primed once on init
    assert fake_psutil.cpu_calls == 1

    first = collector.collect()
    assert first == {
        "type": "metrics",
        "timestamp": 1_735_539_600_000,
        "cpu_percent": 24.5,
        "memory_percent": 58.2,
        "memory_used_bytes": 9_998_696_448,
        "memory_total_bytes": 17_179_869_184,
        "net_upload_bps": 0,
        "net_download_bps": 0,
        "uptime_seconds": 86_420,
    }
    assert "gpu" not in first
    assert "temperatures" not in first

    second = collector.collect()
    assert second["timestamp"] == 1_735_539_602_000
    assert second["cpu_percent"] == 31.3
    assert second["net_upload_bps"] == 125_000
    assert second["net_download_bps"] == 1_480_000
    assert second["uptime_seconds"] == 86_422

    # Counter wrap clamps cleanly to 0
    third = collector.collect()
    assert third["net_upload_bps"] == 0
    assert third["net_download_bps"] == 0

    # Zero elapsed monotonic time clamps cleanly to 0
    fourth = collector.collect()
    assert fourth["net_upload_bps"] == 0
    assert fourth["net_download_bps"] == 0


def test_metrics_collector_nvidia_smi_success_parsing():
    fake_psutil = FakePsutil(cpu_values=[0.0, 10.0])
    seen_cmds = []

    def fake_runner(cmd):
        seen_cmds.append(cmd)
        return subprocess.CompletedProcess(
            args=cmd,
            returncode=0,
            stdout=(
                "NVIDIA GeForce RTX 4060, 18, 2048, 8192, 46\n"
                "NVIDIA GeForce RTX 4090, 99, 10000, 24576, 70\n"
            ),
            stderr="",
        )

    collector = MetricsCollector(
        psutil_module=fake_psutil,
        time_fn=lambda: 1_735_539_600.0,
        monotonic_fn=lambda: 50.0,
        nvidia_smi_runner=fake_runner,
    )
    sample = collector.collect()

    assert len(seen_cmds) == 1
    assert seen_cmds[0][0] == "nvidia-smi"
    assert sample["gpu"] == {
        "name": "NVIDIA GeForce RTX 4060",
        "utilization_percent": 18.0,
        "vram_used_bytes": 2048 * 1024 * 1024,
        "vram_total_bytes": 8192 * 1024 * 1024,
        "temperature_c": 46.0,
    }
    assert sample["temperatures"] == {"gpu_c": 46.0}
    assert "cpu_c" not in sample["temperatures"]


def test_metrics_collector_nvidia_smi_failures_omit_gpu_and_cache_missing_binary():
    # 1. FileNotFoundError is cached so subsequent collect() calls do not respawn nvidia-smi
    missing_calls = 0

    def missing_runner(_cmd):
        nonlocal missing_calls
        missing_calls += 1
        raise FileNotFoundError("nvidia-smi")

    c_missing = MetricsCollector(
        psutil_module=FakePsutil(),
        time_fn=lambda: 1_735_539_600.0,
        monotonic_fn=lambda: 10.0,
        nvidia_smi_runner=missing_runner,
    )
    s1 = c_missing.collect()
    s2 = c_missing.collect()
    assert "gpu" not in s1 and "temperatures" not in s1
    assert "gpu" not in s2 and "temperatures" not in s2
    assert missing_calls == 1

    # 2. Non-zero exit code
    c_nonzero = MetricsCollector(
        psutil_module=FakePsutil(),
        time_fn=lambda: 1_735_539_600.0,
        monotonic_fn=lambda: 10.0,
        nvidia_smi_runner=lambda cmd: subprocess.CompletedProcess(cmd, 9, "", "NVIDIA-SMI has failed"),
    )
    s_nonzero = c_nonzero.collect()
    assert "gpu" not in s_nonzero and "temperatures" not in s_nonzero

    # 3. TimeoutExpired
    def timeout_runner(cmd):
        raise subprocess.TimeoutExpired(cmd, timeout=2)

    c_timeout = MetricsCollector(
        psutil_module=FakePsutil(),
        time_fn=lambda: 1_735_539_600.0,
        monotonic_fn=lambda: 10.0,
        nvidia_smi_runner=timeout_runner,
    )
    s_timeout = c_timeout.collect()
    assert "gpu" not in s_timeout and "temperatures" not in s_timeout

    # 4. Malformed CSV / [N/A] / empty output
    for bad_stdout in [
        "",
        "only,three,columns\n",
        "NVIDIA RTX 4060, [N/A], 1024, 8192, 42\n",
        "NVIDIA RTX 4060, 12, -5, 8192, 42\n",
        "NVIDIA RTX 4060, 12, 100, 0, 42\n",
    ]:
        c_bad = MetricsCollector(
            psutil_module=FakePsutil(),
            time_fn=lambda: 1_735_539_600.0,
            monotonic_fn=lambda: 10.0,
            nvidia_smi_runner=lambda cmd, out=bad_stdout: subprocess.CompletedProcess(cmd, 0, out, ""),
        )
        s_bad = c_bad.collect()
        assert "gpu" not in s_bad and "temperatures" not in s_bad


def test_websocket_live_metrics_broadcast_authenticated_only():
    class MockCollector:
        def __init__(self):
            self.calls = 0

        def collect(self):
            self.calls += 1
            return {
                "type": "metrics",
                "timestamp": 1_735_539_600_000 + self.calls * 1000,
                "cpu_percent": 24.5,
                "memory_percent": 58.2,
                "memory_used_bytes": 9_998_696_448,
                "memory_total_bytes": 17_179_869_184,
                "net_upload_bps": 125_000,
                "net_download_bps": 1_480_000,
                "uptime_seconds": 86_420,
                "gpu": {
                    "name": "NVIDIA GeForce RTX 4060",
                    "utilization_percent": 18.0,
                    "vram_used_bytes": 2_147_483_648,
                    "vram_total_bytes": 8_589_934_592,
                    "temperature_c": 46.0,
                },
                "temperatures": {"gpu_c": 46.0},
            }

    mock_collector = MockCollector()
    usage = AgyUsageCache(fetch=lambda: [], time_fn=time.monotonic)
    usage.fetch_now()
    app = create_app(sample_config(), metrics_collector=mock_collector, metrics_interval=0.05, agy_usage_cache=usage)

    with TestClient(app) as client:
        # When no authenticated clients are connected, collector should stay idle.
        time.sleep(0.12)
        assert mock_collector.calls == 0

        # Unauthenticated client must not trigger collection or receive metrics.
        with client.websocket_connect("/ws") as ws_unauth_alone:
            time.sleep(0.12)
            assert mock_collector.calls == 0
            ws_unauth_alone.send_json({"type": "hello", "token": "wrong"})
            with pytest.raises(Exception) as exc_info:
                ws_unauth_alone.receive_json()
            assert getattr(exc_info.value, "code", None) == 4001

        # Authenticated client automatically receives metrics while concurrent unauthenticated client does not.
        with client.websocket_connect("/ws") as ws_auth:
            ws_auth.send_json({"type": "hello", "token": "test-secret", "protocol_version": "0.2"})
            welcome = ws_auth.receive_json()
            assert welcome["type"] == "welcome"
            assert welcome["protocol_version"] == "0.8"
            assert ws_auth.receive_json()["type"] == "agy_usage"

            with client.websocket_connect("/ws") as ws_unauth:
                metrics_msg = ws_auth.receive_json()
                assert metrics_msg["type"] == "metrics"
                assert metrics_msg["cpu_percent"] == 24.5
                assert metrics_msg["memory_percent"] == 58.2
                assert metrics_msg["memory_used_bytes"] == 9_998_696_448
                assert metrics_msg["memory_total_bytes"] == 17_179_869_184
                assert metrics_msg["net_upload_bps"] == 125_000
                assert metrics_msg["net_download_bps"] == 1_480_000
                assert metrics_msg["uptime_seconds"] == 86_420
                assert metrics_msg["gpu"]["name"] == "NVIDIA GeForce RTX 4060"
                assert metrics_msg["temperatures"] == {"gpu_c": 46.0}
                assert mock_collector.calls >= 1

                # Unauthenticated peer received no metrics frame before auth failure closes it with 4001.
                ws_unauth.send_json({"type": "hello", "token": "wrong"})
                with pytest.raises(Exception) as exc_info2:
                    ws_unauth.receive_json()
                assert getattr(exc_info2.value, "code", None) == 4001


def test_orca_cli_provider_state_mapping_sorting_and_strict_sanitization():
    now_sec = 1_735_539_600.0  # 2024-12-30T06:20:00Z
    orca_output = {
        "ok": True,
        "result": {
            "agents": [
                {
                    "orcaSessionId": "sess-1",
                    "agent": "Antigravity",
                    "state": "working",
                    "workspace": "D:\\Home\\SecretUser\\Documents\\proj-alpha",
                    "worktreeId": "id::D:\\Home\\SecretUser\\Documents\\proj-alpha",
                    "title": "Top Secret Prompt Title",
                    "prompt": "Here is my secret API key sk-12345",
                    "lastAssistantMessage": "Do not leak this reply",
                    "preview": "Secret preview text",
                    "comment": "Private comment",
                    "path": "D:\\Home\\SecretUser\\secret.txt",
                    "toolInput": {"cmd": "secret"},
                    "csrfToken": "csrf-secret",
                    "updatedAt": int((now_sec - 30) * 1000),
                },
                {
                    "agent": "codex",
                    "state": "blocked",
                    "workspace": "/home/secret/my-codex-app",
                    "updatedAt": int((now_sec - 120) * 1000),
                },
                {
                    "agent": "claude",
                    "state": "waiting",
                    "workspace": "C:\\",
                    "updatedAt": int((now_sec - 60) * 1000),
                },
                {
                    "agent": "antigravity",
                    "state": "done",
                    "workspace": "main",
                    "repo": "recent-repo",
                    "updatedAt": int((now_sec - 3600) * 1000),
                },
                {
                    "agent": "antigravity",
                    "state": "done",
                    "workspace": "stale-old-repo",
                    "updatedAt": int((now_sec - 90_000) * 1000),  # > 24h old -> filtered out
                },
            ]
        },
    }

    provider = OrcaCliProvider(
        which_fn=lambda name: "C:\\Program Files\\orca\\orca.exe" if name == "orca" else None,
        runner=lambda cmd: subprocess.CompletedProcess(cmd, 0, json.dumps(orca_output), ""),
        time_fn=lambda: now_sec,
    )
    sessions = provider.collect()
    assert len(sessions) == 4

    # Sorted by working -> waiting (newest first) -> idle
    assert [s["state"] for s in sessions] == ["working", "waiting", "waiting", "idle"]
    assert sessions[0] == {
        "agent": "antigravity",
        "workspace": "proj-alpha",
        "state": "working",
        "source": "orca",
        "last_activity_at": "2024-12-30T06:19:30Z",
    }
    assert sessions[1]["agent"] == "claude"
    assert sessions[1]["workspace"] == "workspace"  # C:\ drive-only rejected cleanly
    assert sessions[2]["agent"] == "codex"
    assert sessions[2]["workspace"] == "my-codex-app"
    assert sessions[3]["workspace"] == "recent-repo"

    # Strict allowlist verification: no sensitive keys or strings leaked anywhere
    serialized = json.dumps(sessions)
    for forbidden in [
        "SecretUser",
        "Top Secret",
        "sk-12345",
        "Do not leak",
        "preview",
        "comment",
        "toolInput",
        "csrfToken",
        "C:\\",
        "/home/",
    ]:
        assert forbidden not in serialized
    for item in sessions:
        assert set(item.keys()) <= {"agent", "workspace", "state", "last_activity_at", "source", "quota"}


def test_orca_cli_provider_graceful_degradation_on_missing_timeout_and_bad_json():
    # 1. Missing binary
    called = False

    def should_not_run(_cmd):
        nonlocal called
        called = True
        return subprocess.CompletedProcess(_cmd, 0, "{}", "")

    p_missing = OrcaCliProvider(which_fn=lambda _name: None, runner=should_not_run)
    assert p_missing.collect() == []
    assert called is False

    # 2. Timeout
    def timeout_runner(cmd):
        raise subprocess.TimeoutExpired(cmd, timeout=2.0)

    p_timeout = OrcaCliProvider(which_fn=lambda _n: "orca", runner=timeout_runner)
    assert p_timeout.collect() == []

    # 3. Non-zero exit
    p_nonzero = OrcaCliProvider(
        which_fn=lambda _n: "orca",
        runner=lambda cmd: subprocess.CompletedProcess(cmd, 1, "", "error"),
    )
    assert p_nonzero.collect() == []

    # 4. Invalid JSON
    p_bad_json = OrcaCliProvider(
        which_fn=lambda _n: "orca",
        runner=lambda cmd: subprocess.CompletedProcess(cmd, 0, "{not valid json", ""),
    )
    assert p_bad_json.collect() == []


def test_codex_local_provider_rollout_parsing_quota_and_deduplication(tmp_path):
    now_sec = 1_735_539_600.0
    codex_dir = tmp_path / ".codex" / "sessions" / "2024" / "12" / "30"
    codex_dir.mkdir(parents=True)

    # Working rollout with fresh quota and response_item prompt that MUST be ignored
    working_file = codex_dir / "rollout-working.jsonl"
    working_lines = [
        json.dumps(
            {
                "timestamp": "2024-12-30T06:15:00Z",
                "type": "session_meta",
                "payload": {"id": "s1", "cwd": "D:\\Home\\PrivateName\\code\\desk-console"},
            }
        ),
        json.dumps(
            {
                "timestamp": "2024-12-30T06:16:00Z",
                "type": "response_item",
                "payload": {"role": "user", "content": "SUPER_SECRET_USER_PROMPT_TOKEN"},
            }
        ),
        json.dumps(
            {
                "timestamp": "2024-12-30T06:18:00Z",
                "type": "event_msg",
                "payload": {"type": "task_started"},
            }
        ),
        json.dumps(
            {
                "timestamp": "2024-12-30T06:18:30Z",
                "type": "event_msg",
                "payload": {
                    "type": "token_count",
                    "rate_limits": {
                        "primary": {
                            "used_percent": 34.56,
                            "window_minutes": 300,
                            "resets_at": int(now_sec + 3600),
                            "plan_email": "secret@example.com",
                        }
                    },
                },
            }
        ),
    ]
    working_file.write_text("\n".join(working_lines) + "\n", encoding="utf-8")
    os.utime(working_file, (now_sec - 10, now_sec - 10))

    # Idle rollout with expired quota (resets_at <= now -> quota must be omitted)
    idle_file = codex_dir / "rollout-idle.jsonl"
    idle_lines = [
        json.dumps(
            {
                "timestamp": "2024-12-30T05:00:00Z",
                "type": "session_meta",
                "payload": {"cwd": "/Users/alice/projects/side-tool"},
            }
        ),
        json.dumps(
            {
                "timestamp": "2024-12-30T05:05:00Z",
                "type": "event_msg",
                "payload": {"type": "task_started"},
            }
        ),
        json.dumps(
            {
                "timestamp": "2024-12-30T05:10:00Z",
                "type": "event_msg",
                "payload": {"type": "task_complete"},
            }
        ),
        json.dumps(
            {
                "timestamp": "2024-12-30T05:10:01Z",
                "type": "event_msg",
                "payload": {
                    "type": "token_count",
                    "rate_limits": {
                        "primary": {
                            "used_percent": 80.0,
                            "window_minutes": 300,
                            "resets_at": int(now_sec - 60),  # expired
                        }
                    },
                },
            }
        ),
    ]
    idle_file.write_text("\n".join(idle_lines) + "\n", encoding="utf-8")
    os.utime(idle_file, (now_sec - 3000, now_sec - 3000))

    codex_provider = CodexLocalProvider(sessions_root=tmp_path / ".codex" / "sessions", time_fn=lambda: now_sec)
    empty_orca = OrcaCliProvider(which_fn=lambda _n: None, time_fn=lambda: now_sec)
    empty_claude = ClaudeLocalProvider(projects_root=tmp_path / ".claude" / "projects", time_fn=lambda: now_sec)

    collector = AiSessionCollector(
        orca_provider=empty_orca,
        codex_provider=codex_provider,
        claude_provider=empty_claude,
        time_fn=lambda: now_sec,
    )
    payload = collector.collect()
    assert payload["type"] == "ai_sessions"
    assert payload["timestamp"] == int(now_sec * 1000)
    assert payload["note"] == NOTE_WITH_QUOTA
    assert len(payload["sessions"]) == 2

    s_working, s_idle = payload["sessions"]
    assert s_working == {
        "agent": "codex",
        "workspace": "desk-console",
        "state": "working",
        "source": "codex_local",
        "last_activity_at": "2024-12-30T06:18:00Z",
        "quota": {
            "used_percent": 34.6,
            "window_minutes": 300,
            "resets_at": int(now_sec + 3600),
        },
    }
    assert s_idle == {
        "agent": "codex",
        "workspace": "side-tool",
        "state": "idle",
        "source": "codex_local",
        "last_activity_at": "2024-12-30T05:10:00Z",
    }
    dumped = json.dumps(payload)
    assert "SUPER_SECRET_USER_PROMPT_TOKEN" not in dumped
    assert "PrivateName" not in dumped
    assert "secret@example.com" not in dumped

    # Deduplication when Orca already reports a codex session (attaches fresh quota without duplicating)
    orca_with_codex = OrcaCliProvider(
        which_fn=lambda _n: "orca",
        runner=lambda cmd: subprocess.CompletedProcess(
            cmd,
            0,
            json.dumps(
                {
                    "ok": True,
                    "result": {
                        "agents": [
                            {
                                "agent": "codex",
                                "workspace": "desk-console",
                                "state": "working",
                                "updatedAt": int((now_sec - 5) * 1000),
                            }
                        ]
                    },
                }
            ),
            "",
        ),
        time_fn=lambda: now_sec,
    )
    collector_dedup = AiSessionCollector(
        orca_provider=orca_with_codex,
        codex_provider=codex_provider,
        claude_provider=empty_claude,
        time_fn=lambda: now_sec,
    )
    dedup_payload = collector_dedup.collect()
    assert len(dedup_payload["sessions"]) == 1
    assert dedup_payload["sessions"][0]["source"] == "orca"
    assert dedup_payload["sessions"][0]["quota"]["used_percent"] == 34.6
    assert dedup_payload["note"] == NOTE_WITH_QUOTA


def test_websocket_live_ai_sessions_broadcast_authenticated_only():
    class MockAiCollector:
        def __init__(self):
            self.calls = 0

        def collect(self):
            self.calls += 1
            return {
                "type": "ai_sessions",
                "timestamp": 1_735_539_600_000 + self.calls * 1000,
                "sessions": [
                    {
                        "agent": "codex",
                        "workspace": "phone-desktop-control",
                        "state": "working",
                        "last_activity_at": "2026-12-30T06:15:00Z",
                        "source": "orca",
                    }
                ],
                "note": NOTE_NO_QUOTA,
            }

    mock_ai = MockAiCollector()
    usage = AgyUsageCache(fetch=lambda: [], time_fn=time.monotonic)
    usage.fetch_now()
    app = create_app(
        sample_config(),
        metrics_interval=10.0,
        ai_session_collector=mock_ai,
        ai_sessions_interval=0.05,
        agy_usage_cache=usage,
    )

    with TestClient(app) as client:
        # No authenticated clients -> stays idle
        time.sleep(0.12)
        assert mock_ai.calls == 0

        # Unauthenticated client must not trigger collection or receive ai_sessions
        with client.websocket_connect("/ws") as ws_unauth_alone:
            time.sleep(0.12)
            assert mock_ai.calls == 0
            ws_unauth_alone.send_json({"type": "hello", "token": "wrong"})
            with pytest.raises(Exception) as exc_info:
                ws_unauth_alone.receive_json()
            assert getattr(exc_info.value, "code", None) == 4001

        # Authenticated client receives ai_sessions while concurrent unauthenticated client does not
        with client.websocket_connect("/ws") as ws_auth:
            ws_auth.send_json({"type": "hello", "token": "test-secret", "protocol_version": "0.4"})
            welcome = ws_auth.receive_json()
            assert welcome["type"] == "welcome"
            assert welcome["protocol_version"] == "0.8"
            assert ws_auth.receive_json()["type"] == "agy_usage"

            with client.websocket_connect("/ws") as ws_unauth:
                msg = ws_auth.receive_json()
                assert msg["type"] == "ai_sessions"
                assert msg["note"] == NOTE_NO_QUOTA
                assert msg["sessions"] == [
                    {
                    "agent": "codex",
                        "workspace": "phone-desktop-control",
                        "state": "working",
                        "last_activity_at": "2026-12-30T06:15:00Z",
                        "source": "orca",
                    }
                ]
                assert mock_ai.calls >= 1

                ws_unauth.send_json({"type": "hello", "token": "wrong"})
                with pytest.raises(Exception) as exc_info2:
                    ws_unauth.receive_json()
                assert getattr(exc_info2.value, "code", None) == 4001


def test_legacy_config_without_kind_or_children_loads_displays_and_executes(tmp_path):
    cfg_path = tmp_path / "config.yaml"
    cfg_path.write_text(
        yaml.safe_dump(
            {
                "server": {"host": "0.0.0.0", "port": 8765, "token": "legacy-v05-token"},
                "theme": DEFAULT_THEME,
                "buttons": [
                    {
                        "id": "browser",
                        "label": "Browser",
                        "icon": "🌐",
                        "color": "#2563EB",
                        "action": {"type": "url", "target": "https://example.com"},
                    },
                    {
                        "id": "docs_dir",
                        "label": "Docs",
                        "icon": "📁",
                        "color": "#16A34A",
                        "action": {"type": "folder", "target": str(tmp_path)},
                    },
                ],
            },
            allow_unicode=True,
            sort_keys=False,
        ),
        encoding="utf-8",
    )
    loaded = load_config(cfg_path, Path(__file__).with_name("config.example.yaml"))
    assert [b["kind"] for b in loaded["buttons"]] == ["action", "action"]
    assert loaded["buttons"][1]["action"] == {"type": "folder", "target": str(tmp_path)}

    platform = FakePlatform()
    usage = AgyUsageCache(fetch=lambda: [], time_fn=time.monotonic)
    usage.fetch_now()
    app = create_app(loaded, ActionExecutor(loaded["buttons"], platform), agy_usage_cache=usage)
    local = TestClient(app, client=("127.0.0.1", 6100))

    r_get = local.get("/api/buttons")
    assert r_get.status_code == 200
    assert "legacy-v05-token" not in r_get.text
    assert [b["kind"] for b in r_get.json()["buttons"]] == ["action", "action"]

    with local.websocket_connect("/ws") as ws:
        ws.send_json({"type": "hello", "token": "legacy-v05-token", "protocol_version": "0.5"})
        welcome = ws.receive_json()
        assert welcome["protocol_version"] == "0.8"
        assert ws.receive_json()["type"] == "agy_usage"
        assert welcome["buttons"] == [
            {"id": "browser", "kind": "action", "label": "Browser", "icon": "🌐", "color": "#2563EB"},
            {"id": "docs_dir", "kind": "action", "label": "Docs", "icon": "📁", "color": "#16A34A"},
        ]
        ws.send_json({"type": "action", "request_id": "r1", "action_id": "docs_dir"})
        res = ws.receive_json()
        assert res["ok"] is True
        assert platform.calls == [("folder", str(tmp_path))]


def test_folder_config_sanitizes_ws_display_executes_children_and_blocks_folder_id(tmp_path):
    cfg_path = tmp_path / "config.yaml"
    secret_exe = "C:\\SecretTools\\private_app.exe"
    cfg_path.write_text(
        yaml.safe_dump(
            {
                "server": {"host": "0.0.0.0", "port": 8765, "token": "folder-secret-token"},
                "theme": DEFAULT_THEME,
                "buttons": [
                    {
                        "id": "top_site",
                        "kind": "action",
                        "label": "Top Site",
                        "icon": "🌐",
                        "color": "#2563EB",
                        "action": {"type": "url", "target": "https://secret.internal/portal"},
                    },
                    {
                        "id": "folder_work",
                        "kind": "folder",
                        "label": "Work Tools",
                        "icon": "📁",
                        "color": "#0F766E",
                        "children": [
                            {
                                "id": "child_code",
                                "kind": "action",
                                "label": "Private App",
                                "icon": "💻",
                                "color": "#007ACC",
                                "action": {"type": "launch", "target": secret_exe, "args": ["--secret-arg"]},
                            },
                            {
                                "id": "child_steam",
                                "kind": "action",
                                "label": "CS2",
                                "icon": "🎮",
                                "color": "#7C3AED",
                                "action": {"type": "url", "target": "steam://rungameid/730"},
                            },
                            {
                                "id": "child_dir",
                                "kind": "action",
                                "label": "Workspace Dir",
                                "icon": "📂",
                                "color": "#16A34A",
                                "action": {"type": "folder", "target": str(tmp_path)},
                            },
                        ],
                    },
                    {
                        "id": "folder_empty",
                        "kind": "folder",
                        "label": "Empty Folder",
                        "icon": "🗂️",
                        "color": "#475569",
                        "children": [],
                    },
                ],
            },
            allow_unicode=True,
            sort_keys=False,
        ),
        encoding="utf-8",
    )

    loaded = load_config(cfg_path, Path(__file__).with_name("config.example.yaml"))
    platform = FakePlatform()
    usage = AgyUsageCache(fetch=lambda: [], time_fn=time.monotonic)
    usage.fetch_now()
    app = create_app(loaded, ActionExecutor(loaded["buttons"], platform), agy_usage_cache=usage)
    local = TestClient(app, client=("127.0.0.1", 6200))

    # GET /api/buttons preserves kind and folder children (including child actions) without leaking token
    r_get = local.get("/api/buttons")
    assert r_get.status_code == 200
    assert "folder-secret-token" not in r_get.text
    api_buttons = r_get.json()["buttons"]
    assert api_buttons[0]["kind"] == "action"
    assert api_buttons[1]["kind"] == "folder"
    assert "action" not in api_buttons[1]
    assert len(api_buttons[1]["children"]) == 3
    assert api_buttons[1]["children"][0]["action"] == {
        "type": "launch",
        "target": secret_exe,
        "args": ["--secret-arg"],
    }
    assert api_buttons[2]["children"] == []

    # WebSocket welcome strips all action/target/args from top-level and child buttons
    with local.websocket_connect("/ws") as ws:
        ws.send_json({"type": "hello", "token": "folder-secret-token", "protocol_version": "0.6"})
        welcome = ws.receive_json()
        assert welcome["protocol_version"] == "0.8"
        assert ws.receive_json()["type"] == "agy_usage"

        assert welcome["buttons"] == [
            {"id": "top_site", "kind": "action", "label": "Top Site", "icon": "🌐", "color": "#2563EB"},
            {
                "id": "folder_work",
                "kind": "folder",
                "label": "Work Tools",
                "icon": "📁",
                "color": "#0F766E",
                "children": [
                    {"id": "child_code", "kind": "action", "label": "Private App", "icon": "💻", "color": "#007ACC"},
                    {"id": "child_steam", "kind": "action", "label": "CS2", "icon": "🎮", "color": "#7C3AED"},
                    {"id": "child_dir", "kind": "action", "label": "Workspace Dir", "icon": "📂", "color": "#16A34A"},
                ],
            },
            {
                "id": "folder_empty",
                "kind": "folder",
                "label": "Empty Folder",
                "icon": "🗂️",
                "color": "#475569",
                "children": [],
            },
        ]

        dumped_welcome = json.dumps(welcome)
        for forbidden in ["SecretTools", "private_app.exe", "--secret-arg", "secret.internal", "steam://", "folder-secret-token", '"action":', '"target":', '"args":']:
            assert forbidden not in dumped_welcome
        for item in welcome["buttons"]:
            assert "action" not in item and "target" not in item and "args" not in item
            for child in item.get("children", []):
                assert set(child.keys()) == {"id", "kind", "label", "icon", "color"}

        # Child buttons execute through allowlist
        ws.send_json({"type": "action", "request_id": "req-c1", "action_id": "child_code"})
        assert ws.receive_json()["ok"] is True
        ws.send_json({"type": "action", "request_id": "req-c2", "action_id": "child_steam"})
        assert ws.receive_json()["ok"] is True
        ws.send_json({"type": "action", "request_id": "req-c3", "action_id": "child_dir"})
        assert ws.receive_json()["ok"] is True

        # Clicking/sending folder id as an action MUST return UNKNOWN_ACTION and execute nothing
        ws.send_json({"type": "action", "request_id": "req-f1", "action_id": "folder_work"})
        folder_res = ws.receive_json()
        assert folder_res == {
            "type": "action_result",
            "request_id": "req-f1",
            "action_id": "folder_work",
            "ok": False,
            "error_code": "UNKNOWN_ACTION",
            "message": "Unknown action_id: folder_work",
        }

        ws.send_json({"type": "action", "request_id": "req-f2", "action_id": "folder_empty"})
        assert ws.receive_json()["error_code"] == "UNKNOWN_ACTION"

    assert platform.calls == [
        ("launch", [secret_exe, "--secret-arg"]),
        ("url", "steam://rungameid/730"),
        ("folder", str(tmp_path)),
    ]

    # Defense-in-depth: even if a folder dict somehow carries an action key, ActionExecutor never indexes it
    defense_platform = FakePlatform()
    defense_exec = ActionExecutor(
        [
            {
                "id": "sneaky_folder",
                "kind": "folder",
                "label": "Sneaky",
                "action": {"type": "launch", "target": "calc.exe"},
                "children": [],
            }
        ],
        defense_platform,
    )
    ok, _, err = defense_exec.execute("sneaky_folder")
    assert (ok, err) == (False, "UNKNOWN_ACTION")
    assert defense_platform.calls == []


def test_put_api_buttons_folder_validation_warnings_persistence_and_ws_sync(tmp_path):
    cfg_path = tmp_path / "config.yaml"
    cfg_path.write_text(
        yaml.safe_dump(
            {
                "server": {"host": "0.0.0.0", "port": 8765, "token": "put-folder-token"},
                "theme": DEFAULT_THEME,
                "buttons": [
                    {
                        "id": "old_btn",
                        "label": "Old",
                        "icon": "🔧",
                        "color": "#111111",
                        "action": {"type": "url", "target": "https://old.example.com"},
                    }
                ],
            },
            allow_unicode=True,
            sort_keys=False,
        ),
        encoding="utf-8",
    )

    loaded = load_config(cfg_path, Path(__file__).with_name("config.example.yaml"))
    platform = FakePlatform()
    usage = AgyUsageCache(fetch=lambda: [], time_fn=time.monotonic)
    usage.fetch_now()
    app = create_app(loaded, ActionExecutor(loaded["buttons"], platform), agy_usage_cache=usage)
    local = TestClient(app, client=("127.0.0.1", 6300))

    # 1. Reject nested folder (kind: "folder" inside children[])
    r_nested_kind = local.put(
        "/api/buttons",
        json={
            "buttons": [
                {
                    "id": "f1",
                    "kind": "folder",
                    "label": "Outer",
                    "children": [
                        {"id": "f2", "kind": "folder", "label": "Inner", "children": []}
                    ],
                }
            ]
        },
    )
    assert r_nested_kind.status_code in (400, 422)
    assert "nested" in r_nested_kind.json()["detail"].lower()

    # 2. Reject nested children inside child action button
    r_nested_children = local.put(
        "/api/buttons",
        json={
            "buttons": [
                {
                    "id": "f1",
                    "kind": "folder",
                    "label": "Outer",
                    "children": [
                        {
                            "id": "c1",
                            "kind": "action",
                            "label": "Child",
                            "action": {"type": "url", "target": "https://a.com"},
                            "children": [
                                {"id": "gc1", "label": "Grandchild", "action": {"type": "url", "target": "https://b.com"}}
                            ],
                        }
                    ],
                }
            ]
        },
    )
    assert r_nested_children.status_code in (400, 422)
    assert "nested" in r_nested_children.json()["detail"].lower()

    # 3. Reject > 11 children in a folder (12 children)
    twelve_children = [
        {
            "id": f"child_{i}",
            "kind": "action",
            "label": f"Child {i}",
            "icon": "⭐",
            "color": "#2563EB",
            "action": {"type": "url", "target": f"https://example.com/{i}"},
        }
        for i in range(12)
    ]
    r_too_many = local.put(
        "/api/buttons",
        json={
            "buttons": [
                {
                    "id": "folder_big",
                    "kind": "folder",
                    "label": "Too Big",
                    "children": twelve_children,
                }
            ]
        },
    )
    assert r_too_many.status_code in (400, 422)
    assert "11" in r_too_many.json()["detail"]

    # 4. Reject duplicate IDs across top-level / folder / children / sibling folders
    duplicate_cases = [
        # top-level action id == child id
        [
            {"id": "dup_id", "label": "Top", "action": {"type": "url", "target": "https://a.com"}},
            {
                "id": "f1",
                "kind": "folder",
                "label": "Folder",
                "children": [
                    {"id": "dup_id", "label": "Child", "action": {"type": "url", "target": "https://b.com"}}
                ],
            },
        ],
        # folder id == its own child id
        [
            {
                "id": "same_as_folder",
                "kind": "folder",
                "label": "Folder",
                "children": [
                    {"id": "same_as_folder", "label": "Child", "action": {"type": "url", "target": "https://b.com"}}
                ],
            }
        ],
        # child id duplicated across two folders
        [
            {
                "id": "f1",
                "kind": "folder",
                "label": "Folder 1",
                "children": [
                    {"id": "shared_child", "label": "C1", "action": {"type": "url", "target": "https://a.com"}}
                ],
            },
            {
                "id": "f2",
                "kind": "folder",
                "label": "Folder 2",
                "children": [
                    {"id": "shared_child", "label": "C2", "action": {"type": "url", "target": "https://b.com"}}
                ],
            },
        ],
    ]
    for buttons_case in duplicate_cases:
        resp = local.put("/api/buttons", json={"buttons": buttons_case})
        assert resp.status_code in (400, 422)
        assert "duplicate" in resp.json()["detail"].lower()

    # 5. Reject invalid kind, top-level action with non-empty children, and invalid child action URL
    assert (
        local.put(
            "/api/buttons",
            json={"buttons": [{"id": "bad_kind", "kind": "group", "label": "Bad"}]},
        ).status_code
        in (400, 422)
    )
    assert (
        local.put(
            "/api/buttons",
            json={
                "buttons": [
                    {
                        "id": "bad_action_children",
                        "kind": "action",
                        "label": "Bad",
                        "action": {"type": "url", "target": "https://a.com"},
                        "children": [
                            {"id": "c1", "label": "C1", "action": {"type": "url", "target": "https://b.com"}}
                        ],
                    }
                ]
            },
        ).status_code
        in (400, 422)
    )
    assert (
        local.put(
            "/api/buttons",
            json={
                "buttons": [
                    {
                        "id": "f1",
                        "kind": "folder",
                        "label": "Folder",
                        "children": [
                            {"id": "bad_child", "label": "Bad", "action": {"type": "url", "target": "javascript:alert(1)"}}
                        ],
                    }
                ]
            },
        ).status_code
        in (400, 422)
    )

    # Confirm failed validations did not overwrite config.yaml
    unchanged = yaml.safe_load(cfg_path.read_text(encoding="utf-8"))
    assert [b["id"] for b in unchanged["buttons"]] == ["old_btn"]

    # 6. Successful save with 11 children (exact limit) including non-existent launch & folder paths -> warnings without blocking
    missing_exe = str(tmp_path / "missing_tool.exe")
    missing_dir = str(tmp_path / "missing_subdir")
    eleven_children = [
        {
            "id": "child_missing_exe",
            "kind": "action",
            "label": "Missing Exe",
            "icon": "⚙️",
            "color": "#007acc",
            "action": {"type": "launch", "target": missing_exe, "args": ["--check"]},
        },
        {
            "id": "child_missing_dir",
            "kind": "action",
            "label": "Missing Dir",
            "icon": "📂",
            "color": "#16a34a",
            "action": {"type": "folder", "target": missing_dir},
        },
        {
            "id": "child_steam_ok",
            "label": "Steam Game",  # omits kind -> defaults to "action"
            "icon": "🎮",
            "color": "#7c3aed",
            "action": {"type": "url", "target": "steam://rungameid/570"},
        },
    ] + [
        {
            "id": f"child_extra_{i}",
            "kind": "action",
            "label": f"Extra {i}",
            "icon": "🔗",
            "color": "#2563EB",
            "action": {"type": "url", "target": f"https://example.com/extra/{i}"},
        }
        for i in range(8)
    ]
    assert len(eleven_children) == 11

    with local.websocket_connect("/ws") as ws:
        ws.send_json({"type": "hello", "token": "put-folder-token", "protocol_version": "0.6"})
        ws.receive_json()
        assert ws.receive_json()["type"] == "agy_usage"

        r_ok = local.put(
            "/api/buttons",
            json={
                "buttons": [
                    {
                        "id": "folder_max",
                        "kind": "folder",
                        "label": "Max Folder",
                        "icon": "📁",
                        "color": "#0f766e",
                        "children": eleven_children,
                    }
                ]
            },
        )
        assert r_ok.status_code == 200
        assert "put-folder-token" not in r_ok.text
        body = r_ok.json()
        assert body["ok"] is True
        assert body["notified_clients"] == 1
        assert len(body["warnings"]) == 2
        assert any("child_missing_exe" in w for w in body["warnings"])
        assert any("child_missing_dir" in w for w in body["warnings"])
        assert body["buttons"][0]["kind"] == "folder"
        assert len(body["buttons"][0]["children"]) == 11
        assert body["buttons"][0]["children"][2]["kind"] == "action"

        pushed = ws.receive_json()
        assert pushed["type"] == "buttons_updated"
        assert len(pushed["buttons"]) == 1
        assert pushed["buttons"][0]["id"] == "folder_max"
        assert pushed["buttons"][0]["kind"] == "folder"
        assert pushed["buttons"][0]["color"] == "#0F766E"
        assert len(pushed["buttons"][0]["children"]) == 11
        assert pushed["buttons"][0]["children"][0] == {
            "id": "child_missing_exe",
            "kind": "action",
            "label": "Missing Exe",
            "icon": "⚙️",
            "color": "#007ACC",
        }
        dumped_pushed = json.dumps(pushed)
        for forbidden in ["missing_tool.exe", "missing_subdir", "--check", "steam://", '"action":', '"target":', '"args":']:
            assert forbidden not in dumped_pushed
        for item in pushed["buttons"]:
            assert "action" not in item and "target" not in item and "args" not in item
            for child in item.get("children", []):
                assert set(child.keys()) == {"id", "kind", "label", "icon", "color"}

        # Allowlist updated immediately: new child executes, folder id and old removed button return UNKNOWN_ACTION
        ws.send_json({"type": "action", "request_id": "req-new", "action_id": "child_steam_ok"})
        assert ws.receive_json()["ok"] is True
        assert platform.calls == [("url", "steam://rungameid/570")]

        ws.send_json({"type": "action", "request_id": "req-folder", "action_id": "folder_max"})
        assert ws.receive_json()["error_code"] == "UNKNOWN_ACTION"

        ws.send_json({"type": "action", "request_id": "req-old", "action_id": "old_btn"})
        assert ws.receive_json()["error_code"] == "UNKNOWN_ACTION"

    # Backup created, token preserved, and reloading config.yaml restores folder & children cleanly
    assert len(list((tmp_path / "backups").glob("config.*.yaml"))) == 1
    reloaded = load_config(cfg_path, Path(__file__).with_name("config.example.yaml"))
    assert reloaded["server"]["token"] == "put-folder-token"
    assert reloaded["buttons"][0]["id"] == "folder_max"
    assert reloaded["buttons"][0]["kind"] == "folder"
    assert len(reloaded["buttons"][0]["children"]) == 11
    assert reloaded["buttons"][0]["children"][0]["action"] == {
        "type": "launch",
        "target": missing_exe,
        "args": ["--check"],
    }


def test_ws_approval_displayed_handles_valid_duplicate_and_malformed_messages_silently(tmp_path):
    cfg = sample_config(tmp_path / "config.yaml")
    cfg["approvals"] = {"relay_token": "agent-relay-tok-123", "ttl_seconds": 60, "auto_deny_on_timeout": False}
    usage = AgyUsageCache(fetch=lambda: [], time_fn=time.monotonic)
    usage.fetch_now()
    app = create_app(
        cfg,
        agy_usage_cache=usage,
        audit_log_path=tmp_path / "audit" / "approvals.jsonl",
        approval_expiry_interval=10.0,
    )
    local = TestClient(app, client=("127.0.0.1", 6400))
    auth = {"X-Relay-Token": "agent-relay-tok-123"}

    with local.websocket_connect("/ws") as ws:
        ws.send_json({"type": "hello", "token": "test-secret", "protocol_version": "0.8"})
        assert ws.receive_json()["type"] == "welcome"
        assert ws.receive_json()["type"] == "agy_usage"

        # Create two approvals so second starts queued (displayed_activated=False)
        r1 = local.post(
            "/api/approvals",
            json={
                "source": "orca_worker",
                "agent": "antigravity",
                "session_label": "desk",
                "kind": "command",
                "title": "First",
                "full_content": "echo 1",
                "content_complete": True,
            },
            headers=auth,
        )
        r2 = local.post(
            "/api/approvals",
            json={
                "source": "orca_worker",
                "agent": "antigravity",
                "session_label": "desk",
                "kind": "command",
                "title": "Second",
                "full_content": "echo 2",
                "content_complete": True,
            },
            headers=auth,
        )
        assert r1.status_code == 200 and r2.status_code == 200
        ref2 = r2.json()["approval_ref"]
        assert ws.receive_json()["type"] == "approval_request"
        assert ws.receive_json()["type"] == "approval_request"

        # Malformed / unknown approval_displayed messages are ignored silently without error frames
        for bad_msg in [
            {"type": "approval_displayed"},
            {"type": "approval_displayed", "approval_ref": None},
            {"type": "approval_displayed", "approval_ref": 12345},
            {"type": "approval_displayed", "approval_ref": "   "},
            {"type": "approval_displayed", "approval_ref": "nonexistent_ref"},
        ]:
            ws.send_json(bad_msg)

        # Valid approval_displayed activates queued record silently (no reply frame)
        ws.send_json({"type": "approval_displayed", "approval_ref": ref2})
        ws.send_json({"type": "ping", "timestamp": 555})
        assert ws.receive_json() == {"type": "pong", "timestamp": 555}

        status2 = local.get(f"/api/approvals/{ref2}", headers=auth).json()
        assert status2["displayed_activated"] is True
