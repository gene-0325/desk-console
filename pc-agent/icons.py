"""Pure-stdlib custom button icon validation and atomic file storage (Protocol v0.7)."""

from __future__ import annotations

import logging
import os
import re
import struct
import tempfile
import uuid
from dataclasses import dataclass
from pathlib import Path
from typing import Any

logger = logging.getLogger("pc_agent.icons")

ICON_FILENAME_RE = re.compile(r"^icon_[a-f0-9]{16}\.(png|jpg|webp)$")
MAX_ICON_BYTES = 512 * 1024  # 512 KB
MIN_ICON_DIMENSION = 1
MAX_ICON_DIMENSION = 1024

EXT_TO_MIME: dict[str, str] = {
    "png": "image/png",
    "jpg": "image/jpeg",
    "webp": "image/webp",
}

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
JPEG_SOF_MARKERS = frozenset(
    {
        0xC0, 0xC1, 0xC2, 0xC3,
        0xC5, 0xC6, 0xC7,
        0xC9, 0xCA, 0xCB,
        0xCD, 0xCE, 0xCF,
    }
)


class IconError(ValueError):
    """Validation or storage error carrying an HTTP status code."""

    def __init__(self, message: str, status_code: int = 400) -> None:
        super().__init__(message)
        self.status_code = status_code


@dataclass(frozen=True)
class ParsedIcon:
    ext: str
    mime_type: str
    width: int
    height: int
    size_bytes: int


def is_valid_icon_filename(filename: Any) -> bool:
    """Return True iff filename strictly matches system-generated icon naming."""
    return isinstance(filename, str) and bool(ICON_FILENAME_RE.match(filename))


def mime_type_for_icon_filename(filename: str) -> str:
    """Return canonical MIME type for a validated icon filename."""
    match = ICON_FILENAME_RE.match(filename) if isinstance(filename, str) else None
    if match is None:
        raise IconError("Invalid icon filename", 400)
    return EXT_TO_MIME[match.group(1)]


def generate_icon_filename(ext: str) -> str:
    """Generate a random lowercase hex icon filename with the verified extension."""
    if ext not in EXT_TO_MIME:
        raise IconError("Unsupported icon extension", 400)
    return f"icon_{uuid.uuid4().hex[:16]}.{ext}"


def _parse_png_dimensions(data: bytes) -> tuple[int, int]:
    if len(data) < 29 or data[:8] != PNG_SIGNATURE or data[12:16] != b"IHDR":
        raise IconError("Invalid or truncated PNG header", 400)
    ihdr_len = struct.unpack(">I", data[8:12])[0]
    if ihdr_len < 13 or len(data) < 16 + ihdr_len:
        raise IconError("Invalid or truncated PNG IHDR chunk", 400)
    width, height = struct.unpack(">II", data[16:24])
    return width, height


def _parse_jpeg_dimensions(data: bytes) -> tuple[int, int]:
    n = len(data)
    if n < 4 or data[:2] != b"\xff\xd8":
        raise IconError("Invalid JPEG signature", 400)

    pos = 2
    while pos < n:
        if data[pos] != 0xFF:
            raise IconError("Corrupted JPEG marker structure", 400)
        while pos < n and data[pos] == 0xFF:
            pos += 1
        if pos >= n:
            raise IconError("Truncated JPEG marker", 400)

        marker = data[pos]
        pos += 1

        # Standalone markers without length payload (TEM, RST0..RST7)
        if marker == 0x01 or 0xD0 <= marker <= 0xD7:
            continue
        # Byte-stuffing 0x00 / nested SOI 0xD8 are invalid before SOS; SOS (0xDA) / EOI (0xD9) end header scan
        if marker in (0x00, 0xD8, 0xD9, 0xDA):
            raise IconError("JPEG does not contain a valid SOF frame header", 400)

        if pos + 2 > n:
            raise IconError("Truncated JPEG segment length", 400)
        seg_len = struct.unpack(">H", data[pos : pos + 2])[0]
        if seg_len < 2 or pos + seg_len > n:
            raise IconError("Invalid or truncated JPEG segment", 400)

        if marker in JPEG_SOF_MARKERS:
            if seg_len < 7:
                raise IconError("Truncated JPEG SOF segment", 400)
            height, width = struct.unpack(">HH", data[pos + 3 : pos + 7])
            return width, height

        pos += seg_len

    raise IconError("JPEG does not contain a valid SOF frame header", 400)


