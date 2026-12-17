"""
Health checks and macOS hardware system metrics endpoints.
"""

from __future__ import annotations

import os
import platform
import re
import shutil
import socket
import subprocess
import sys
from fastapi import APIRouter, Depends, Request
from brobuddy_server.auth import verify_http_token

router = APIRouter(tags=["health"])


def get_macos_battery_status() -> dict:
    """Read battery status on macOS via pmset."""
    if sys.platform == "win32":
        try:
            from brobuddy_core.tools.windows import battery
            return battery()
        except Exception:
            return {"available": False, "percentage": None, "is_charging": None}
    try:
        res = subprocess.run(["/usr/bin/pmset", "-g", "batt"], capture_output=True, text=True, timeout=2)
        if res.returncode == 0:
            output = res.stdout
            pct_match = re.search(r"(\d+)%", output)
            is_charging = "charging" in output.lower() or "charged" in output.lower() or "ac power" in output.lower()
            percentage = int(pct_match.group(1)) if pct_match else None
            return {
                "available": True,
                "percentage": percentage,
                "is_charging": is_charging,
                "raw": output.splitlines()[0] if output.splitlines() else "",
            }
    except Exception:
        pass
    return {"available": False, "percentage": None, "is_charging": None}


@router.get("/health")
@router.get("/api/health")
async def health_check(request: Request):
    """Fast health check and operational metrics."""
    server_state = request.app.state.server_state
    return server_state.get_system_metrics()


@router.get("/api/system/info")
async def system_info(request: Request, _token: str = Depends(verify_http_token)):
    """Detailed Mac hardware specifications and system status."""
    server_state = request.app.state.server_state
    metrics = server_state.get_system_metrics()

    disk = shutil.disk_usage("/")
    battery = get_macos_battery_status()

    screen_w = metrics.get("screen", {}).get("width", 1920)
    screen_h = metrics.get("screen", {}).get("height", 1080)

    return {
        "hostname": socket.gethostname(),
        "platform": platform.platform(),
        "os_name": "Windows" if sys.platform == "win32" else "macOS",
        "os_release": platform.release(),
        "architecture": platform.machine(),
        "python_version": platform.python_version(),
        "cpu_count": os.cpu_count() or 8,
        "disk_total_gb": round(disk.total / (1024**3), 2),
        "disk_free_gb": round(disk.free / (1024**3), 2),
        "battery_percent": battery.get("percentage"),
        "power_plugged": battery.get("is_charging"),
        "screen_width": screen_w,
        "screen_height": screen_h,
        "battery": battery,
        "disk": {
            "total_gb": round(disk.total / (1024**3), 2),
            "used_gb": round(disk.used / (1024**3), 2),
            "free_gb": round(disk.free / (1024**3), 2),
            "percent_used": round((disk.used / disk.total) * 100, 1),
        },
        "metrics": metrics,
    }
