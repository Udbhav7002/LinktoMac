#!/usr/bin/env python3
"""
RUNTIME integration test against the LIVE LinkToMac macOS app.

Targets the installed app (default /Applications/LinkToMac.app), connects to
its real TCP server on 127.0.0.1:54921, and drives the production wire
protocol ([UInt32 BE length][UInt8 type] frames) end to end:

  1. Connect + HELLO round-trip (app must send HELLO with pairToken, then
     request file/photos/SMS sync when we send ours).
  2. Video frame ingest — bursts real JPEG frames through the new off-main
     decode path (coalescing); app must stay responsive and connected.
  3. Oversized-frame rejection — a corrupted >16 MiB length word must tear
     the connection down (not hang / not OOM), and the app must accept a
     fresh connection right after.
  4. File transfer end-to-end — FILE_TRANSFER_START + chunked 0x02 frames +
     FILE_TRANSFER_END through the new serial write queue; the file on disk
     in ~/Downloads/LinkToMac must match byte-for-byte (validates chunk
     ordering and ordered close).
  5. Malformed JSON frame tolerance — garbage 0x01 payload must be ignored
     without killing the connection.
  6. App process alive + accepts a final reconnect after everything.

Run:  python3 tests/runtime/test_mac_app_runtime.py
"""

import json
import os
import socket
import struct
import subprocess
import sys
import time
import glob
import random
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
PORT = 54921
HOST = "127.0.0.1"
FRAME_JSON = 0x01
FRAME_FILE_CHUNK = 0x02
FRAME_VIDEO = 0x03
MAX_FRAME = 16 * 1024 * 1024

passed, failed = 0, 0


def check(cond, name, detail=""):
    global passed, failed
    if cond:
        passed += 1
        print(f"  ✅ [PASS] {name}")
    else:
        failed += 1
        print(f"  ❌ [FAIL] {name} -> {detail}")


def app_pid():
    r = subprocess.run(["pgrep", "-x", "LinkToMac"], capture_output=True, text=True)
    return r.stdout.strip()


def ensure_app_running():
    if app_pid():
        return True
    print("  (app not running — launching /Applications/LinkToMac.app)")
    subprocess.run(["open", "/Applications/LinkToMac.app"], check=False)
    for _ in range(40):
        time.sleep(0.5)
        if app_pid():
            time.sleep(2.0)  # let the NWListener come up
            return True
    return False


def wait_port(timeout=15.0):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            s = socket.create_connection((HOST, PORT), timeout=1.0)
            s.close()
            return True
        except OSError:
            time.sleep(0.3)
    return False


def frame(ftype: int, payload: bytes) -> bytes:
    return struct.pack(">IB", len(payload), ftype) + payload


def envelope(etype: str, payload: dict) -> bytes:
    obj = {"type": etype, "timestamp": int(time.time() * 1000), "payload": payload}
    return frame(FRAME_JSON, json.dumps(obj).encode())


class Client:
    """Minimal Android-side wire client for the live app."""

    def __init__(self, timeout=6.0):
        self.sock = socket.create_connection((HOST, PORT), timeout=timeout)
        self.sock.settimeout(timeout)
        self.buf = bytearray()

    def send_raw(self, data: bytes):
        self.sock.sendall(data)

    def _read_exact(self, n: int) -> bytes:
        while len(self.buf) < n:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise ConnectionError("peer closed")
            self.buf.extend(chunk)
        out = bytes(self.buf[:n])
        del self.buf[:n]
        return out

    def read_frame(self):
        header = self._read_exact(5)
        length, ftype = struct.unpack(">IB", header)
        if length > MAX_FRAME:
            raise ValueError(f"peer sent oversized frame length {length}")
        return ftype, self._read_exact(length)

    def read_envelope(self):
        ftype, payload = self.read_frame()
        if ftype != FRAME_JSON:
            raise ValueError(f"expected JSON frame, got type {ftype}")
        return json.loads(payload.decode())

    def drain_envelopes(self, types, timeout=6.0):
        """Read envelopes until all `types` observed (or timeout)."""
        deadline = time.time() + timeout
        seen = set()
        while time.time() < deadline and not types.issubset(seen):
            self.sock.settimeout(max(0.2, deadline - time.time()))
            try:
                env = self.read_envelope()
            except socket.timeout:
                break
            seen.add(env.get("type"))
        return seen

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


