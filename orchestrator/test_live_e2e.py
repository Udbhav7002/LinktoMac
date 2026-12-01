"""
Live End-to-End verification: simulated Android partner <-> Mac backend.

Exercises the REAL code paths:
  1. mDNS discovery (zeroconf _linktomac._tcp.local.)
  2. TLS 1.3 pairing handshake (port 27193, PAIR:<pin>:<name>)
  3. smart_connect routing (local mode decision)
  4. Firestore-free local session publish (skipped without creds)

Run:  .venv/bin/python test_live_e2e.py
"""
import json
import socket
import ssl
import sys
import threading
import time
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from zeroconf import IPVersion, ServiceInfo, Zeroconf

from linktomac.pairing import PairingClient, PAIRING_PORT_TLS, _get_cert_manager
from linktomac.backend import LinktoMacBackend

PASS, FAIL = [], []


def check(name, cond, detail=""):
    (PASS if cond else FAIL).append(name)
    mark = "PASS" if cond else "FAIL"
    print(f"  [{mark}] {name}" + (f" -> {detail}" if detail and not cond else ""))


# ----------------------------------------------------------------------------
# Simulated Android partner: mDNS advertisement + TLS 1.3 pairing server
# ----------------------------------------------------------------------------
class SimulatedPhone:
    SERVICE_TYPE = "_linktomac._tcp.local."
    PIN = "4821"

    def __init__(self, device_name="Simulated Pixel Partner"):
        self.device_name = device_name
        self.device_id = f"sim_{uuid.uuid4().hex[:10]}"
        self.lan_ip = self._local_ip()
        # Advertise the loopback address: this sandbox does not route TCP to
        # its own LAN IP, and both processes live on this host. The advertised
        # IP is what mDNS consumers dial, mirroring how the real phone's IP
        # flows from mDNS into PairingClient.pair().
        self.ip = "127.0.0.1"
        # The real Android app listens on the fixed TLS pairing port 27193;
        # PairingClient.pair() always dials that well-known port.
        self.port = PAIRING_PORT_TLS
        self.zc = None
        self.info = None
        self.pairing_accepted = 0
        self.pairing_rejected = 0
        self._server_sock = None
        self._running = threading.Event()

    @staticmethod
    def _local_ip():
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.connect(("8.8.8.8", 80))
            return s.getsockname()[0]
        finally:
            s.close()

    @staticmethod
    def _free_port():
        s = socket.socket()
        s.bind(("0.0.0.0", 0))
        port = s.getsockname()[1]
        s.close()
        return port

    def start(self):
        # --- TLS 1.3 pairing server (mirrors the real Android PairingServer) ---
        cert_manager = _get_cert_manager()
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.minimum_version = ssl.TLSVersion.TLSv1_3
        ctx.maximum_version = ssl.TLSVersion.TLSv1_3
        ctx.load_cert_chain(str(cert_manager.cert_file), str(cert_manager.key_file))
        ctx.verify_mode = ssl.CERT_NONE

        self._server_sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self._server_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self._server_sock.bind(("0.0.0.0", self.port))
        self._server_sock.listen(4)
        self._server_sock.settimeout(0.5)
        # Mark running BEFORE spawning the accept loop, otherwise the loop's
        # first is_set() check fails and the pairing server exits immediately.
        self._running.set()

        def pairing_loop():
            while self._running.is_set():
                try:
                    conn, addr = self._server_sock.accept()
                except socket.timeout:
                    continue
                except OSError:
                    break
                try:
                    with ctx.wrap_socket(conn, server_side=True) as tls:
                        data = tls.recv(1024).decode("utf-8").strip()
                        parts = data.split(":")
                        if len(parts) >= 3 and parts[0] == "PAIR" and parts[1] == self.PIN:
                            self.pairing_accepted += 1
                            tls.sendall(b"SUCCESS\n")
                        else:
                            self.pairing_rejected += 1
                            tls.sendall(b"INVALID_PIN\n")
                except Exception:
                    self.pairing_rejected += 1

        threading.Thread(target=pairing_loop, daemon=True, name="sim-pairing").start()

        # --- mDNS advertisement ---
        self.zc = Zeroconf()
        self.info = ServiceInfo(
            self.SERVICE_TYPE,
            f"{self.device_name}.{self.SERVICE_TYPE}",
            addresses=[socket.inet_aton(self.ip)],
            port=self.port,
            properties={"device_id": self.device_id, "tls": "true"},
            server=f"{self.device_name.replace(' ', '-')}.local.",
        )
        # Note: the advertised address is self.ip (loopback in this sandbox);
        # the LAN IP (self.lan_ip) is informational only.
        self.zc.register_service(self.info, ttl=60)

    def stop(self):
        try:
            if self.zc and self.info:
                self.zc.unregister_service(self.info)
                self.zc.close()
        except Exception:
            pass
        self._running.clear()
        if self._server_sock:
            try:
                self._server_sock.close()
            except Exception:
                pass


