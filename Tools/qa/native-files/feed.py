from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from email.utils import formatdate
from xml.sax.saxutils import escape

titles = {"/opml.xml": "QA OPML Orchard", "/takeout.xml": "QA Takeout Orchard", "/apple-history.xml": "QA Apple History Orchard", "/apple-style-orchard.xml": "QA Apple-Style Orchard & News", "/apple-style-cedar.xml": "QA Apple-Style Cedar"}

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        route = self.path.split("?")[0]
        title = titles.get(route)
        if route == "/health":
            body, ctype = b"ok", "text/plain"
        elif title:
            base = "http://127.0.0.1:18761"
            if route == "/apple-history.xml":
                episodes = [("QA Finished Episode","10:00:00"), ("QA Resume Episode","11:00:00"), ("QA Untouched Episode","12:00:00")]
                items = "".join(f"""<item><title>{episode}</title><guid>{base}{route}/{index}</guid>
<pubDate>Sat, 05 Dec 2026 {time} GMT</pubDate><description>Synthetic episode</description><itunes:duration>180</itunes:duration>
<enclosure url="{base}/history-{index}.mp3" length="2880000" type="audio/mpeg"/></item>""" for index, (episode,time) in enumerate(episodes))
            elif route.startswith("/apple-style-"):
                key = route.removeprefix("/apple-style-").removesuffix(".xml")
                episode = f"QA {key.title()} OPML Episode"
                items = f"""<item><title>{episode}</title><description>Synthetic {key} episode</description><guid>{base}{route}/one</guid>
<pubDate>{formatdate(usegmt=True)}</pubDate><enclosure url="{base}/apple-style-{key}.mp3" length="42" type="audio/mpeg"/></item>"""
            else:
                items = f"""<item><title>Fixture Episode</title><description>One episode</description><guid>{base}{route}/one</guid>
<pubDate>{formatdate(usegmt=True)}</pubDate><enclosure url="{base}/fixture.mp3" length="42" type="audio/mpeg"/></item>"""
            body = f"""<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
<channel><title>{escape(title)}</title><link>{base}</link><description>Disposable QA import source</description>
<itunes:author>Fixture Owner</itunes:author><language>en</language>
{items}
</channel></rss>""".encode()
            ctype = "application/rss+xml"
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
        print(route, len(body), flush=True)

ThreadingHTTPServer(("127.0.0.1", 18761), Handler).serve_forever()
