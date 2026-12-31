"""Unit and integration tests for Protocol v0.7 custom button icon images."""

from __future__ import annotations

import json
import struct
import time
from pathlib import Path

import pytest
import yaml
from fastapi.testclient import TestClient

from actions import ActionExecutor
from agent import DEFAULT_THEME, create_app, load_config
from agy_usage import AgyUsageCache
from icons import (
    ICON_FILENAME_RE,
    MAX_ICON_BYTES,
    IconError,
    save_icon_bytes,
    validate_icon_bytes,
)


def make_png(width: int, height: int, *, extra_bytes: int = 0) -> bytes:
    ihdr_data = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    ihdr_chunk = struct.pack(">I", len(ihdr_data)) + b"IHDR" + ihdr_data + b"\x00\x00\x00\x00"
    iend_chunk = struct.pack(">I", 0) + b"IEND" + b"\x00\x00\x00\x00"
    padding = b"\x00" * extra_bytes
    return b"\x89PNG\r\n\x1a\n" + ihdr_chunk + iend_chunk + padding


def make_jpeg(width: int, height: int, *, sof_marker: int = 0xC0, with_app0_and_padding: bool = True) -> bytes:
    parts = [b"\xff\xd8"]
    if with_app0_and_padding:
        app0_body = b"JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00"
        parts.append(b"\xff\xe0" + struct.pack(">H", len(app0_body) + 2) + app0_body)
        # Standalone RST0 marker + extra 0xFF fill bytes before SOF
        parts.append(b"\xff\xd0\xff\xff")
    # SOF segment: length(2) + precision(1) + height(2) + width(2) + components(1) + 3 bytes component spec
    sof_body = struct.pack(">BHHBBBB", 8, height, width, 1, 1, 0x11, 0)
    parts.append(bytes([0xFF, sof_marker]) + struct.pack(">H", len(sof_body) + 2) + sof_body)
    # SOS + EOI
    parts.append(b"\xff\xda\x00\x08\x01\x01\x00\x00\x3f\x00\xff\xd9")
    return b"".join(parts)


def make_webp_vp8(width: int, height: int) -> bytes:
    # 3-byte keyframe tag (bit 0 == 0) + sync code + 16-bit LE width & height
    payload = b"\x10\x00\x00\x9d\x01\x2a" + struct.pack("<HH", width, height)
    chunk = b"VP8 " + struct.pack("<I", len(payload)) + payload
    return b"RIFF" + struct.pack("<I", 4 + len(chunk)) + b"WEBP" + chunk


def make_webp_vp8l(width: int, height: int) -> bytes:
    bits = ((width - 1) & 0x3FFF) | (((height - 1) & 0x3FFF) << 14)
    payload = b"\x2f" + struct.pack("<I", bits) + b"\x00"
    chunk = b"VP8L" + struct.pack("<I", len(payload)) + payload
    return b"RIFF" + struct.pack("<I", 4 + len(chunk)) + b"WEBP" + chunk


def make_webp_vp8x(width: int, height: int) -> bytes:
    payload = (
        b"\x00\x00\x00\x00"
        + (width - 1).to_bytes(3, "little")
        + (height - 1).to_bytes(3, "little")
    )
    chunk = b"VP8X" + struct.pack("<I", len(payload)) + payload
    return b"RIFF" + struct.pack("<I", 4 + len(chunk)) + b"WEBP" + chunk


def _make_app_for_icons(tmp_path: Path, buttons: list[dict] | None = None):
    cfg_path = tmp_path / "config.yaml"
    cfg_path.write_text(
        yaml.safe_dump(
            {
                "server": {"host": "0.0.0.0", "port": 8765, "token": "icon-secret-token"},
                "theme": DEFAULT_THEME,
                "buttons": buttons or [],
            },
            allow_unicode=True,
            sort_keys=False,
        ),
        encoding="utf-8",
    )
    loaded = load_config(cfg_path, Path(__file__).with_name("config.example.yaml"))
    usage = AgyUsageCache(fetch=lambda: [], time_fn=time.monotonic)
    usage.fetch_now()
    icons_dir = tmp_path / "icons"
    app = create_app(loaded, ActionExecutor(loaded["buttons"]), agy_usage_cache=usage, icons_dir=icons_dir)
    return app, cfg_path, icons_dir


