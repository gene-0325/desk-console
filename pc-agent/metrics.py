"""System and optional NVIDIA GPU metrics collector for Desk Console (Protocol v0.4)."""

from __future__ import annotations

import csv
import math
import subprocess
import time
from typing import Any, Callable

import psutil

NVIDIA_SMI_CMD: tuple[str, ...] = (
    "nvidia-smi",
    "--query-gpu=name,utilization.gpu,memory.used,memory.total,temperature.gpu",
    "--format=csv,noheader,nounits",
)
MIB_TO_BYTES = 1024 * 1024


class MetricsCollector:
    """Collects non-blocking host CPU/RAM/Net/uptime metrics and optional NVIDIA GPU metrics."""

    def __init__(
        self,
        psutil_module: Any = None,
        time_fn: Callable[[], float] | None = None,
        monotonic_fn: Callable[[], float] | None = None,
        nvidia_smi_runner: Callable[[list[str]], Any] | None = None,
    ) -> None:
        self._psutil = psutil_module if psutil_module is not None else psutil
        self._time = time_fn if time_fn is not None else time.time
        self._monotonic = monotonic_fn if monotonic_fn is not None else time.monotonic
        self._nvidia_smi_runner = (
            nvidia_smi_runner if nvidia_smi_runner is not None else self._default_nvidia_smi_runner
        )

        self._last_net_sent: int | None = None
        self._last_net_recv: int | None = None
        self._last_net_monotonic: float | None = None
        self._nvidia_smi_missing: bool = False

        # Prime psutil CPU usage measurement so subsequent non-blocking calls return real deltas.
        try:
            self._psutil.cpu_percent(interval=None)
        except Exception:
            pass

    @staticmethod
    def _default_nvidia_smi_runner(cmd: list[str]) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=2,
            shell=False,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )

    def _collect_net_rates(self, mono_now: float) -> tuple[int, int]:
        net = self._psutil.net_io_counters()
        if net is None:
            return 0, 0

        bytes_sent = int(net.bytes_sent)
        bytes_recv = int(net.bytes_recv)

        if (
            self._last_net_monotonic is None
            or self._last_net_sent is None
            or self._last_net_recv is None
        ):
            upload_bps = 0
            download_bps = 0
        else:
            dt = mono_now - self._last_net_monotonic
            if dt <= 0:
                upload_bps = 0
                download_bps = 0
            else:
                delta_sent = bytes_sent - self._last_net_sent
                delta_recv = bytes_recv - self._last_net_recv
                upload_bps = int(round(delta_sent / dt)) if delta_sent > 0 else 0
                download_bps = int(round(delta_recv / dt)) if delta_recv > 0 else 0

        self._last_net_sent = bytes_sent
        self._last_net_recv = bytes_recv
        self._last_net_monotonic = mono_now
        return upload_bps, download_bps

    def _collect_gpu(self) -> dict[str, Any] | None:
        if self._nvidia_smi_missing:
            return None

        try:
            completed = self._nvidia_smi_runner(list(NVIDIA_SMI_CMD))
        except FileNotFoundError:
            self._nvidia_smi_missing = True
            return None
        except Exception:
            return None

        if getattr(completed, "returncode", 1) != 0:
            return None

        stdout = getattr(completed, "stdout", "") or ""
        lines = [line.strip() for line in stdout.splitlines() if line.strip()]
        if not lines:
            return None

        try:
            row = next(csv.reader([lines[0]]), [])
        except Exception:
            return None

        parts = [part.strip() for part in row]
        if len(parts) != 5:
            return None

        name, util_raw, used_mib_raw, total_mib_raw, temp_raw = parts
        if not name:
            return None

        try:
            utilization_percent = round(float(util_raw), 1)
            used_mib = float(used_mib_raw)
            total_mib = float(total_mib_raw)
            temperature_c = round(float(temp_raw), 1)
        except ValueError:
            return None

        if not all(math.isfinite(val) for val in (utilization_percent, used_mib, total_mib, temperature_c)):
            return None
        if used_mib < 0 or total_mib <= 0:
            return None

        utilization_percent = max(0.0, min(100.0, utilization_percent))
        return {
            "name": name,
            "utilization_percent": utilization_percent,
            "vram_used_bytes": int(round(used_mib * MIB_TO_BYTES)),
            "vram_total_bytes": int(round(total_mib * MIB_TO_BYTES)),
            "temperature_c": temperature_c,
        }

    def collect(self) -> dict[str, Any]:
        """Return a Protocol v0.4 `metrics` payload dictionary."""
        now = float(self._time())
        mono_now = float(self._monotonic())

        cpu_percent = max(0.0, min(100.0, round(float(self._psutil.cpu_percent(interval=None)), 1)))
        vm = self._psutil.virtual_memory()
        memory_percent = max(0.0, min(100.0, round(float(vm.percent), 1)))
        memory_used_bytes = max(0, int(vm.used))
        memory_total_bytes = max(0, int(vm.total))
        net_upload_bps, net_download_bps = self._collect_net_rates(mono_now)
        uptime_seconds = int(max(0, now - float(self._psutil.boot_time())))

        payload: dict[str, Any] = {
            "type": "metrics",
            "timestamp": int(now * 1000),
            "cpu_percent": cpu_percent,
            "memory_percent": memory_percent,
            "memory_used_bytes": memory_used_bytes,
            "memory_total_bytes": memory_total_bytes,
            "net_upload_bps": net_upload_bps,
            "net_download_bps": net_download_bps,
            "uptime_seconds": uptime_seconds,
        }

        gpu = self._collect_gpu()
        if gpu is not None:
            payload["gpu"] = gpu
            payload["temperatures"] = {"gpu_c": gpu["temperature_c"]}

        return payload
