"""
Standalone simulated Android partner for manual testing.

Matches the CURRENT LinktoMac protocols:
  - mDNS advertisement (_linktomac._tcp.local. with device_id + tls TXT records)
  - TLS 1.3 pairing server on port 27193 (PAIR:<pin>:<name> -> SUCCESS/INVALID_PIN)

Run:  python3 simulate_android_app.py
Pair from the Mac app (discovered automatically) or via:
  PairingClient.pair("127.0.0.1", PIN)
"""
import socket
import ssl
import sys
import threading
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from zeroconf import ServiceInfo, Zeroconf

from linktomac.pairing import PAIRING_PORT_TLS, _get_cert_manager

PIN = "1234"
DEVICE_NAME = "Simulated Pixel Phone"


def local_ip():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))
        return s.getsockname()[0]
    finally:
        s.close()


def pairing_server(cert_manager):
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_3
    ctx.maximum_version = ssl.TLSVersion.TLSv1_3
    ctx.load_cert_chain(str(cert_manager.cert_file), str(cert_manager.key_file))
    ctx.verify_mode = ssl.CERT_NONE

    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(("0.0.0.0", PAIRING_PORT_TLS))
    sock.listen(4)
    print(f"TLS 1.3 pairing server on port {PAIRING_PORT_TLS}. Expected PIN: {PIN}")
    while True:
        conn, addr = sock.accept()
        try:
            with ctx.wrap_socket(conn, server_side=True) as tls:
                data = tls.recv(1024).decode("utf-8").strip()
                print(f"Pairing request from {addr[0]}: {data}")
                parts = data.split(":")
                if len(parts) >= 3 and parts[0] == "PAIR" and parts[1] == PIN:
                    print("PIN accepted. Sending SUCCESS.")
                    tls.sendall(b"SUCCESS\n")
                else:
                    print("PIN rejected.")
                    tls.sendall(b"INVALID_PIN\n")
        except Exception as e:
            print(f"Pairing error from {addr[0]}: {e}")


def main():
    cert_manager = _get_cert_manager()
    if not cert_manager.cert_file.exists():
        print("Failed to initialize TLS certificates.")
        sys.exit(1)

    threading.Thread(target=pairing_server, args=(cert_manager,), daemon=True).start()

    ip = local_ip()
    device_id = f"sim_{uuid.uuid4().hex[:10]}"
    zc = Zeroconf()
    info = ServiceInfo(
        "_linktomac._tcp.local.",
        f"{DEVICE_NAME}._linktomac._tcp.local.",
        addresses=[socket.inet_aton(ip)],
        port=PAIRING_PORT_TLS,
        properties={"device_id": device_id, "tls": "true"},
        server=f"{DEVICE_NAME.replace(' ', '-')}.local.",
    )
    zc.register_service(info, ttl=60)
    print(f"Advertising over mDNS as '{DEVICE_NAME}' ({device_id}) at {ip}:{PAIRING_PORT_TLS}")
    print("Press Ctrl+C to stop.")

    try:
        while True:
            import time
            time.sleep(1)
    except KeyboardInterrupt:
        pass
    finally:
        zc.unregister_service(info)
        zc.close()
        print("Simulated Android app shut down.")


if __name__ == "__main__":
    main()