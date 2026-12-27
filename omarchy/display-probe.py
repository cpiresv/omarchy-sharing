import json
import os
import socket
import subprocess
from pathlib import Path

LOCAL = (os.environ["OMARCHY_ADDRESS"], 44771)
MAC_ADDRESS = os.environ["MAC_ADDRESS"]
WIRE_STATES = {b"display-v1 active": "active", b"display-v1 idle": "idle"}


def display_ready():
    if not Path(os.environ["XDG_RUNTIME_DIR"], "lan-mouse-socket.sock").is_socket():
        return False
    result = subprocess.run(
        ["/usr/bin/hyprctl", "-j", "monitors"],
        capture_output=True, text=True, timeout=1, check=True,
    )
    return any(
        monitor["name"] != "FALLBACK" and monitor["dpmsStatus"]
        for monitor in json.loads(result.stdout)
    )


with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as listener:
    listener.bind(LOCAL)
    while True:
        message, peer = listener.recvfrom(64)
        if peer[0] != MAC_ADDRESS:
            continue
        try:
            if message == b"display-v1 probe":
                state = "ready" if display_ready() else "unavailable"
            elif message in WIRE_STATES:
                result = subprocess.run(
                    ["/usr/bin/omarchy-shell", "local.display-sleep", "exchange", WIRE_STATES[message]],
                    capture_output=True, text=True, timeout=3, check=True,
                )
                state = result.stdout.strip()
                if state not in ("active", "idle"):
                    continue
            else:
                continue
            listener.sendto(f"display-v1 {state}".encode(), peer)
        except (subprocess.SubprocessError, OSError, ValueError, KeyError):
            continue
