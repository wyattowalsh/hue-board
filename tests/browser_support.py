"""Select a usable Chromium for the offline, synthetic browser checks."""

import os
from pathlib import Path
import shutil
import subprocess


def chromium_launch_options():
    options = {"args": ["--no-sandbox"]}
    if browser := os.environ.get("HUE_BOARD_BROWSER"):
        options["executable_path"] = str(Path(browser).expanduser())
        return options

    # Some environments provide a launcher whose Chromium binary is absent.
    # Check it before choosing it over Playwright's own installed browser.
    if browser := shutil.which("chromium") or shutil.which("chromium-browser"):
        try:
            subprocess.run(
                [browser, "--version"], check=True, timeout=5,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
        except (OSError, subprocess.SubprocessError):
            pass
        else:
            options["executable_path"] = browser
    return options
