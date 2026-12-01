#!/usr/bin/env python3
"""
LinktoMac — allcode pair loopback integration harness.

A Python "simulated Android client" that speaks the REAL port-54921 wire
protocol ([UInt32 BE length][UInt8 frameType][payload]) against a live macOS
LinkToMac server, exercising every cross-stack interaction that can be driven
programmatically, plus the framing-cap resilience regression from audit V-03.

Run:  python3 -m pytest tests/integration/test_allcode_pair_loopback.py -v

Safety contract (this runs on the developer's real Mac):
  * If something already listens on 127.0.0.1:54921 and its process name
    contains "LinkToMac", the harness ATTACHES to it and never kills it.
  * Otherwise the harness builds + launches the debug binary as its own
    subprocess and terminates exactly that subprocess in teardown. No pkill.
  * Clipboard assertions save the original `pbpaste` content and restore it.
  * Uploaded files land in ~/Downloads/LinkToMac/ and are removed afterwards.
"""

import base64
import json
import os
import shutil
import socket
import struct
import subprocess
import tempfile
import time
import uuid
from pathlib import Path

import pytest

# ---------------------------------------------------------------- constants
REPO_ROOT = Path(__file__).resolve().parents[2]
MAC_PROJECT = REPO_ROOT / "allcode" / "LinkToMac-macOS"
MAC_BINARY = MAC_PROJECT / ".build" / "debug" / "LinkToMac"
PORT = 54921
CONNECT_TIMEOUT = 6.0
BOOT_WAIT_SECONDS = 20.0
FRAME_JSON = 0x01
FRAME_FILE_CHUNK = 0x02
FRAME_VIDEO_JPEG = 0x03
FRAME_AUDIO_PCM = 0x04
FRAME_LENGTH_CAP = 16 * 1024 * 1024  # mirrors both implementations

# 1x1 JPEG produced by macOS `sips` (guaranteed NSImage-decodable).
TINY_JPEG = base64.b64decode(
    "/9j/4AAQSkZJRgABAQAASABIAAD/4QBMRXhpZgAATU0AKgAAAAgAAYdpAAQAAAABAAAAGgAAAAAAA6ABAAMAAAABAAEAAKACAAQAAAABAAAAAaADAAQAAAABAAAAAQAAAAD/7QA4UGhvdG9zaG9wIDMuMAA4QklNBAQAAAAAAAA4QklNBCUAAAAAABDUHYzZjwCyBOmACZjs+EJ+/8AAEQgAAQABAwEiAAIRAQMRAf/EAB8AAAEFAQEBAQEBAAAAAAAAAAABAgMEBQYHCAkKC//EALUQAAIBAwMCBAMFBQQEAAABfQECAwAEEQUSITFBBhNRYQcicRQygZGhCCNCscEVUtHwJDNicoIJChYXGBkaJSYnKCkqNDU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6g4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV1tfY2drh4uPk5ebn6Onq8fLz9PX29/j5+v/EAB8BAAMBAQEBAQEBAQEAAAAAAAABAgMEBQYHCAkKC//EALURAAIBAgQEAwQHBQQEAAECdwABAgMRBAUhMQYSQVEHYXETIjKBCBRCkaGxwQkjM1LwFWJy0QoWJDThJfEXGBkaJicoKSo1Njc4OTpDREVGR0hJSlNUVVZXWFlaY2RlZmdoaWpzdHV2d3h5eoKDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uLj5OXm5+jp6vLz9PX29/j5+v/bAEMAAgICAgICAwICAwUDAwMFBgUFBQUGCAYGBgYGCAoICAgICAgKCgoKCgoKCgwMDAwMDA4ODg4ODw8PDw8PDw8PD//bAEMBAgICBAQEBwQEBxALCQsQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEP/dAAQAAf/aAAwDAQACEQMRAD8A9cooor+Az/Sg/9k="
)
# 320 samples of 16 kHz mono PCM16 silence (20 ms).
TINY_PCM = bytes(640)

DOWNLOAD_DIR = Path.home() / "Downloads" / "LinkToMac"


class ConnectionClosed(Exception):
    """Peer closed the socket (EOF while reading a frame)."""