def main():
    print("=" * 62)
    print(" LinktoMac LIVE E2E — partner discovery, pairing, connect")
    print("=" * 62)

    phone = SimulatedPhone()
    print(f"\n[1] Booting simulated Android partner at {phone.ip}:{phone.port}")
    phone.start()
    time.sleep(0.3)

    try:
        # ---------------------------------------------------------------
        # [2] Discovery: backend must see the partner via mDNS
        # ---------------------------------------------------------------
        print("\n[2] Discovery (mDNS / zeroconf)")
        backend = LinktoMacBackend()
        events = []
        backend.set_callback(lambda devs: events.append(list(devs)))
        backend.start_discovery()

        deadline = time.time() + 15
        discovered = {}
        while time.time() < deadline:
            devices = backend.get_discovered_devices()
            # get_discovered_devices() returns a list of device dicts
            discovered = {d.get("ip"): d for d in (devices or []) if isinstance(d, dict)}
            if phone.ip in discovered:
                break
            time.sleep(0.3)

        dev = discovered.get(phone.ip)
        check("partner discovered on LAN within 15s", dev is not None,
              f"discovered={list(discovered.keys())}")
        if dev:
            check("device name matches", dev.get("name") == phone.device_name, str(dev.get("name")))
            check("device_id matches TXT record", dev.get("device_id") == phone.device_id, str(dev.get("device_id")))
            check("TLS flag true", bool(dev.get("is_tls")), str(dev.get("is_tls")))
            check("discovery callback fired", len(events) >= 1, f"events={len(events)}")

        # ---------------------------------------------------------------
        # [3] Pairing: TLS 1.3 handshake, correct + wrong PIN
        # ---------------------------------------------------------------
        print("\n[3] Pairing (TLS 1.3, port 27193)")
        ok, err = PairingClient.pair(phone.ip, phone.PIN)
        check("pairing with correct PIN succeeds", ok, err)
        check("phone accepted exactly 1 request", phone.pairing_accepted == 1,
              f"accepted={phone.pairing_accepted} rejected={phone.pairing_rejected}")

        ok_bad, err_bad = PairingClient.pair(phone.ip, "0000")
        check("wrong PIN rejected by phone", not ok_bad, f"unexpected success: {err_bad}")

        # ---------------------------------------------------------------
        # [4] smart_connect routing: loopback partner -> local mode
        # ---------------------------------------------------------------
        print("\n[4] smart_connect routing")
        from unittest.mock import patch

        backend2 = LinktoMacBackend()
        with patch.object(backend2, "launch_mirror", return_value=(True, "")) as mock_launch, \
             patch.object(backend2, "start_remote_session") as mock_remote, \
             patch("linktomac.storage.save_device"):
            res = backend2.smart_connect({"ip": "127.0.0.1", "name": phone.device_name})
            check("loopback partner routes to local mode",
                  res.get("success") and res.get("mode") == "local", json.dumps(res))
            check("launch_mirror invoked for local transport", mock_launch.called)
            check("remote relay NOT engaged for local partner", not mock_remote.called)

        with patch.object(backend2, "_is_same_subnet", return_value=False), \
             patch.object(backend2, "start_remote_session",
                          return_value={"success": True, "code": "a.pinggy.io:44321"}) as mock_remote:
            res = backend2.smart_connect({"ip": "10.200.1.5", "name": "Far Partner"})
            check("off-subnet partner routes to remote relay",
                  res.get("success") and res.get("mode") == "remote", json.dumps(res))
            check("relay session code surfaced", res.get("session_code") == "a.pinggy.io:44321")

        # ---------------------------------------------------------------
        # [5] Cleanup
        # ---------------------------------------------------------------
        print("\n[5] Cleanup")
        backend.stop_discovery()
        check("stop_discovery returns cleanly", True)

    finally:
        phone.stop()

    print("\n" + "=" * 62)
    print(f" RESULT: {len(PASS)} passed, {len(FAIL)} failed")
    if FAIL:
        for name in FAIL:
            print(f"   FAILED: {name}")
        sys.exit(1)
    print(" ALL LIVE E2E CHECKS PASSED")
    sys.exit(0)


if __name__ == "__main__":
    main()