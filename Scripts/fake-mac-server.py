#!/usr/bin/env python3
"""A tiny RFB server that announces itself like macOS Screen Sharing ("RFB 003.889")
but needs no login, and prints every key and click it receives.

Use it to check the Mac-specific parts of the app without a real Mac login:
    python3 Scripts/fake-mac-server.py [port]
"""
import socket
import struct
import sys

WIDTH, HEIGHT = 1280, 800
NAMES = {
    0xFFE1: "Shift_L", 0xFFE3: "Control_L", 0xFFE7: "Meta_L (Option on macOS)",
    0xFFE9: "Alt_L", 0xFFEB: "Super_L (Command on macOS)", 0xFF09: "Tab",
    0xFF1B: "Escape", 0xFF0D: "Return", 0xFF08: "BackSpace", 0xFF52: "Up",
}


def gradient_frame():
    rows = []
    for y in range(HEIGHT):
        row = bytearray()
        for x in range(WIDTH):
            r = 40 + x * 120 // WIDTH
            g = 70 + y * 90 // HEIGHT
            b = 200 - y * 60 // HEIGHT
            row += bytes((b, g, r, 0))
        rows.append(bytes(row))
    return b"".join(rows)


def read_exactly(conn, count):
    data = b""
    while len(data) < count:
        chunk = conn.recv(count - len(data))
        if not chunk:
            raise ConnectionError("client closed the connection")
        data += chunk
    return data


def serve(conn, frame):
    conn.sendall(b"RFB 003.889\n")
    print("client version:", read_exactly(conn, 12))
    conn.sendall(bytes([1, 1]))
    print("security type chosen:", read_exactly(conn, 1)[0])
    conn.sendall(struct.pack(">I", 0))
    print("shared flag:", read_exactly(conn, 1)[0])
    name = b"Mac Studio (fake)"
    pixel_format = struct.pack(">BBBBHHHBBB3x", 32, 24, 0, 1, 255, 255, 255, 16, 8, 0)
    conn.sendall(struct.pack(">HH", WIDTH, HEIGHT) + pixel_format + struct.pack(">I", len(name)) + name)

    while True:
        kind = read_exactly(conn, 1)[0]
        if kind == 0:
            read_exactly(conn, 19)
        elif kind == 2:
            _, count = struct.unpack(">BH", read_exactly(conn, 3))
            encodings = struct.unpack(f">{count}i", read_exactly(conn, count * 4))
            print("encodings:", encodings)
        elif kind == 3:
            incremental, x, y, w, h = struct.unpack(">BHHHH", read_exactly(conn, 9))
            if not incremental:
                header = struct.pack(">BxH", 0, 1) + struct.pack(">HHHHi", 0, 0, WIDTH, HEIGHT, 0)
                conn.sendall(header + frame)
        elif kind == 4:
            down, keysym = struct.unpack(">B2xI", read_exactly(conn, 7))
            label = NAMES.get(keysym, chr(keysym) if 0x20 <= keysym < 0x7F else hex(keysym))
            print(f"key {'down' if down else 'up  '} {label}", flush=True)
        elif kind == 5:
            buttons, x, y = struct.unpack(">BHH", read_exactly(conn, 5))
            if buttons:
                print(f"pointer buttons={buttons:07b} at {x},{y}", flush=True)
        elif kind == 6:
            (length,) = struct.unpack(">3xI", read_exactly(conn, 7))
            print("cut text:", read_exactly(conn, length).decode("latin-1"))
        else:
            raise ValueError(f"unknown message {kind}")


def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 5910
    frame = gradient_frame()
    with socket.create_server(("127.0.0.1", port)) as server:
        print(f"listening on 127.0.0.1:{port}", flush=True)
        while True:
            conn, _ = server.accept()
            with conn:
                try:
                    serve(conn, frame)
                except ConnectionError as error:
                    print(error, flush=True)


if __name__ == "__main__":
    main()
