#!/usr/bin/env python3
"""Synthetic loopback artwork origin. No external URLs, account state or fixture audio from a user."""
import collections
import http.server
import io
import json
import struct
import re
import sys
import threading
import wave
import zlib

PORT = 17328
state_lock = threading.Lock()
hits = collections.Counter()
recovered = False
nonce = None
colors = {
    '/stable-orange.png': (255, 72, 6),
    '/other-green.png': (20, 231, 64),
    '/unstable-episode.png': (35, 231, 220),
    '/unstable-owner.png': (247, 222, 29),
    '/retained-pink.png': (255, 35, 189),
}

def chunk(kind, data):
    return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))

def png(rgb):
    line = b'\0' + bytes(rgb) * 72
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB',72,72,8,2,0,0,0))
            + chunk(b'IDAT', zlib.compress(line * 72)) + chunk(b'IEND', b''))

buf = io.BytesIO()
with wave.open(buf, 'wb') as f:
    f.setnchannels(1)
    f.setsampwidth(2)
    f.setframerate(8000)
    f.writeframes(b'\0\0' * 8000 * 4)
audio = buf.getvalue()

class Origin(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, status, data, mime):
        self.send_response(status)
        self.send_header('Content-Type', mime)
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        global recovered
        if self.route() != '/recover':
            self.reply(404, b'unknown', 'text/plain')
            return
        with state_lock:
            recovered = True
        self.reply(200, b'ok', 'text/plain')

    def route(self):
        prefix = f'/{nonce}'
        return self.path[len(prefix):] if self.path.startswith(prefix + '/') else None

    def do_GET(self):
        path = self.route()
        if path is None:
            self.reply(404, b'not fixture', 'text/plain')
            return
        with state_lock:
            if path == '/stats':
                payload = json.dumps({'episodeAttempts': hits['/unstable-episode.png'],
                                      'ownerAttempts': hits['/unstable-owner.png'],
                                      'recovered': recovered}).encode()
            else:
                hits[path] += 1
                payload = None
            online = recovered
        if payload is not None:
            self.reply(200, payload, 'application/json')
        elif path == '/sample.wav':
            self.reply(200, audio, 'audio/wav')
        elif path in {'/unstable-episode.png','/unstable-owner.png'} and not online:
            self.reply(503, b'temporary fixture outage', 'text/plain')
        elif path in colors:
            self.reply(200, png(colors[path]), 'image/png')
        else:
            self.reply(404, b'no fixture artwork', 'text/plain')

if __name__ == '__main__':
    if len(sys.argv)!=2 or not re.fullmatch(r'[a-f0-9]{32}',sys.argv[1]): raise SystemExit(2)
    nonce=sys.argv[1]
    http.server.ThreadingHTTPServer(('127.0.0.1', PORT), Origin).serve_forever()
