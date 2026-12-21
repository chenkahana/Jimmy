import time
import http.server
from pathlib import Path
import re
import ssl
import sys

root = Path(sys.argv[1])

class Media(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def do_HEAD(self):
        self.serve(False)

    def do_GET(self):
        self.serve(True)

    def serve(self, body):
        if self.path == '/health':
            self.send_response(204)
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        if self.path not in ('/first.m4a', '/second.m4a', '/third.m4a'):
            self.send_error(404)
            return
        data = (root / self.path[1:]).read_bytes()
        range_header = self.headers.get('Range', '')
        start, end = 0, len(data) - 1
        if range_header:
            match = re.fullmatch(r'bytes=(\d+)-(\d*)', range_header)
            if not match:
                self.send_error(416)
                return
            start = int(match[1]); end = min(end, int(match[2])) if match[2] else end
            if start > end:
                self.send_error(416)
                return
        self.send_response(206 if range_header else 200)
        self.send_header('Content-Type', 'audio/mp4')
        self.send_header('Accept-Ranges', 'bytes')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(end - start + 1))
        if range_header:
            self.send_header('Content-Range', f'bytes {start}-{end}/{len(data)}')
        self.end_headers()
        print(time.time(), 'MEDIA', self.command,
              self.path, self.headers.get('User-Agent'), start, end, flush=True)
        if body:
            try: self.wfile.write(data[start:end+1])
            except (BrokenPipeError, ConnectionResetError): pass

server = http.server.ThreadingHTTPServer(('127.0.0.1', 18759), Media)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.minimum_version = ssl.TLSVersion.TLSv1_2
ctx.load_cert_chain(root/'leaf.pem', root/'leaf.key')
server.socket = ctx.wrap_socket(server.socket, server_side=True)
server.serve_forever()
