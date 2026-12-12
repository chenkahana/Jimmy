#!/usr/bin/env python3
"""Deterministic RSS and generated tone from 127.0.0.1 only, with byte Range and logs."""
import argparse
from array import array
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from io import BytesIO
import json
from math import pi, sin
from pathlib import Path
import re
import sys
import wave

a = argparse.ArgumentParser()
a.add_argument("--port-file", required=True, type=Path)
args = a.parse_args()

def tone(seconds=90, hz=440):
    rate = 8_000
    period = rate
    seq = array("h", (int(7_000 * sin(2*pi*hz*i/rate)) for i in range(period))) * seconds
    if sys.byteorder != "little":
        seq.byteswap()
    with BytesIO() as buf:
        with wave.open(buf, "wb") as recording:
            recording.setparams((1, 2, rate, 0, "NONE", "not compressed"))
            recording.writeframes(seq.tobytes())
        return buf.getvalue()

SAME = tone()
A2 = tone(hz=554)

class Server(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def handle_body(self, with_body):
        port = self.server.server_port
        path = self.path.partition("?")[0]
        typ = "audio/wav"
        if path == "/unfollowed.xml":
            typ = "application/rss+xml; charset=utf-8"
            content = f'''<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
<channel><title>Unfollowed C</title><description>CK248 synthetic proof fixture</description>
<link>http://127.0.0.1:{port}/</link>
<item><title>CK248 C1</title><guid isPermaLink="false">ck248-c1</guid>
<pubDate>Fri, 01 Jan 2021 12:00:00 GMT</pubDate><itunes:duration>90</itunes:duration>
<enclosure url="http://127.0.0.1:{port}/same.wav" length="{len(SAME)}" type="audio/wav"/>
</item></channel></rss>'''.encode()
        elif path == "/same.wav":
            content = SAME
        elif path == "/a2.wav":
            content = A2
        else:
            typ, content = "text/plain", b"Unexpected request"
        start, end = 0, len(content)-1
        status = 200 if path in {"/unfollowed.xml", "/same.wav", "/a2.wav"} else 404
        requested = self.headers.get("Range", "")
        if status == 200 and typ == "audio/wav" and requested:
            m = re.fullmatch(r"bytes=(\d*)-(\d*)", requested)
            if not m or (not m[1] and not m[2]) or (m[1] and int(m[1]) >= len(content)):
                status = 416
            elif m[1]:
                start = int(m[1])
                if m[2]:
                    end = min(end, int(m[2]))
                status = 206 if start <= end else 416
            else:
                start = max(0, len(content) - int(m[2]))
                status = 206 if start <= end else 416

        body = content[start:end+1] if status != 416 else b""
        print(json.dumps({"at": datetime.now(timezone.utc).isoformat(), "method": self.command, "path": path,
                          "status": status, "range": requested}), flush=True)
        self.send_response(status)
        self.send_header("Content-Type", typ)
        self.send_header("Content-Length", str(len(body)))
        if path == "/unfollowed.xml":
            self.send_header("Cache-Control", "no-store")
        if typ == "audio/wav":
            self.send_header("Accept-Ranges", "bytes")
        if status == 206:
            self.send_header("Content-Range", f"bytes {start}-{end}/{len(content)}")
        elif status == 416:
            self.send_header("Content-Range", f"bytes */{len(content)}")
        self.end_headers()
        if with_body:
            try:
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def do_GET(self):
        self.handle_body(True)

    def do_HEAD(self):
        self.handle_body(False)

    def log_message(self, *args):
        pass

with ThreadingHTTPServer(("127.0.0.1", 0), Server) as server:
    args.port_file.write_text(str(server.server_port))
    server.serve_forever()