def test_validate_icon_bytes_accepts_png_jpeg_and_all_webp_variants(tmp_path):
    samples = [
        (make_png(256, 128), "png", "image/png", 256, 128),
        (make_png(1, 1), "png", "image/png", 1, 1),
        (make_png(1024, 1024), "png", "image/png", 1024, 1024),
        (make_jpeg(320, 240, sof_marker=0xC0), "jpg", "image/jpeg", 320, 240),
        (make_jpeg(640, 480, sof_marker=0xC2), "jpg", "image/jpeg", 640, 480),
        (make_webp_vp8(512, 384), "webp", "image/webp", 512, 384),
        (make_webp_vp8l(128, 128), "webp", "image/webp", 128, 128),
        (make_webp_vp8x(1024, 768), "webp", "image/webp", 1024, 768),
    ]
    for data, ext, mime, w, h in samples:
        parsed = validate_icon_bytes(data)
        assert parsed.ext == ext
        assert parsed.mime_type == mime
        assert parsed.width == w
        assert parsed.height == h
        assert parsed.size_bytes == len(data)

        filename, saved_parsed = save_icon_bytes(tmp_path, data)
        assert ICON_FILENAME_RE.match(filename)
        assert filename.endswith(f".{ext}")
        assert saved_parsed == parsed
        assert (tmp_path / filename).read_bytes() == data


def test_validate_icon_bytes_rejects_disguised_corrupted_empty_oversize_and_bad_dimensions():
    # Empty file -> 400
    with pytest.raises(IconError) as exc_empty:
        validate_icon_bytes(b"")
    assert exc_empty.value.status_code == 400

    # Exact 512 KB allowed; 512 KB + 1 byte rejected with 413
    base_png = make_png(64, 64)
    exact_max = make_png(64, 64, extra_bytes=MAX_ICON_BYTES - len(base_png))
    assert len(exact_max) == MAX_ICON_BYTES
    assert validate_icon_bytes(exact_max).size_bytes == MAX_ICON_BYTES

    over_max = exact_max + b"\x00"
    with pytest.raises(IconError) as exc_big:
        validate_icon_bytes(over_max)
    assert exc_big.value.status_code == 413

    # Disguised / non-allowed formats / truncated headers -> 400
    bad_payloads = [
        b"plain text pretending to be png",
        b"<html><body>not an image</body></html>",
        b'<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"></svg>',
        b"GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff!\xf9",
        b"BM\x36\x00\x00\x00\x00\x00\x00\x00\x36\x00\x00\x00",
        b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR\x00\x00",  # truncated PNG
        b"\xff\xd8\xff\xd9",  # JPEG without SOF
        b"\xff\xd8\xff\xda\x00\x02\xff\xd9",  # JPEG SOS before SOF
        b"RIFF\x10\x00\x00\x00WEBP",  # truncated WebP
        b"RIFF\x14\x00\x00\x00WEBPVP8 \x0a\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x00\x01\x00",  # bad VP8 sync
        b"RIFF\x10\x00\x00\x00WEBPVP8L\x05\x00\x00\x00\x00\x00\x00\x00\x00",  # bad VP8L sig
    ]
    for payload in bad_payloads:
        with pytest.raises(IconError) as exc:
            validate_icon_bytes(payload)
        assert exc.value.status_code == 400

    # Dimension limits: 0 or >1024 rejected with 400
    for bad_dim_data in [
        make_png(0, 64),
        make_png(64, 0),
        make_png(1025, 64),
        make_png(64, 1025),
        make_jpeg(1025, 100),
        make_webp_vp8(1025, 100),
        make_webp_vp8l(1025, 100),
        make_webp_vp8x(100, 1025),
    ]:
        with pytest.raises(IconError) as exc_dim:
            validate_icon_bytes(bad_dim_data)
        assert exc_dim.value.status_code == 400


