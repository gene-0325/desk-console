from pathlib import Path

import pytest
import yaml
from fastapi.testclient import TestClient

from actions import ActionExecutor
from agent import DEFAULT_THEME, create_app, load_config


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
    client = TestClient(create_app(cfg, ActionExecutor(cfg["buttons"], platform)))
    with client.websocket_connect("/ws") as websocket:
        websocket.send_json(
            {"type": "hello", "token": "test-secret", "app_version": "0.2.0", "protocol_version": "0.3"}
        )
        welcome = websocket.receive_json()
        assert welcome["type"] == "welcome"
        assert welcome["protocol_version"] == "0.3"
        assert welcome["theme"] == DEFAULT_THEME
        assert welcome["buttons"] == [
            {"id": "editor", "label": "Editor", "icon": "📝", "color": "#123456"},
            {"id": "site", "label": "Site", "icon": "🌐", "color": "#2563EB"},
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
    client = TestClient(create_app(cfg, ActionExecutor(cfg["buttons"], platform)))
    with client.websocket_connect("/ws") as websocket:
        websocket.send_json({"type": "hello", "token": "test-secret"})
        websocket.receive_json()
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
    assert set(stored.keys()) == {"server", "theme", "buttons"}
    assert "token" not in stored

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
    app = create_app(loaded, ActionExecutor(loaded["buttons"], platform))
    local = TestClient(app, client=("127.0.0.1", 2222))

    # GET /api/buttons never leaks token
    r_get = local.get("/api/buttons")
    assert r_get.status_code == 200
    assert "super-secret-token" not in r_get.text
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
        assert local.get("/api/buttons").json()["connected_clients"] == 1

        r_put = local.put("/api/buttons", json=payload)
        assert r_put.status_code == 200
        assert "super-secret-token" not in r_put.text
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
                {"id": "code", "label": "Code", "icon": "💻", "color": "#007ACC"},
                {"id": "empty_args_app", "label": "Notepad", "icon": "📝", "color": "#7C3AED"},
                {"id": "missing_folder", "label": "Missing", "icon": "📁", "color": "#D97706"},
            ],
            "theme": {"style": "dark_glass", "accent": "#A78BFA"},
        }

        ws.send_json({"type": "action", "request_id": "req-code", "action_id": "code"})
        res = ws.receive_json()
        assert res["ok"] is True
        assert platform.calls == [("launch", ["code.exe", "--new-window"])]

    # Disconnect cleanup verified
    assert local.get("/api/buttons").json()["connected_clients"] == 0

    # Backup created in backups/ and persisted YAML is clean
    backups = list((tmp_path / "backups").glob("config.*.yaml"))
    assert len(backups) == 1
    persisted = yaml.safe_load(cfg_path.read_text(encoding="utf-8"))
    assert set(persisted.keys()) == {"server", "theme", "buttons"}
    assert "token" not in persisted
    assert "host" not in persisted
    assert "port" not in persisted
    assert "_config_path" not in persisted
    assert persisted["server"]["token"] == "super-secret-token"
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