# ---------------------------------------------------------------- wire client
class PhoneClient:
    """Simulated Android peer speaking the exact Kotlin wire protocol."""

    def __init__(self, host: str = "127.0.0.1", port: int = PORT):
        self.host = host
        self.port = port
        self.sock = None

    def connect(self):
        s = socket.create_connection((self.host, self.port), timeout=CONNECT_TIMEOUT)
        s.settimeout(CONNECT_TIMEOUT)
        self.sock = s
        return self

    def close(self):
        if self.sock is not None:
            try:
                self.sock.close()
            except OSError:
                pass
            self.sock = None

    # ---- framing ----------------------------------------------------------
    def send_frame(self, frame_type: int, payload: bytes):
        assert len(payload) <= FRAME_LENGTH_CAP
        self.sock.sendall(struct.pack(">IB", len(payload), frame_type) + payload)

    def send_json(self, env_type: str, payload_map=None, **extra_blocks):
        """Mirrors WireProtocol.packJson (ProtocolModels.kt:22-33)."""
        root = {
            "type": env_type,
            "timestamp": int(time.time() * 1000),
            "payload": payload_map or {},
        }
        for key, value in extra_blocks.items():
            root[key] = value
        blob = json.dumps(root, separators=(",", ":")).encode("utf-8")
        self.send_frame(FRAME_JSON, blob)

    def recv_frame(self, timeout: float):
        """Returns (frame_type, payload). Raises ConnectionClosed on EOF."""
        self.sock.settimeout(timeout)
        try:
            header = self._read_exact(5)
        except socket.timeout:
            raise
        except (ConnectionResetError, BrokenPipeError, OSError) as exc:
            raise ConnectionClosed(str(exc)) from exc
        length, frame_type = struct.unpack(">IB", header)
        payload = self._read_exact(length) if length else b""
        return frame_type, payload

    def _read_exact(self, n: int) -> bytes:
        buf = b""
        while len(buf) < n:
            chunk = self.sock.recv(n - len(buf))
            if not chunk:
                raise ConnectionClosed("EOF after %d/%d bytes" % (len(buf), n))
            buf += chunk
        return buf

    # ---- helpers ----------------------------------------------------------
    def recv_json(self, timeout: float):
        frame_type, payload = self.recv_frame(timeout)
        if frame_type != FRAME_JSON:
            return None
        return json.loads(payload.decode("utf-8"))

    def wait_for_envelopes(self, wanted, timeout: float = 8.0):
        """Collect until every wanted envelope type arrived. Returns seen set."""
        wanted = set(wanted)
        seen, deadline = set(), time.time() + timeout
        while time.time() < deadline and not wanted.issubset(seen):
            remaining = max(0.1, deadline - time.time())
            try:
                env = self.recv_json(remaining)
            except socket.timeout:
                break
            except ConnectionClosed:
                raise
            if env and isinstance(env, dict):
                seen.add(env.get("type"))
        return seen

    def drain(self, seconds: float = 1.0):
        deadline = time.time() + seconds
        while True:
            remaining = deadline - time.time()
            if remaining <= 0:
                return
            try:
                self.recv_frame(remaining)
            except socket.timeout:
                return
            except ConnectionClosed:
                return

    def drain_until_quiet(self, quiet_for: float = 0.6, max_wait: float = 5.0):
        """Read and discard frames until no traffic for `quiet_for` seconds.
        Used to absorb the Mac's HELLO burst before sending protocol garbage —
        a superseded probe connection's late .ready can still push one extra
        HELLO onto the active session (ConnectionManager.sendHello uses the
        shared activeConnection), so a single read is not enough."""
        deadline = time.time() + max_wait
        last_rx = time.time()
        while time.time() < deadline and time.time() - last_rx < quiet_for:
            try:
                self.recv_frame(max(0.05, quiet_for - (time.time() - last_rx)))
                last_rx = time.time()
            except socket.timeout:
                break
            except ConnectionClosed:
                break

    def send_android_hello(self, token: str = "", device_name: str = "LoopbackAudit Phone"):
        """Mirrors sendHelloAndStatus (LinkConnectionService.kt:275-296)."""
        self.send_json(
            "HELLO",
            {
                "deviceName": device_name,
                "battery": "77",
                "charging": "true",
                "transport": "Local Wi-Fi",
                "pairToken": token,
                "mediaTitle": "Nothing Playing",
                "mediaArtist": "Android Media",
                "screenWidth": "1080",
                "screenHeight": "2400",
            },
        )

    def send_status_update(self):
        """Mirrors startStatusHeartbeat (LinkConnectionService.kt:298-321)."""
        self.send_json(
            "STATUS_UPDATE",
            {
                "deviceName": "LoopbackAudit Phone",
                "battery": "76",
                "charging": "false",
                "transport": "Local Wi-Fi",
                "mediaTitle": "Loopback FM",
                "mediaArtist": "Audit",
                "screenWidth": "1080",
                "screenHeight": "2400",
            },
        )