def test_icon_http_endpoints_security_upload_delete_and_serving(tmp_path):
    app, _, icons_dir = _make_app_for_icons(tmp_path)
    local = TestClient(app, client=("127.0.0.1", 7001))
    local_v6 = TestClient(app, client=("::1", 7002))
    remote = TestClient(app, client=("192.168.1.50", 7003))

    png_bytes = make_png(128, 128)
    webp_bytes = make_webp_vp8l(96, 96)

    # 1. Non-loopback strictly blocked with 403 on POST /api/icons and DELETE /api/icons/*
    assert remote.post("/api/icons", content=png_bytes).status_code == 403
    assert (
        remote.post("/api/icons", content=png_bytes, headers={"X-Forwarded-For": "127.0.0.1"}).status_code
        == 403
    )
    assert remote.delete("/api/icons/icon_0123456789abcdef.png").status_code == 403
    assert (
        remote.delete(
            "/api/icons/icon_0123456789abcdef.png",
            headers={"X-Forwarded-For": "127.0.0.1"},
        ).status_code
        == 403
    )

    # 2. Local upload ignores spoofed Content-Type and generates strict system filename
    r_upload = local.post(
        "/api/icons",
        content=png_bytes,
        headers={"Content-Type": "text/plain"},
    )
    assert r_upload.status_code == 200
    assert "icon-secret-token" not in r_upload.text
    meta = r_upload.json()
    assert meta["ok"] is True
    assert ICON_FILENAME_RE.match(meta["filename"])
    assert meta["filename"].endswith(".png")
    assert meta["url"] == f"/icons/{meta['filename']}"
    assert meta["mime_type"] == "image/png"
    assert meta["width"] == 128
    assert meta["height"] == 128
    assert meta["size_bytes"] == len(png_bytes)
    assert (icons_dir / meta["filename"]).read_bytes() == png_bytes

    # Spoofed SVG pretending to be image/png -> 400; empty -> 400; >512KB -> 413
    assert (
        local.post(
            "/api/icons",
            content=b"<svg></svg>",
            headers={"Content-Type": "image/png"},
        ).status_code
        == 400
    )
    assert local.post("/api/icons", content=b"").status_code == 400
    oversize_png = make_png(32, 32, extra_bytes=MAX_ICON_BYTES)
    assert local.post("/api/icons", content=oversize_png).status_code == 413

    # 3. GET /icons/{filename} auth, headers, traversal, and 404 checks
    url = meta["url"]

    # Loopback IPv4 & IPv6 allowed without token
    for client in (local, local_v6):
        r_get = client.get(url)
        assert r_get.status_code == 200
        assert r_get.content == png_bytes
        assert r_get.headers["content-type"] == "image/png"
        assert r_get.headers["cache-control"] == "public, max-age=31536000, immutable"
        assert r_get.headers["x-content-type-options"] == "nosniff"

    # LAN without token, wrong token, non-Bearer, or spoofed XFF -> 401
    assert remote.get(url).status_code == 401
    assert remote.get(url, headers={"X-Forwarded-For": "127.0.0.1"}).status_code == 401
    assert remote.get(url, headers={"Authorization": "Bearer wrong-token"}).status_code == 401
    assert remote.get(url, headers={"Authorization": "Basic icon-secret-token"}).status_code == 401

    # LAN with valid Bearer token -> 200 + headers
    r_lan = remote.get(url, headers={"Authorization": "Bearer icon-secret-token"})
    assert r_lan.status_code == 200
    assert r_lan.content == png_bytes
    assert r_lan.headers["content-type"] == "image/png"
    assert r_lan.headers["cache-control"] == "public, max-age=31536000, immutable"
    assert r_lan.headers["x-content-type-options"] == "nosniff"

    # Traversal and invalid filenames -> 400; missing valid filename -> 404
    for bad_path in [
        "/icons/..%2Fconfig.yaml",
        "/icons/sub/icon_0123456789abcdef.png",
        "/icons/not_valid.png",
        "/icons/icon_0123456789ABCDEF.png",
    ]:
        assert local.get(bad_path).status_code == 400
        assert (
            remote.get(bad_path, headers={"Authorization": "Bearer icon-secret-token"}).status_code
            == 400
        )

    assert local.get("/icons/icon_0000000000000000.png").status_code == 404
    assert (
        remote.get(
            "/icons/icon_0000000000000000.png",
            headers={"Authorization": "Bearer icon-secret-token"},
        ).status_code
        == 404
    )

    # 4. DELETE /api/icons/{filename} deletes unreferenced icon, returns deleted=False if already gone
    r_webp = local.post("/api/icons", content=webp_bytes)
    assert r_webp.status_code == 200
    webp_name = r_webp.json()["filename"]
    assert local.delete("/api/icons/bad_name.png").status_code == 400

    r_del = local.delete(f"/api/icons/{webp_name}")
    assert r_del.status_code == 200
    assert r_del.json() == {"ok": True, "deleted": True}
    assert not (icons_dir / webp_name).exists()

    r_del_again = local.delete(f"/api/icons/{webp_name}")
    assert r_del_again.status_code == 200
    assert r_del_again.json() == {"ok": True, "deleted": False}


