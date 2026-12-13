import Foundation

/// Writes feeds out as an OPML 2.0 subscription list that `OPMLParser` can read back.
public nonisolated enum OPMLWriter {
    public static func write(_ feeds: [ImportedFeed]) -> Data {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        xml += "<opml version=\"2.0\">\n"
        xml += "  <head>\n    <title>Jimmy Subscriptions</title>\n  </head>\n"
        xml += "  <body>\n"
        for feed in feeds {
            let title = escape(feed.title ?? feed.feedURL.absoluteString)
            let url = escape(feed.feedURL.absoluteString)
            xml += "    <outline type=\"rss\" text=\"\(title)\" xmlUrl=\"\(url)\" />\n"
        }
        xml += "  </body>\n"
        xml += "</opml>\n"
        return Data(xml.utf8)
    }

    private static func escape(_ value: String) -> String {
        var escaped = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\"": escaped += "&quot;"
            case "'": escaped += "&apos;"
            // A literal tab or line break in an attribute reads back as a space; a reference keeps it.
            case "\t", "\n", "\r": escaped += "&#\(scalar.value);"
            // XML 1.0 cannot hold the other control characters or U+FFFE/U+FFFF at all.
            case "\u{0}"..."\u{1F}", "\u{FFFE}", "\u{FFFF}": continue
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }
}