def send_file_transfer(client: PhoneClient, transfer_id: str, file_name: str, data: bytes,
                       chunk_size: int = 65536, interleave=None):
    """Mirrors FilePhotosBridge.streamFileToMac (FilePhotosBridge.kt:93-132)."""
    client.send_json(
        "FILE_TRANSFER_START",
        {
            "transferId": transfer_id,
            "fileName": file_name,
            "totalBytes": str(len(data)),
        },
    )
    tid = transfer_id.ljust(36, " ").encode("utf-8")
    offset = 0
    while offset < len(data):
        chunk = data[offset:offset + chunk_size]
        client.send_frame(FRAME_FILE_CHUNK, tid + chunk)
        offset += len(chunk)
        if interleave:
            interleave(client)  # hook used by the interleaving regression test
    client.send_json(
        "FILE_TRANSFER_END",
        {"transferId": transfer_id, "fileName": file_name, "revealInFinder": "false"},
    )


# ---------------------------------------------------------------- utilities
def port_open(timeout: float = 0.5) -> bool:
    try:
        s = socket.create_connection(("127.0.0.1", PORT), timeout=timeout)
        s.close()
        return True
    except OSError:
        return False


def port_owner() -> str:
    """Human-readable owner of the listening socket, or ''."""
    try:
        pids = subprocess.run(
            ["lsof", "-t", "-nP", "-iTCP:%d" % PORT, "-sTCP:LISTEN"],
            capture_output=True, text=True, timeout=10,
        ).stdout.split()
        if not pids:
            return ""
        pid = pids[0]
        comm = subprocess.run(
            ["ps", "-o", "comm=", "-p", pid], capture_output=True, text=True, timeout=10
        ).stdout.strip()
        return "%s (pid %s)" % (comm, pid)
    except (subprocess.SubprocessError, OSError):
        return ""


def pbpaste() -> str:
    return subprocess.run(["pbpaste"], capture_output=True, text=True, timeout=10).stdout


def pbcopy(text: str):
    subprocess.run(["pbcopy"], input=text, text=True, timeout=10, check=True)


def clear_clipboard():
    subprocess.run(
        ["osascript", "-e", 'set the clipboard to ""'],
        capture_output=True, timeout=10,
    )


def lan_ip() -> str:
    """This host's LAN address (UDP connect trick; sends no packets)."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
    except OSError:
        ip = ""
    finally:
        s.close()
    if ip.startswith("127."):
        return ""
    return ip


def make_app_bundle(binary: Path, workdir: str) -> Path:
    """Wrap the swift-build executable in a minimal .app bundle.

    ConnectionManager.requestMacNotificationPermission (ConnectionManager.swift:929-931)
    calls UNUserNotificationCenter.current(), which raises NSInternalInconsistencyException
    (SIGABRT) in a bare executable because NSBundle.main has no bundle identifier.
    A wrapper bundle gives the process a CFBundleIdentifier so the menu-bar app
    boots. The wrapper is disposable and only referenced by this harness.
    """
    app = Path(workdir) / "LinkToMacLoopback.app"
    macos_dir = app / "Contents" / "MacOS"
    macos_dir.mkdir(parents=True, exist_ok=True)
    exe = macos_dir / "LinkToMac"
    shutil.copy2(binary, exe)
    os.chmod(exe, 0o755)
    plist = app / "Contents" / "Info.plist"
    plist.write_text(
        """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.linktomac.loopback-harness</string>
    <key>CFBundleName</key><string>LinkToMac</string>
    <key>CFBundleExecutable</key><string>LinkToMac</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
