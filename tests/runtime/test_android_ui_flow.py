"""Black-box smoke test for the rebuilt Android UI.

Requires an attached emulator/device with the current debug APK installed.
Skips cleanly on headless CI. Uses only adb + Android's uiautomator dump.
"""
from __future__ import annotations

import re
import shutil
import subprocess
import time
import xml.etree.ElementTree as ET

import pytest

PACKAGE = "com.linktomac.android"


def adb(*args: str, timeout: int = 20) -> str:
    result = subprocess.run(
        ["adb", *args], capture_output=True, text=True, timeout=timeout,
    )
    if result.returncode != 0:
        raise AssertionError(result.stderr.strip() or result.stdout.strip())
    return result.stdout


def dump() -> ET.Element:
    raw = adb("exec-out", "uiautomator", "dump", "/dev/tty")
    start = raw.find("<?xml")
    end = raw.rfind("</hierarchy>")
    assert start >= 0 and end >= 0, f"Could not read UI hierarchy: {raw[-300:]}"
    return ET.fromstring(raw[start:end + len("</hierarchy>")])


def has_text(text: str) -> bool:
    return any(node.get("text") == text for node in dump().iter("node"))


def wait_text(text: str, timeout: float = 8) -> None:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if has_text(text):
            return
        time.sleep(0.25)
    raise AssertionError(f"Text not visible within {timeout}s: {text}")


def center(bounds: str) -> tuple[int, int]:
    match = re.fullmatch(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", bounds)
    assert match
    left, top, right, bottom = map(int, match.groups())
    return (left + right) // 2, (top + bottom) // 2


def click(predicate, description: str) -> None:
    root = dump()
    for node in root.iter("node"):
        if not predicate(node):
            continue
        # Text/icon bounds are also inside the containing touch target.
        x, y = center(node.get("bounds", ""))
        adb("shell", "input", "tap", str(x), str(y))
        return
    raise AssertionError(f"UI element not found: {description}")


def click_text(text: str) -> None:
    click(lambda node: node.get("text") == text, text)


def click_description(description: str) -> None:
    click(lambda node: node.get("content-desc") == description, description)


def back() -> None:
    adb("shell", "input", "keyevent", "4")
    time.sleep(0.4)


def scroll_up() -> None:
    adb("shell", "input", "swipe", "540", "1850", "540", "650", "450")
    time.sleep(0.4)


def test_android_primary_ui_flow():
    if not shutil.which("adb"):
        pytest.skip("adb not installed")
    devices = adb("devices").splitlines()[1:]
    if not any(line.strip().endswith("\tdevice") for line in devices):
        pytest.skip("No attached Android device")
    packages = adb("shell", "pm", "list", "packages", PACKAGE)
    if PACKAGE not in packages:
        pytest.skip("Current LinkToMac APK is not installed")

    adb("shell", "am", "force-stop", PACKAGE)
    adb("shell", "am", "start", "-n", f"{PACKAGE}/.MainActivity")
    wait_text("Home")
    wait_text("LinkToMac")

    # Make the disconnected entry point deterministic without changing prefs.
    if has_text("Disconnect"):
        click_text("Disconnect")
        time.sleep(0.5)

    connect_label = "Connection options" if has_text("Connection options") else "Connect to Mac"
    click_text(connect_label)
    wait_text("Scan QR code")
    wait_text("Connect over USB")
    wait_text("Enter an address manually")

    # QR scanner and both scanner controls must launch and return cleanly.
    click_text("Scan QR code")
    time.sleep(0.8)
    if has_text("While using the app"):
        click_text("While using the app")
    click_description("Toggle flashlight")
    click_description("Toggle flashlight")
    click_description("Close scanner")
    wait_text(connect_label)

    # Settings, disabled empty-address state, and enabled valid-address state.
    click_text("Settings")
    wait_text("Connect by address")
    wait_text("Google cloud sync")
    click_text("Mac address")
    adb("shell", "input", "text", "bad%shost")
    click_text("Connect")
    wait_text("Enter the address shown on your Mac")
    adb("shell", "input", "keyevent", "123")
    for _ in range(len("bad host")):
        adb("shell", "input", "keyevent", "67")
    adb("shell", "input", "text", "127.0.0.1")
    wait_text("127.0.0.1")

    # Permission setup opens, lists actual state, and dismisses cleanly.
    click_text("Permissions and device setup")
    wait_text("Notification access")
    wait_text("Remote control")
    scroll_up()
    scroll_up()
    if has_text("Finish later"):
        click_text("Finish later")
    else:
        click_text("Done")
    wait_text("Connect by address")

    # Diagnostics execute real probes and the external settings action works.
    click_text("Connection help")
    wait_text("Connection help")
    scroll_up()
    scroll_up()
    wait_text("USB setup", timeout=12)
    click_text("Open Developer options")
    time.sleep(1.0)
    back()
    wait_text("Connection help")
    back()
    wait_text("Connect by address")

    # Manual connect returns to Home and does not crash the service or activity.
    click_text("Connect")
    wait_text("Home")
    wait_text("LinkToMac")
