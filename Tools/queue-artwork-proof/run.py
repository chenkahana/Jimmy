#!/usr/bin/env python3
"""Mac host check. Uses only synthetic loopback HTTP and a private scratch URLCache."""
import http.server
from email.utils import formatdate
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import threading
import time
import zlib

HERE = Path(__file__).resolve().parent
SRC = HERE.parents[1] / "Jimmy/Utilities/BulletproofImageCache.swift"
ROW = HERE.parents[1] / "Jimmy/Views/Components/EpisodeArtwork.swift"


def png(width, height, rgb):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return (b"\x89PNG\r\n\x1a\n" +
            chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)) +
            chunk(b"IDAT", zlib.compress((b"\0" + bytes(rgb) * width) * height)) + chunk(b"IEND", b""))


TEAL = png(41, 23, (23, 151, 146))
ORANGE = png(17, 37, (243, 108, 17))


class Fixture(http.server.BaseHTTPRequestHandler):
    hits = []
    redirect_target = "/redirect-before-target"

    def log_message(self, *_):
        pass

    def do_GET(self):
        self.hits.append(self.path)
        code, body, cc = 200, TEAL, "public, max-age=600"
        date = time.time()
        headers = []
        good = ("/fallback?cover=teal", "/redirect-before-target", "/redirect-after-target",
                "/other?cover=orange", "/normal", "/no-store", "/old-date",
                "/aged", "/ambiguous-age", "/ambiguous-expiry", "/variant", "/fresh-aged",
                "/future-date", "/missing-date", "/ambiguous-date", "/malformed-expires")
        if self.path in ("/fallback?cover=short", "/fallback?cover=no-store"):
            self.send_response(302)
            self.send_header("Location", self.redirect_target)
            self.send_header("Cache-Control", "max-age=1" if self.path.endswith("=short") else "no-store")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if self.path in ("/other?cover=orange", "/no-store", "/redirect-after-target"):
            body = ORANGE
        if self.path == "/no-store":
            cc = "no-store"
        elif self.path == "/old-date":
            date -= 900  # No Age header: the origin Date alone makes this stale.
        elif self.path == "/aged":
            headers.append(("Age", "601"))
        elif self.path == "/ambiguous-age":
            headers.extend([("Age", "3"), ("Age", "4")])
        elif self.path == "/ambiguous-expiry":
            cc = "max-age=600, max-age=1200"
        elif self.path == "/variant":
            headers.append(("Vary", "Accept-Language"))
            if self.headers.get("Accept-Language") == "fr":
                body = ORANGE
        elif self.path == "/fresh-aged":
            headers.append(("Age", "100"))
        elif self.path == "/malformed-expires":
            cc = "public"
            headers.append(("Expires", "not a date"))
        elif self.path == "/future-date":
            date += 900
        elif self.path == "/ambiguous-date":
            headers.append(("Date", formatdate(date - 5, usegmt=True)))
        if self.path == "/partial":
            code = 206
        elif self.path == "/broken":
            body = TEAL[:len(TEAL)//2]
        elif self.path not in good:
            code = 404
        self.send_response_only(code)
        if self.path != "/missing-date":
            self.send_header("Date", formatdate(date, usegmt=True))
        for key, value in headers:
            self.send_header(key, value)
        self.send_header("Content-Type", "image/png")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", cc)
        if code == 206:
            self.send_header("Content-Range", f"bytes 0-{len(body)-1}/{len(body)*2}")
        self.end_headers()
        self.wfile.write(body)


def main():
    production = SRC.read_text()
    start = production.index("final class BulletproofImageCache:")
    stop = production.index("// MARK: - SwiftUI Integration")
    with tempfile.TemporaryDirectory(prefix="jimmy-artwork-proof-") as tmp:
        scratch = Path(tmp)
        host = scratch / "Proof.swift"
        row = ROW.read_text().split("@MainActor\n@Observable\nfinal class EpisodeArtworkLoader", 1)
        assert len(row) == 2, "unexpected production loader boundary"
        host.write_text((HERE / "Host.swift").read_text() + "\n" + production[start:stop]
                        + "@MainActor\n@Observable\nfinal class EpisodeArtworkLoader" + row[1])
        exe = scratch / "proof"
        cache = scratch / "isolated-disk"
        cache.mkdir(mode=0o700)
        subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "6", "-default-isolation", "MainActor",
                        "-module-cache-path", str(scratch / "modules"), str(host), "-o", str(exe)], check=True)
        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
            server.timeout = .25
            port = str(server.server_port)
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                subprocess.run([str(exe), "write", str(cache), port], check=True)
                assert sorted(Fixture.hits) == sorted(["/fallback?cover=teal", "/other?cover=orange"]), Fixture.hits
                subprocess.run([str(exe), "normal", str(cache), port], check=True)
                aliases = ["/fallback?cover=short", "/fallback?cover=no-store"]
                for phase, target in (("redirect-before", "/redirect-before-target"),
                                      ("redirect-after", "/redirect-after-target")):
                    Fixture.redirect_target = target
                    checkpoint = len(Fixture.hits)
                    subprocess.run([str(exe), phase, str(cache), port], check=True)
                    assert Fixture.hits[checkpoint:] == [aliases[0], target, aliases[1], target], Fixture.hits[checkpoint:]
                    if phase == "redirect-before":
                        time.sleep(1.1)  # The short hop is expired before the same key is requested again.
            finally:
                server.shutdown()
                thread.join()
        # No listening server; the new process also blocks/counts every Foundation transport.
        subprocess.run([str(exe), "offline", str(cache), port], check=True)


if __name__ == "__main__":
    os.umask(0o077)
    try:
        main()
    except subprocess.CalledProcessError as exc:
        raise SystemExit(f"CK278 proof subprocess failed: exit {exc.returncode}") from None