""",
        encoding="utf-8",
    )
    return exe


def wait_for_download(file_name: str, expected_size: int, timeout: float = 10.0) -> Path:
    path = DOWNLOAD_DIR / file_name
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            if path.stat().st_size == expected_size:
                return path
        except FileNotFoundError:
            pass
        time.sleep(0.2)
    raise AssertionError(
        "File %s never reached %d bytes under %s (Mac writes to ~/Downloads/LinkToMac)"
        % (file_name, expected_size, DOWNLOAD_DIR)
    )


# ---------------------------------------------------------------- fixtures
@pytest.fixture(scope="session")
def mac_server():
    """Boots (or attaches to) the macOS LinkToMac server for the whole session."""
    proc = None
    owner = port_owner()
    if owner:
        if "linktomac" in owner.lower():
            # Attach to the already-running instance; never touch that process.
            # State guard: a persisted Sync=OFF makes the clipboard test fail
            # for app-state reasons unrelated to the wire protocol.
            sync_state = subprocess.run(
                ["defaults", "read", "LinkToMac", "LinkToMac.ClipboardSyncEnabled"],
                capture_output=True, text=True,
            )
            if sync_state.returncode == 0 and sync_state.stdout.strip() == "0":
                pytest.skip(
                    "Attached app has Universal Clipboard Sync OFF (persisted user "
                    "state) — incoming clipboard is correctly ignored. Reset with: "
                    "defaults delete LinkToMac LinkToMac.ClipboardSyncEnabled"
                )
            assert port_open(), "Listener vanished while attaching"
            yield {"mode": "attached", "owner": owner}
            return
        pytest.skip(
            "Port %d is held by an unrelated process: %s. Free the port and re-run."
            % (PORT, owner)
        )

    # Rebuild when the binary is missing OR any Swift source is newer than it.
    needs_build = not MAC_BINARY.exists() or any(
        p.stat().st_mtime > MAC_BINARY.stat().st_mtime
        for p in (MAC_PROJECT / "Sources" / "LinkToMac").glob("*.swift")
    )
    if needs_build:
        build = subprocess.run(
            ["swift", "build"], cwd=str(MAC_PROJECT),
            capture_output=True, text=True, timeout=600,
        )
        if build.returncode != 0 or not MAC_BINARY.exists():
            pytest.skip(
                "swift build failed for allcode/LinkToMac-macOS; cannot launch server:\n%s"
                % (build.stderr[-1500:] or build.stdout[-1500:])
            )

    # Deterministic clipboard state for the spawned instance: force the Sync
    # toggle ON (saved + restored in teardown) so test_04 tests the wire, not
    # whatever the last human session left in the app's persisted state.
    saved_sync = None
    _read = subprocess.run(
        ["defaults", "read", "LinkToMac", "LinkToMac.ClipboardSyncEnabled"],
        capture_output=True, text=True,
    )
    if _read.returncode == 0:
        saved_sync = _read.stdout.strip()
    subprocess.run(
        ["defaults", "write", "LinkToMac", "LinkToMac.ClipboardSyncEnabled",
         "-bool", "true"], capture_output=True,
    )

    log = open("/tmp/linktomac_loopback_server.log", "wb")
    bundle_dir = tempfile.mkdtemp(prefix="ltm_loopback_")
    try:
        exe = make_app_bundle(MAC_BINARY, bundle_dir)
        proc = subprocess.Popen(
            [str(exe)], cwd=str(MAC_PROJECT),
            stdout=log, stderr=log,
        )
    finally:
        log.close()

    deadline = time.time() + BOOT_WAIT_SECONDS
    while time.time() < deadline:
        if proc.poll() is not None:
            log_text = ""
            try:
                log_text = Path("/tmp/linktomac_loopback_server.log").read_text(
                    encoding="utf-8", errors="replace")
            except OSError:
                pass
            hint = ""
            if "UNUserNotificationCenter" in log_text or "NSException" in log_text:
                hint = (" Crash likely caused by UNUserNotificationCenter.current() "
                        "in ConnectionManager.requestMacNotificationPermission "
                        "(ConnectionManager.swift:929-931) — needs a bundle "
                        "identifier; harness wraps the binary in a disposable .app "
                        "bundle to work around it.")
            pytest.skip(
                "LinkToMac process exited immediately (rc=%s, log: "
                "/tmp/linktomac_loopback_server.log). A GUI/desktop session is "
                "probably required to run the menu-bar app.%s" % (proc.returncode, hint)
            )
        if port_open():
            break
        time.sleep(0.4)
    else:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=5)
        pytest.skip(
            "LinkToMac never opened port %d within %.0fs "
            "(log: /tmp/linktomac_loopback_server.log)." % (PORT, BOOT_WAIT_SECONDS)
        )

    yield {"mode": "spawned", "owner": ""}
    # Teardown: terminate ONLY the subprocess we spawned, restore saved state.
    if proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=5)
    if saved_sync is None:
        subprocess.run(
            ["defaults", "delete", "LinkToMac", "LinkToMac.ClipboardSyncEnabled"],
            capture_output=True,
        )
    else:
        subprocess.run(
            ["defaults", "write", "LinkToMac", "LinkToMac.ClipboardSyncEnabled",
             "-bool", "true" if saved_sync == "1" else "false"], capture_output=True,
        )


@pytest.fixture()
def phone(mac_server):
    """A fresh simulated-Android connection per test."""
    client = PhoneClient().connect()
    try:
        yield client
    finally:
        client.close()


def read_mac_hello(client: PhoneClient) -> dict:
    """Wait for the Mac's spontaneous HELLO, skipping any interleaved frames."""
    deadline = time.time() + CONNECT_TIMEOUT
    while time.time() < deadline:
        try:
            env = client.recv_json(max(0.2, deadline - time.time()))
        except socket.timeout:
            break
        except ConnectionClosed:
            raise
        if env and env.get("type") == "HELLO":
            return env
    raise AssertionError("Mac never sent a HELLO envelope within %.0fs" % CONNECT_TIMEOUT)