def test_put_buttons_icon_image_validation_ws_broadcast_and_orphan_cleanup(tmp_path):
    app, cfg_path, icons_dir = _make_app_for_icons(tmp_path)
    local = TestClient(app, client=("127.0.0.1", 7010))

    # Upload 5 icons for testing top-level, folder, child, shared, and replacement flows
    icon_top = local.post("/api/icons", content=make_png(64, 64)).json()["filename"]
    icon_shared = local.post("/api/icons", content=make_jpeg(64, 64)).json()["filename"]
    icon_folder = local.post("/api/icons", content=make_webp_vp8(64, 64)).json()["filename"]
    icon_child = local.post("/api/icons", content=make_webp_vp8x(64, 64)).json()["filename"]
    icon_replacement = local.post("/api/icons", content=make_png(128, 128)).json()["filename"]

    # Reject invalid icon_image values (path traversal, arbitrary names, wrong types)
    for bad_icon in ["../config.yaml", "C:\\Windows\\a.png", "custom.svg", "icon_123.png", 42]:
        resp = local.put(
            "/api/buttons",
            json={
                "buttons": [
                    {
                        "id": "b1",
                        "label": "B1",
                        "icon": "🌐",
                        "icon_image": bad_icon,
                        "action": {"type": "url", "target": "https://example.com"},
                    }
                ]
            },
        )
        assert resp.status_code == 400

    # Save valid buttons + folder + children with icon_image, plus one non-existent valid icon -> warning only
    missing_icon = "icon_ffffffffffffffff.png"
    initial_payload = {
        "buttons": [
            {
                "id": "btn_top",
                "kind": "action",
                "label": "Top",
                "icon": "🌐",
                "icon_image": icon_top,
                "color": "#2563EB",
                "action": {"type": "url", "target": "https://example.com"},
            },
            {
                "id": "btn_shared_1",
                "kind": "action",
                "label": "Shared 1",
                "icon": "⭐",
                "icon_image": icon_shared,
                "color": "#7C3AED",
                "action": {"type": "url", "target": "https://example.com/1"},
            },
            {
                "id": "btn_shared_2",
                "kind": "action",
                "label": "Shared 2",
                "icon": "⭐",
                "icon_image": icon_shared,
                "color": "#7C3AED",
                "action": {"type": "url", "target": "https://example.com/2"},
            },
            {
                "id": "btn_missing_icon",
                "kind": "action",
                "label": "Missing Icon",
                "icon": "❓",
                "icon_image": missing_icon,
                "color": "#475569",
                "action": {"type": "url", "target": "https://example.com/missing"},
            },
            {
                "id": "btn_empty_icon",
                "kind": "action",
                "label": "Empty Icon",
                "icon": "📝",
                "icon_image": "   ",
                "color": "#16A34A",
                "action": {"type": "url", "target": "https://example.com/empty"},
            },
            {
                "id": "folder_apps",
                "kind": "folder",
                "label": "Apps",
                "icon": "📁",
                "icon_image": icon_folder,
                "color": "#0F766E",
                "children": [
                    {
                        "id": "child_app",
                        "kind": "action",
                        "label": "Child App",
                        "icon": "💻",
                        "icon_image": icon_child,
                        "color": "#007ACC",
                        "action": {"type": "launch", "target": "notepad.exe", "args": []},
                    }
                ],
            },
        ]
    }

    with local.websocket_connect("/ws") as ws:
        ws.send_json({"type": "hello", "token": "icon-secret-token", "protocol_version": "0.7"})
        welcome = ws.receive_json()
        assert welcome["protocol_version"] == "0.8"
        assert ws.receive_json()["type"] == "agy_usage"

        r_save = local.put("/api/buttons", json=initial_payload)
        assert r_save.status_code == 200
        save_body = r_save.json()
        assert any(missing_icon in w for w in save_body["warnings"])
        # Empty whitespace icon_image normalized out
        empty_btn = next(b for b in save_body["buttons"] if b["id"] == "btn_empty_icon")
        assert "icon_image" not in empty_btn

        pushed = ws.receive_json()
        assert pushed["type"] == "buttons_updated"
        by_id = {b["id"]: b for b in pushed["buttons"]}
        assert by_id["btn_top"]["icon_image"] == icon_top
        assert by_id["folder_apps"]["icon_image"] == icon_folder
        assert by_id["folder_apps"]["children"][0]["icon_image"] == icon_child
        assert "icon_image" not in by_id["btn_empty_icon"]
        dumped = json.dumps(pushed)
        assert '"action":' not in dumped and '"target":' not in dumped and '"args":' not in dumped

        # Referenced icons (top-level, folder, child) cannot be deleted directly -> 409 Conflict
        assert local.delete(f"/api/icons/{icon_top}").status_code == 409
        assert local.delete(f"/api/icons/{icon_folder}").status_code == 409
        assert local.delete(f"/api/icons/{icon_child}").status_code == 409

        # Replace icon_top with icon_replacement, delete btn_shared_1 (icon_shared still used by btn_shared_2),
        # and delete folder_apps (should auto-delete BOTH icon_folder and icon_child!)
        updated_payload = {
            "buttons": [
                {
                    "id": "btn_top",
                    "kind": "action",
                    "label": "Top Updated",
                    "icon": "🌐",
                    "icon_image": icon_replacement,
                    "color": "#2563EB",
                    "action": {"type": "url", "target": "https://example.com"},
                },
                {
                    "id": "btn_shared_2",
                    "kind": "action",
                    "label": "Shared 2",
                    "icon": "⭐",
                    "icon_image": icon_shared,
                    "color": "#7C3AED",
                    "action": {"type": "url", "target": "https://example.com/2"},
                },
            ]
        }
        r_update = local.put("/api/buttons", json=updated_payload)
        assert r_update.status_code == 200
        pushed2 = ws.receive_json()
        assert pushed2["type"] == "buttons_updated"
        assert pushed2["buttons"][0]["icon_image"] == icon_replacement

    # Orphaned icons auto-deleted; still-referenced icons preserved
    assert not (icons_dir / icon_top).exists()
    assert not (icons_dir / icon_folder).exists()
    assert not (icons_dir / icon_child).exists()
    assert (icons_dir / icon_replacement).is_file()
    assert (icons_dir / icon_shared).is_file()

    # Reload from config.yaml preserves icon_image and welcomes new clients with it
    reloaded = load_config(cfg_path, Path(__file__).with_name("config.example.yaml"))
    assert reloaded["buttons"][0]["icon_image"] == icon_replacement
    assert reloaded["buttons"][1]["icon_image"] == icon_shared

    with local.websocket_connect("/ws") as ws_welcome:
        ws_welcome.send_json({"type": "hello", "token": "icon-secret-token", "protocol_version": "0.7"})
        welcome2 = ws_welcome.receive_json()
        assert welcome2["protocol_version"] == "0.8"
        assert ws_welcome.receive_json()["type"] == "agy_usage"
        assert welcome2["buttons"][0]["icon_image"] == icon_replacement
        assert welcome2["buttons"][1]["icon_image"] == icon_shared
        dumped_w2 = json.dumps(welcome2)
        assert '"action":' not in dumped_w2 and '"target":' not in dumped_w2 and '"args":' not in dumped_w2

    # Clearing icon_image on btn_top removes icon_replacement automatically
    r_clear = local.put(
        "/api/buttons",
        json={
            "buttons": [
                {
                    "id": "btn_top",
                    "kind": "action",
                    "label": "Top Cleared",
                    "icon": "🌐",
                    "icon_image": None,
                    "color": "#2563EB",
                    "action": {"type": "url", "target": "https://example.com"},
                },
                {
                    "id": "btn_shared_2",
                    "kind": "action",
                    "label": "Shared 2",
                    "icon": "⭐",
                    "icon_image": icon_shared,
                    "color": "#7C3AED",
                    "action": {"type": "url", "target": "https://example.com/2"},
                },
            ]
        },
    )
    assert r_clear.status_code == 200
    assert not (icons_dir / icon_replacement).exists()
    assert (icons_dir / icon_shared).is_file()
