"""The macOS launch agent that runs the rotation, and notifications from it."""

import os
import plistlib
import subprocess
from pathlib import Path

LABEL = "io.github.jvacek.uv-gitlab-auth"
PLIST_PATH = Path.home() / "Library" / "LaunchAgents" / f"{LABEL}.plist"
LOG_PATH = Path.home() / "Library" / "Logs" / "uv-gitlab-auth.log"
RUN_AT_HOUR = 10


def install(program: str) -> None:
    """Run `program rotate` daily and at every login, which catches up after the Mac was off."""
    PLIST_PATH.parent.mkdir(parents=True, exist_ok=True)
    LOG_PATH.parent.mkdir(parents=True, exist_ok=True)
    plist = {
        "Label": LABEL,
        "ProgramArguments": [program, "rotate"],
        "StartCalendarInterval": {"Hour": RUN_AT_HOUR, "Minute": 0},
        "RunAtLoad": True,
        "StandardOutPath": str(LOG_PATH),
        "StandardErrorPath": str(LOG_PATH),
    }
    PLIST_PATH.write_bytes(plistlib.dumps(plist))
    _unload()
    subprocess.run(["launchctl", "bootstrap", _domain(), str(PLIST_PATH)], check=True)


def uninstall() -> None:
    _unload()
    PLIST_PATH.unlink(missing_ok=True)


def is_loaded() -> bool:
    result = subprocess.run(["launchctl", "print", f"{_domain()}/{LABEL}"], capture_output=True)
    return result.returncode == 0


def notify(message: str) -> None:
    script = f'display notification {_applescript_string(message)} with title "uv-gitlab-auth"'
    subprocess.run(["osascript", "-e", script], check=False)


def _unload() -> None:
    if is_loaded():
        subprocess.run(["launchctl", "bootout", f"{_domain()}/{LABEL}"], check=True)


def _domain() -> str:
    return f"gui/{os.getuid()}"


def _applescript_string(text: str) -> str:
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'