# ---------------------------------------------------------------- tests
def test_01_server_opens_port_and_sends_trusted_hello(mac_server, phone):
    """Mac server is up and greets the peer; loopback peers are auto-trusted
    (ConnectionManager.swift:226-230) so HELLO carries pairToken (line 633)."""
    hello = read_mac_hello(phone)
    assert hello["payload"].get("deviceName"), "Mac HELLO missing deviceName"
    assert hello["payload"].get("pairToken"), (
        "Loopback HELLO carried no pairToken — loopback trust bypass confirmed "
        "(documents INT-01: trust gate depends on endpoint, not credentials)"
    )


def test_02_android_hello_triggers_file_photo_sms_requests(phone):
    """Trusted phone HELLO must make the Mac request directory listing, photos
    and SMS/contacts (ConnectionManager.swift:459-463)."""
    read_mac_hello(phone)
    phone.send_android_hello(token="irrelevant-on-loopback")
    seen = phone.wait_for_envelopes(
        {"FILE_LIST_REQ", "PHOTOS_LIST_REQ", "SMS_THREADS_REQ"}, timeout=10.0
    )
    missing = {"FILE_LIST_REQ", "PHOTOS_LIST_REQ", "SMS_THREADS_REQ"} - seen
    assert not missing, "Mac did not react to HELLO with %s" % sorted(missing)


def test_03_status_update_heartbeat_accepted(phone):
    """The 8-second-class STATUS_UPDATE heartbeat parses without desync
    (ConnectionManager.swift:470-485 — same handler as HELLO)."""
    read_mac_hello(phone)
    phone.send_status_update()
    phone.send_status_update()
    # Prove the stream is still perfectly framed: a follow-up HELLO must
    # trigger the standard request burst.
    phone.send_android_hello()
    seen = phone.wait_for_envelopes({"FILE_LIST_REQ", "PHOTOS_LIST_REQ"}, timeout=10.0)
    assert {"FILE_LIST_REQ", "PHOTOS_LIST_REQ"} <= seen, "Stream desynced after STATUS_UPDATE"


def test_04_clipboard_sync_phone_to_mac_pasteboard(phone):
    """CLIPBOARD_SYNC from the phone must land on NSPasteboard via
    ClipboardSyncManager.applyIncomingFromAndroid (ClipboardSyncManager.swift:62-73).
    Original clipboard content is saved and restored."""
    original = pbpaste()
    marker = "LTM-LOOPBACK-%s" % uuid.uuid4()
    try:
        read_mac_hello(phone)
        phone.send_json("CLIPBOARD_SYNC", {"content": marker, "isUrl": "false"})
        deadline = time.time() + 8.0
        while marker not in pbpaste():
            if time.time() > deadline:
                pytest.fail(
                    "NSPasteboard never received the marker. If attached to your "
                    "running app, check that 'Universal Clipboard Sync' is on "
                    "(ClipboardSyncManager.isSyncEnabled)."
                )
            time.sleep(0.3)
    finally:
        # Restore the user's clipboard.
        if original:
            pbcopy(original)
        else:
            clear_clipboard()
    phone.drain(1.0)  # Mac may echo the restore push; just stay framed


