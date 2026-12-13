"""Serve fresh AIR1 UART samples to AirDesk on loopback. Requires pyserial."""
import argparse
import re
import socket
import time

import serial


FRAME = re.compile(
    rb"AIR1,[0-9A-F]{8},[0-9]{1,10},(?:-|2005|2105),"
    rb"(?:-|-?[0-9]{1,4})(?:,(?:-|[0-9]{1,5})){5}"
)


def serve(port, duration):
    uart = serial.Serial(None, 115200, timeout=0.1)
    uart.dtr = uart.rts = False
    uart.port = port
    latest = None
    received = 0.0
    partial = bytearray()
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as udp, uart:
        udp.bind(("127.0.0.1", 48815))
        udp.setblocking(False)
        print(f"{port} -> AirDesk 127.0.0.1:48815. Ctrl+C to stop.", flush=True)
        start = time.monotonic()
        while not duration or time.monotonic() - start < duration:
            partial.extend(uart.read_until(b"\n", 256))
            now = time.monotonic()
            if partial.endswith(b"\n"):
                line = bytes(partial).rstrip(b"\r\n")
                partial.clear()
                if FRAME.fullmatch(line):
                    latest, received = line, now
                    print("AIR1", line.split(b",", 2)[2].decode("ascii"), flush=True)
                elif line.startswith((b"rst:", b"Air ", b"ets Jun")):
                    latest = None
                elif line.startswith(b"OLED "):
                    print(line.decode("ascii", "replace"), flush=True)
            elif len(partial) > 256:
                partial.clear()
            try:
                query, client = udp.recvfrom(1024)
            except (BlockingIOError, ConnectionResetError):
                continue
            if (client[0] == "127.0.0.1" and query == b"AIR1?"
                    and latest is not None and now - received < 7):
                udp.sendto(latest, client)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("port", help="COM4 or /dev/cu.…")
    parser.add_argument("--seconds", type=int, default=0, help="0 runs until Ctrl+C")
    args = parser.parse_args()
    try:
        serve(args.port, args.seconds)
    except KeyboardInterrupt:
        pass
    except OSError as exc:
        parser.exit(1, f"{exc}\n")