def _parse_webp_dimensions(data: bytes) -> tuple[int, int]:
    if len(data) < 20 or data[0:4] != b"RIFF" or data[8:12] != b"WEBP":
        raise IconError("Invalid WebP header", 400)

    chunk_type = data[12:16]
    chunk_size = struct.unpack("<I", data[16:20])[0]
    if 20 + chunk_size > len(data):
        raise IconError("Truncated WebP chunk", 400)

    if chunk_type == b"VP8 ":
        if chunk_size < 10 or len(data) < 30:
            raise IconError("Truncated VP8 WebP header", 400)
        # Bit 0 of 3-byte frame tag must be 0 (keyframe) and sync code 0x9d 0x01 0x2a
        if (data[20] & 0x01) != 0 or data[23:26] != b"\x9d\x01\x2a":
            raise IconError("Invalid VP8 WebP frame sync", 400)
        raw_w, raw_h = struct.unpack("<HH", data[26:30])
        return raw_w & 0x3FFF, raw_h & 0x3FFF

    if chunk_type == b"VP8L":
        if chunk_size < 5 or len(data) < 25 or data[20] != 0x2F:
            raise IconError("Invalid or truncated VP8L WebP header", 400)
        bits = struct.unpack("<I", data[21:25])[0]
        width = (bits & 0x3FFF) + 1
        height = ((bits >> 14) & 0x3FFF) + 1
        return width, height

    if chunk_type == b"VP8X":
        if chunk_size < 10 or len(data) < 30:
            raise IconError("Truncated VP8X WebP header", 400)
        width = int.from_bytes(data[24:27], "little") + 1
        height = int.from_bytes(data[27:30], "little") + 1
        return width, height

    raise IconError("Unsupported WebP chunk format", 400)


def validate_icon_bytes(data: bytes) -> ParsedIcon:
    """Validate raw icon bytes by size, magic bytes, and pixel dimensions (1..1024)."""
    if not data:
        raise IconError("Icon file is empty", 400)
    if len(data) > MAX_ICON_BYTES:
        raise IconError(f"Icon file exceeds maximum size of {MAX_ICON_BYTES} bytes", 413)

    if data.startswith(PNG_SIGNATURE):
        ext = "png"
        width, height = _parse_png_dimensions(data)
    elif data.startswith(b"\xff\xd8"):
        ext = "jpg"
        width, height = _parse_jpeg_dimensions(data)
    elif len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        ext = "webp"
        width, height = _parse_webp_dimensions(data)
    else:
        raise IconError("Unsupported image format; only PNG, JPEG, and WebP are allowed", 400)

    if not (
        MIN_ICON_DIMENSION <= width <= MAX_ICON_DIMENSION
        and MIN_ICON_DIMENSION <= height <= MAX_ICON_DIMENSION
    ):
        raise IconError(
            f"Icon dimensions {width}x{height} must be within {MIN_ICON_DIMENSION}..{MAX_ICON_DIMENSION} pixels",
            400,
        )

    return ParsedIcon(
        ext=ext,
        mime_type=EXT_TO_MIME[ext],
        width=width,
        height=height,
        size_bytes=len(data),
    )


def resolve_icon_path(icons_dir: Path, filename: str) -> Path:
    """Validate filename against strict regex and resolve safely inside icons_dir."""
    if not is_valid_icon_filename(filename):
        raise IconError("Invalid icon filename", 400)
    root = icons_dir.resolve()
    target = (root / filename).resolve()
    if target.parent != root:
        raise IconError("Invalid icon filename", 400)
    return target


def save_icon_bytes(icons_dir: Path, data: bytes) -> tuple[str, ParsedIcon]:
    """Validate and atomically persist an uploaded icon file into icons_dir."""
    parsed = validate_icon_bytes(data)
    icons_dir.mkdir(parents=True, exist_ok=True)

    filename = generate_icon_filename(parsed.ext)
    dest = resolve_icon_path(icons_dir, filename)
    while dest.exists():
        filename = generate_icon_filename(parsed.ext)
        dest = resolve_icon_path(icons_dir, filename)

    fd, tmpname = tempfile.mkstemp(dir=icons_dir, prefix=".icon.", suffix=".tmp")
    try:
        with open(fd, "wb", closefd=True) as handle:
            handle.write(data)
        os.replace(tmpname, dest)
    finally:
        Path(tmpname).unlink(missing_ok=True)

    return filename, parsed


def delete_icon_file(icons_dir: Path, filename: str) -> bool:
    """Delete a validated icon file if it exists; return True if deleted."""
    target = resolve_icon_path(icons_dir, filename)
    if target.is_file():
        target.unlink(missing_ok=True)
        return True
    return False


def collect_referenced_icons(buttons: list[dict[str, Any]]) -> set[str]:
    """Collect all valid icon_image filenames referenced across top-level buttons, folders, and children."""
    referenced: set[str] = set()
    for item in buttons:
        if not isinstance(item, dict):
            continue
        icon_image = item.get("icon_image")
        if is_valid_icon_filename(icon_image):
            referenced.add(icon_image)
        if item.get("kind") == "folder" and isinstance(item.get("children"), list):
            for child in item["children"]:
                if not isinstance(child, dict):
                    continue
                child_icon = child.get("icon_image")
                if is_valid_icon_filename(child_icon):
                    referenced.add(child_icon)
    return referenced


def cleanup_unreferenced_icons(
    icons_dir: Path,
    old_buttons: list[dict[str, Any]],
    new_buttons: list[dict[str, Any]],
) -> list[str]:
    """Remove icon files referenced in old_buttons that are no longer referenced in new_buttons."""
    orphans = collect_referenced_icons(old_buttons) - collect_referenced_icons(new_buttons)
    deleted: list[str] = []
    for filename in sorted(orphans):
        try:
            if delete_icon_file(icons_dir, filename):
                deleted.append(filename)
        except (IconError, OSError):
            logger.warning("Failed to remove unreferenced icon file: %s", filename)
    return deleted