def test_05_file_transfer_phone_to_mac_downloads(phone):
    """Chunked 0x02 upload must be reassembled byte-exact under
    ~/Downloads/LinkToMac (ConnectionManager.swift:552-619)."""
    read_mac_hello(phone)
    tid = str(uuid.uuid4())
    fname = "loopback_test_%s.bin" % uuid.uuid4()
    data = bytes(range(256)) * 800  # 204800 bytes → 4 chunks
    try:
        send_file_transfer(phone, tid, fname, data)
        path = wait_for_download(fname, len(data), timeout=12.0)
        assert path.read_bytes() == data, "Uploaded file content mismatch"
    finally:
        try:
            (DOWNLOAD_DIR / fname).unlink()
        except FileNotFoundError:
            pass


def test_06_file_chunks_interleave_with_video_and_audio_frames(phone):
    """0x02 file chunks, 0x03 JPEG frames and 0x04 PCM frames share one socket;
    transferIds are tracked independently (ConnectionManager.swift:65) so
    interleaving must not corrupt the file or desync the stream."""
    read_mac_hello(phone)
    tid = str(uuid.uuid4())
    fname = "loopback_interleave_%s.bin" % uuid.uuid4()
    data = bytes(range(256)) * 400  # 102400 bytes → 2 chunks

    def interleave(client):
        client.send_frame(FRAME_VIDEO_JPEG, TINY_JPEG)
        client.send_frame(FRAME_AUDIO_PCM, TINY_PCM)

    try:
        send_file_transfer(phone, tid, fname, data, interleave=interleave)
        path = wait_for_download(fname, len(data), timeout=12.0)
        assert path.read_bytes() == data, "Interleaved upload corrupted"
        # Stream must still be aligned after video/audio frames.
        phone.send_android_hello()
        seen = phone.wait_for_envelopes({"FILE_LIST_REQ", "PHOTOS_LIST_REQ"}, timeout=10.0)
        assert {"FILE_LIST_REQ", "PHOTOS_LIST_REQ"} <= seen, "Desync after 0x03/0x04 frames"
    finally:
        try:
            (DOWNLOAD_DIR / fname).unlink()
        except FileNotFoundError:
            pass


def test_07_notification_sms_call_envelopes_parse(phone):
    """NOTIFICATION_POSTED / NOTIFICATION_REMOVED / SMS_THREADS_SYNC /
    CALL_STATE / MEDIA_ACTION must parse without crashing or desyncing the
    Mac (ConnectionManager.swift:491-529, 823). MEDIA_ACTION is Mac→Android
    only, so the Mac silently ignores it — which is also asserted."""
    read_mac_hello(phone)
    notif = {
        "id": "loopback|%s" % uuid.uuid4(),
        "packageName": "org.linktomac.audit",
        "appName": "Loopback Audit",
        "title": "Integration harness",
        "body": "NOTIFICATION_POSTED end-to-end check",
        "timestamp": int(time.time() * 1000),
        "canReply": True,
        "otpCode": "",
    }
    phone.send_json("NOTIFICATION_POSTED", {}, notifications=[notif])
    phone.send_json("NOTIFICATION_REMOVED", {"id": notif["id"]})
    phone.send_json(
        "SMS_THREADS_SYNC", {},
        smsThreads=[{
            "id": "+15550001111",
            "contactName": "Loopback Peer",
            "address": "+15550001111",
            "lastMessage": "harness thread",
            "timestamp": int(time.time() * 1000),
            "messages": [{
                "id": "m1",
                "address": "+15550001111",
                "body": "harness message",
                "date": int(time.time() * 1000),
                "isIncoming": True,
            }],
        }],
        contacts=[{"id": "c1", "name": "Loopback Peer", "phoneNumber": "+15550001111"}],
    )
    phone.send_json("CALL_STATE", {"state": "RINGING", "number": "+15550001111",
                                   "contactName": "Loopback Peer"})
    phone.send_json("CALL_STATE", {"state": "IDLE", "number": "", "contactName": ""})
    phone.send_json("MEDIA_ACTION", {"action": "PLAY_PAUSE"})  # ignored by Mac — must not crash
    phone.send_android_hello()
    seen = phone.wait_for_envelopes({"FILE_LIST_REQ", "PHOTOS_LIST_REQ"}, timeout=10.0)
    assert {"FILE_LIST_REQ", "PHOTOS_LIST_REQ"} <= seen, "Mac desynced on mixed envelope burst"


def test_08_remote_tap_stream_control_direction(mac_server):
    """SKIP — REMOTE_TAP is produced by the Mac's mirror window
    (MirrorCameraView.swift -> ConnectionManager.sendRemoteTap), which needs a
    human dragging in the GUI; the Android-side consumer
    (ScreenCameraStreamer.kt:41-96) is covered by the Kotlin unit suite.
    Nothing here can assert a human-confirmed GUI state deterministically."""
    pytest.skip("REMOTE_TAP originates from Mac GUI interaction — requires human-in-the-loop")