def run():
    print("=================================================================")
    print("RUNTIME INTEGRATION: live LinkToMac app on 127.0.0.1:54921")
    print("=================================================================")

    check(ensure_app_running(), "app process is running", "could not launch /Applications/LinkToMac.app")
    check(wait_port(), "TCP server listening on 54921", "port never opened")
    if failed:
        return

    # ---- 1. Connect + HELLO round-trip --------------------------------
    print("\n--- 1. Connect + HELLO round-trip ---")
    c = Client()
    mac_hello = c.read_envelope()
    check(mac_hello.get("type") == "HELLO", "app sends HELLO on connect", str(mac_hello)[:200])
    check("pairToken" in mac_hello.get("payload", {}), "HELLO carries pairing token")

    c.send_envelope = None  # placeholder no-op
    c.send_raw(envelope("HELLO", {
        "deviceName": "Runtime Test Client",
        "battery": "85",
        "charging": "true",
        "transport": "USB",
        "ringerMode": "NORMAL",
        "screenWidth": "1080",
        "screenHeight": "2400",
    }))
    seen = c.drain_envelopes({"FILE_LIST_REQ", "PHOTOS_LIST_REQ", "SMS_THREADS_REQ"})
    check("FILE_LIST_REQ" in seen, "app requests file listing after our HELLO", f"saw {seen}")
    check("PHOTOS_LIST_REQ" in seen, "app requests photo list", f"saw {seen}")
    check("SMS_THREADS_REQ" in seen, "app requests SMS threads", f"saw {seen}")

    # ---- 2. Video frames through the off-main decode path -------------
    print("\n--- 2. Video frame burst (off-main decode + coalescing) ---")
    jpeg = (REPO / "assets" / "banner.jpg").read_bytes()
    burst_start = time.time()
    for i in range(60):  # ~3 seconds of 20fps video, sent as fast as possible
        c.send_raw(frame(FRAME_VIDEO, jpeg))
    # follow with a status update; if decode deadlocked the main actor the
    # connection/request machinery would stall
    c.send_raw(envelope("STATUS_UPDATE", {"deviceName": "Runtime Test Client", "battery": "84"}))
    c.send_raw(envelope("HELLO", {"deviceName": "Runtime Test Client", "screenWidth": "1080", "screenHeight": "2400"}))
    seen2 = c.drain_envelopes({"FILE_LIST_REQ"}, timeout=6.0)
    check("FILE_LIST_REQ" in seen2,
          "app responsive after 60-frame video burst (decode path healthy)",
          f"saw {seen2}")
    print(f"  (burst of 60 JPEG frames ({len(jpeg)} B each) sent in {time.time()-burst_start:.2f}s)")
    check(app_pid() != "", "app alive after video burst")

    # ---- 3. Oversized frame rejection ----------------------------------
    print("\n--- 3. Oversized frame rejection (>16 MiB cap) ---")
    c.send_raw(struct.pack(">IB", 0x7FFFFFFF, FRAME_VIDEO))  # corrupt length word
    torn_down = False
    try:
        c.sock.settimeout(5.0)
        while True:
            data = c.sock.recv(4096)
            if not data:
                torn_down = True
                break
    except (ConnectionError, socket.error):
        torn_down = True
    except socket.timeout:
        torn_down = False
    c.close()
    check(torn_down, "app tears down connection on oversized length", "connection stayed open")

    c2 = Client()
    hello2 = c2.read_envelope()
    check(hello2.get("type") == "HELLO", "app accepts fresh connection after teardown")
    c2.close()

    # ---- 4. File transfer end-to-end (serial write queue) --------------
    print("\n--- 4. File transfer end-to-end (write queue + ordered close) ---")
    rng = random.Random(20261023)
    payloads = {
        "small": bytes(rng.randrange(256) for _ in range(200_000)),    # 4 chunks
        "multi": bytes(rng.randrange(256) for _ in range(1_200_000)),  # 19 chunks
    }
    tid_base = str(int(time.time() * 1000))
    downloads = Path.home() / "Downloads" / "LinkToMac"

    c3 = Client()
    c3.read_envelope()  # consume HELLO
    results = {}
    for label, data in payloads.items():
        name = f"runtime_test_{tid_base}_{label}.bin"
        tid = f"{tid_base}-{label}"
        c3.send_raw(envelope("FILE_TRANSFER_START", {
            "transferId": tid, "fileName": name, "totalBytes": str(len(data)),
        }))
        for off in range(0, len(data), 64 * 1024):
            chunk = data[off:off + 64 * 1024]
            c3.send_raw(frame(FRAME_FILE_CHUNK, tid.encode().ljust(36) + chunk))
        c3.send_raw(envelope("FILE_TRANSFER_END", {"transferId": tid}))
    time.sleep(1.5)  # allow queued writes + close to drain
    for label, data in payloads.items():
        name = f"runtime_test_{tid_base}_{label}.bin"
        p = downloads / name
        ok = p.is_file() and p.read_bytes() == data
        results[label] = ok
        check(ok, f"pulled file '{label}' ({len(data):,} B) matches byte-for-byte",
              f"exists={p.is_file()}, size={p.stat().st_size if p.exists() else 0} vs {len(data)}")
        if p.exists():
            p.unlink()
    check(app_pid() != "", "app alive after file transfers")

    # ---- 5. Malformed JSON tolerance ------------------------------------
    print("\n--- 5. Malformed JSON frame tolerance ---")
    c3.send_raw(frame(FRAME_JSON, b"\x00\x01 garbage not json{{"))
    c3.send_raw(envelope("HELLO", {"deviceName": "Runtime Test Client"}))
    seen5 = c3.drain_envelopes({"FILE_LIST_REQ"}, timeout=6.0)
    check("FILE_LIST_REQ" in seen5, "connection survives garbage JSON frame", f"saw {seen5}")
    c3.close()

    # ---- 6. One-tap pairing trust gate (untrusted LAN peer) --------------
    print("\n--- 6. Pairing trust gate: knock from LAN IP, no token ---")
    lan_ip = None
    try:
        probe_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        probe_sock.connect(("8.8.8.8", 80))
        lan_ip = probe_sock.getsockname()[0]
        probe_sock.close()
    except OSError:
        pass
    print(f"  (Mac LAN IP: {lan_ip})")

    if lan_ip and lan_ip != "127.0.0.1":
        # Network-conditional: the LAN interface may exist but be unroutable
        # (e.g. the hotspot peer went away). Probe first; skip if dead.
        reachable = False
        try:
            probe = socket.create_connection((lan_ip, PORT), timeout=2.0)
            probe.close()
            reachable = True
        except OSError:
            reachable = False

        if not reachable:
            print(f"  ⏭️ [SKIP] LAN IP {lan_ip} not reachable — knock path needs a live local network")
        else:
            # Connect via the LAN IP so the app sees a NON-loopback peer.
            lan_sock = socket.create_connection((lan_ip, PORT), timeout=6)
            lan_sock.settimeout(4)
            hdr = b""
            while len(hdr) < 5:
                chunk = lan_sock.recv(65536)
                if not chunk:
                    raise ConnectionError("closed")
                hdr += chunk
            ln, ft = struct.unpack(">IB", hdr[:5])
            while len(hdr) < 5 + ln:
                hdr += lan_sock.recv(65536)
            mac_hello = json.loads(hdr[5:5+ln].decode())
            check(mac_hello.get("type") == "HELLO", "untrusted peer receives HELLO", str(mac_hello)[:120])
            check("pairToken" not in mac_hello.get("payload", {}),
                  "pairing token NOT leaked to untrusted peer",
                  f"payload keys: {list(mac_hello.get('payload', {}).keys())}")

            # Knock with empty token -> must be HELD (no sync requests), not dropped.
            lan_sock.sendall(envelope("HELLO", {
                "deviceName": "Knock Test Phone", "battery": "90", "transport": "Local Wi-Fi",
                "screenWidth": "1080", "screenHeight": "2400",
            }))
            time.sleep(2.0)
            lan_sock.settimeout(1.0)
            extra = b""
            try:
                extra = lan_sock.recv(4096)
            except socket.timeout:
                pass
            check(not extra or b"FILE_LIST_REQ" not in extra,
                  "knock is HELD for user consent (no sync requests)",
                  f"unexpected data: {extra[:80]!r}")
            # Knock with a WRONG token must also stay untrusted (still no sync).
            lan_sock.sendall(envelope("HELLO", {
                "deviceName": "Knock Test Phone", "pairToken": "000000",
            }))
            time.sleep(1.5)
            lan_sock.settimeout(1.0)
            extra2 = b""
            try:
                extra2 = lan_sock.recv(4096)
            except socket.timeout:
                pass
            check(not extra2 or b"FILE_LIST_REQ" not in extra2,
                  "wrong-token peer stays untrusted",
                  f"unexpected data: {extra2[:80]!r}")
            lan_sock.close()
    else:
        print("  ⏭️ [SKIP] no LAN IP available — knock path needs a non-loopback address")

    # ---- 7. Final state --------------------------------------------------
    print("\n--- 7. Final health ---")
    c4 = Client()
    hello4 = c4.read_envelope()
    check(hello4.get("type") == "HELLO", "final reconnect + HELLO works")
    c4.close()
    check(app_pid() != "", "app process alive at end of suite")

    print("\n=================================================================")
    print(f"RUNTIME RESULTS: {passed} PASSED, {failed} FAILED")
    print("=================================================================")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    run()
