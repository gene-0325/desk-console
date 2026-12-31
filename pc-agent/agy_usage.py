"""Safe parser and cache for the local Antigravity usage CLI."""
from __future__ import annotations

import json
import math
import shutil
import subprocess
import threading
import time
from datetime import datetime, timezone
from typing import Any, Callable

TTL_SECONDS = 180.0
FAILURE_RETRY_SECONDS = 60.0
COOLDOWN_SECONDS = 30.0


def _clean_optional_str(value: Any, max_len: int) -> str | None:
    if not isinstance(value, str):
        return None
    cleaned = value.strip()[:max_len].strip()
    return cleaned or None


def _sanitize_error(exc: Exception) -> str:
    if isinstance(exc, subprocess.TimeoutExpired):
        return "agy CLI timed out after 10s"
    if isinstance(exc, RuntimeError):
        code = str(exc)
        if code == "CLI_NOT_FOUND":
            return "agy CLI not found"
        if code == "CLI_FAILED":
            return "agy CLI exited with error"
    if isinstance(exc, (ValueError, json.JSONDecodeError)):
        return "Invalid usage response from agy CLI"
    return "Usage refresh failed"


def parse_agy_usage(raw: Any) -> list[dict[str, Any]]:
    if isinstance(raw, str):
        raw = json.loads(raw)
    if not isinstance(raw, dict) or raw.get("status") != "SUCCESS":
        raise ValueError("usage unavailable")
    data = ((raw.get("command") or {}).get("data") or {})
    groups = data.get("groups") if isinstance(data, dict) else None
    if not isinstance(groups, list):
        raise ValueError("invalid usage data")
    result = []
    for group in groups:
        if not isinstance(group, dict) or not isinstance(group.get("name"), str) or not group["name"].strip():
            continue
        buckets = []
        raw_buckets = group.get("buckets", [])
        for bucket in raw_buckets if isinstance(raw_buckets, list) else []:
            if not isinstance(bucket, dict):
                continue
            fraction = bucket.get("remaining_fraction")
            if isinstance(fraction, bool) or not isinstance(fraction, (int, float)):
                continue
            fraction = float(fraction)
            if not math.isfinite(fraction):
                continue
            fraction = min(1.0, max(0.0, fraction))
            raw_id = bucket.get("id")
            bucket_id = raw_id.strip()[:80] if isinstance(raw_id, str) else ""
            raw_name = bucket.get("name")
            bucket_name = raw_name.strip()[:100] if isinstance(raw_name, str) else ""
            raw_window = bucket.get("window")
            bucket_window = raw_window.strip()[:40] if isinstance(raw_window, str) else ""
            reset = bucket.get("reset_time")
            buckets.append(
                {
                    "id": bucket_id,
                    "name": bucket_name,
                    "window": bucket_window,
                    "remaining_fraction": fraction,
                    "remaining_percent": round(fraction * 100),
                    "reset_time": reset.strip() if isinstance(reset, str) and 0 < len(reset.strip()) <= 40 else None,
                    "description": _clean_optional_str(bucket.get("description"), 200),
                }
            )
        result.append(
            {
                "name": group["name"].strip()[:100],
                "description": _clean_optional_str(group.get("description"), 300),
                "buckets": buckets,
            }
        )
    return result


def run_agy_usage(
    which_fn: Callable[[str], str | None] = shutil.which,
    run_fn: Callable[..., Any] = subprocess.run,
) -> list[dict[str, Any]]:
    path = which_fn("agy")
    if not path:
        raise RuntimeError("CLI_NOT_FOUND")
    completed = run_fn(
        [path, "usage", "--json"],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=10,
        shell=False,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )
    if completed.returncode != 0:
        raise RuntimeError("CLI_FAILED")
    return parse_agy_usage(completed.stdout)


class AgyUsageCache:
    def __init__(
        self,
        fetch: Callable[[], list[dict[str, Any]]] = run_agy_usage,
        time_fn: Callable[[], float] = time.monotonic,
    ):
        self.fetch, self.time = fetch, time_fn
        self.groups: list[dict[str, Any]] = []
        self.fetched_at: str | None = None
        self.cached_at: float | None = None
        self.last_attempt_at: float | None = None
        self.last_ok = False
        self.last_error: str | None = None
        self.lock = threading.Lock()
        self.cooldown_until = 0.0

    def cooldown_remaining(self) -> int:
        remaining = self.cooldown_until - self.time()
        if remaining <= 0:
            return 0
        return min(int(COOLDOWN_SECONDS), max(1, math.ceil(remaining)))

    def payload(self) -> dict[str, Any]:
        stale = not self.last_ok and self.fetched_at is not None
        return {
            "type": "agy_usage",
            "ok": self.last_ok,
            "fetched_at": self.fetched_at,
            "stale": stale,
            "error": None if self.last_ok else (self.last_error or "Usage refresh failed"),
            "cooldown_remaining_seconds": self.cooldown_remaining(),
            "groups": self.groups,
        }

    def fresh(self) -> bool:
        return self.cached_at is not None and self.time() - self.cached_at < TTL_SECONDS

    def needs_auto_refresh(self) -> bool:
        if self.fresh():
            return False
        if self.last_attempt_at is not None and (self.time() - self.last_attempt_at) < FAILURE_RETRY_SECONDS:
            return False
        return True

    def fetch_now(self) -> bool:
        if not self.lock.acquire(blocking=False):
            return False
        try:
            self.last_attempt_at = self.time()
            try:
                groups = self.fetch()
                self.groups = groups
                self.fetched_at = datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")
                self.cached_at = self.time()
                self.last_ok = True
                self.last_error = None
                return True
            except Exception as exc:
                self.last_ok = False
                self.last_error = _sanitize_error(exc)
                return False
        finally:
            self.lock.release()