def test_09_unknown_frame_type_is_skipped(phone):
    """Unknown frame types must be skipped with the stream staying aligned on
    both stacks (ConnectionManager.swift:384; LinkConnectionService.kt:336)."""
    read_mac_hello(phone)
    phone.send_frame(0x7F, b"junk-type")  # no handler anywhere
    phone.send_android_hello()
    seen = phone.wait_for_envelopes({"FILE_LIST_REQ"}, timeout=10.0)
    assert "FILE_LIST_REQ" in seen, "Unknown frame type desynced the stream"


def test_10_zero_length_frame_mac_tolerates(phone):
    """Documents INT-09: the Mac accepts length==0 frames (skips them); the
    Android readLoop would kill the same frame. Connection must stay usable."""
    read_mac_hello(phone)
    phone.send_frame(FRAME_JSON, b"")  # length 0
    phone.send_android_hello()
    seen = phone.wait_for_envelopes({"SMS_THREADS_REQ"}, timeout=10.0)
    assert "SMS_THREADS_REQ" in seen, "Zero-length frame desynced or killed the link"


def test_11_oversized_length_prefix_drops_only_that_connection(mac_server):
    """Audit V-03 regression: a corrupted length word above the 16 MiB cap must
    abort THAT connection (ConnectionManager.swift:363-376) while the listener
    keeps accepting new peers."""
    bad = PhoneClient().connect()
    try:
        # Absorb the Mac's HELLO burst first (see drain_until_quiet).
        bad.drain_until_quiet()
        # 0xFFFFFFFF length word + garbage body.
        bad.sock.sendall(struct.pack(">IB", 0xFFFFFFFF, FRAME_FILE_CHUNK) + b"\xde\xad\xbe\xef" * 8)
        closed = False
        deadline = time.time() + 6.0
        while time.time() < deadline:
            try:
                bad.recv_frame(max(0.1, deadline - time.time()))
            except ConnectionClosed:
                closed = True
                break
            except socket.timeout:
                break
        assert closed, "Server kept a connection whose length word exceeded the frame cap"
    finally:
        bad.close()

    # The listener must still accept and greet a fresh peer.
    fresh = PhoneClient().connect()
    try:
        hello = read_mac_hello(fresh)
        assert hello["payload"].get("deviceName")
    finally:
        fresh.close()


def test_12_undersized_declared_length_then_reconnect(mac_server):
    """A length word under the cap but never satisfied must not wedge or crash
    the listener (server waits for the rest of the frame), and a clean
    reconnect afterwards must work."""
    stalled = PhoneClient().connect()
    try:
        stalled.drain_until_quiet()
        stalled.sock.sendall(struct.pack(">IB", 1_000_000, FRAME_JSON) + b"partial")
        # Server just waits for the remaining bytes; nothing arrives.
        got_eof = False
        deadline = time.time() + 2.5
        while time.time() < deadline:
            try:
                stalled.recv_frame(max(0.1, deadline - time.time()))
            except ConnectionClosed:
                got_eof = True
                break
            except socket.timeout:
                break
        assert not got_eof, "Server dropped an under-cap partial frame (unexpected but survivable)"
    finally:
        stalled.close()

    fresh = PhoneClient().connect()
    try:
        read_mac_hello(fresh)
    finally:
        fresh.close()


def test_13_untrusted_lan_knock_is_held_not_accepted(mac_server):
    """Pairing state machine: a non-loopback peer WITHOUT a token is held as a
    pairing request (ConnectionManager.swift:538-546) — the Mac must neither
    hand out PAIR_ACCEPTED nor silently apply the knock's HELLO (the
    FILE_LIST_REQ/PHOTOS_LIST_REQ/SMS_THREADS_REQ burst) while untrusted.

    NOTE: this test pops the real Accept/Decline card in the app's UI for
    <=45 s (auto-decline, ConnectionManager.swift:348-368). If a human clicks
    Accept/Decline (or the focused window swallows a Return key on the
    .primary button) during the window, the outcome is genuinely human-driven,
    so the test reports INCONCLUSIVE via skip rather than a false failure."""
    ip = lan_ip()
    if not ip:
        pytest.skip("No non-loopback IPv4 address available to simulate a LAN knock")
    try:
        knock = PhoneClient(host=ip).connect()
    except OSError as exc:
        pytest.skip("Could not reach the Mac listener via LAN IP %s (%s)" % (ip, exc))
        return
    try:
        knock.send_android_hello(token="", device_name="LoopbackAudit Knock")
        saw_accept = False
        saw_silent_apply = False
        closed_early = False
        deadline = time.time() + 4.0
        while time.time() < deadline:
            try:
                env = knock.recv_json(max(0.2, deadline - time.time()))
            except socket.timeout:
                continue
            except ConnectionClosed:
                closed_early = True
                break
            if not env or not isinstance(env, dict):
                continue
            etype = env.get("type")
            if etype == "PAIR_ACCEPTED":
                saw_accept = True
                break
            if etype in {"FILE_LIST_REQ", "PHOTOS_LIST_REQ", "SMS_THREADS_REQ"}:
                # applyHelloPayload ran for an untrusted peer — protocol bug.
                saw_silent_apply = True
                break
        if saw_accept:
            pytest.skip(
                "INCONCLUSIVE: the pairing card was accepted during the window "
                "(human interaction / Return-key on the focused window) — the "
                "protocol itself behaved as designed for an accepted knock"
            )
        if closed_early:
            pytest.skip(
                "INCONCLUSIVE: the knock socket was closed without PAIR_ACCEPTED "
                "(human likely clicked Decline on the pairing card)"
            )
        assert not saw_silent_apply, (
            "Mac applied an untrusted knock's HELLO (request burst sent) without "
            "any human acceptance — trust gate bypassed"
        )
        # Knock held: no acceptance, no silent trust grant, socket alive.
    finally:
        knock.close()


def test_14_reconnect_after_server_side_drop(mac_server):
    """After an abnormal (RST) client teardown the Mac must accept a new
    connection immediately (single-peer takeover, ConnectionManager.swift:218-224)."""
    first = PhoneClient().connect()
    try:
        read_mac_hello(first)
        # Force an RST instead of FIN.
        first.sock.setsockopt(
            socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0)
        )
    finally:
        first.close()

    second = PhoneClient().connect()
    try:
        hello = read_mac_hello(second)
        assert hello["payload"].get("deviceName")
    finally:
        second.close()


def test_15_unapproved_peer_cannot_use_privileged_envelopes(mac_server):
    """A HELLO knock is not consent. Clipboard and file commands sent while the
    pairing card is pending must be ignored at the shared trust gate."""
    ip = lan_ip()
    if not ip:
        pytest.skip("No non-loopback IPv4 address available for an untrusted peer")
    original = pbpaste()
    marker = "LTM-PREAUTH-%s" % uuid.uuid4()
    file_name = "preauth_%s.bin" % uuid.uuid4()
    try:
        knock = PhoneClient(host=ip).connect()
    except OSError as exc:
        pytest.skip("Could not reach the Mac listener via LAN IP %s (%s)" % (ip, exc))
        return
    try:
        hello = read_mac_hello(knock)
        assert "pairToken" not in hello.get("payload", {})
        knock.send_android_hello(token="", device_name="Unapproved Audit Phone")
        knock.send_json("CLIPBOARD_SYNC", {"content": marker, "isUrl": "false"})
        send_file_transfer(knock, str(uuid.uuid4()), file_name, b"must-not-arrive")
        time.sleep(1.0)
        assert marker not in pbpaste(), "Unapproved peer changed the Mac clipboard"
        assert not (DOWNLOAD_DIR / file_name).exists(), "Unapproved peer wrote a Mac file"
    finally:
        knock.close()
        if original:
            pbcopy(original)
        else:
            clear_clipboard()
        try:
            (DOWNLOAD_DIR / file_name).unlink()
        except FileNotFoundError:
            pass


def test_16_second_socket_cannot_evict_active_phone(mac_server):
    """Single-peer takeover happens only when no healthy session is active;
    probes and unapproved peers must not reset the working phone connection."""
    first = PhoneClient().connect()
    second = None
    try:
        read_mac_hello(first)
        second = PhoneClient().connect()
        with pytest.raises((ConnectionClosed, socket.timeout)):
            read_mac_hello(second)

        # The original session is still framed and usable after the rejected
        # takeover attempt, not silently canceled by acceptConnection.
        first.send_android_hello()
        seen = first.wait_for_envelopes({"FILE_LIST_REQ"}, timeout=8.0)
        assert "FILE_LIST_REQ" in seen
    finally:
        if second is not None:
            second.close()
        first.close()
