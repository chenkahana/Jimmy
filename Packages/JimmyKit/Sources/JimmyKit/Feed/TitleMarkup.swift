import Foundation

/// Repairs plain-text titles that contain something like a tag: `<title>Tom &amp; Jerry <Show></title>`.
nonisolated enum TitleMarkup {
    /// `data` with the `<`s of such titles written as `&lt;`, or nil if there are none. Only titles with
    /// tags that are never closed are changed. No valid title is like that, so an error elsewhere in the
    /// feed can't change one that was complete.
    static func escaped(in data: Data) -> Data? {
        let bytes = [UInt8](data)
        // An ASCII-based encoding is assumed below.
        if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) { return nil }
        let verbatim = [("<![CDATA[", "]]>"), ("<!--", "-->"), ("<?", "?>")].map { (start: Array($0.utf8), end: Array($1.utf8)) }

        var output = Data(capacity: bytes.count + 64)
        var copied = 0
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "<") {
                if let section = verbatim.first(where: { bytes[index...].starts(with: $0.start) }) {
                    index += section.start.count
                    while index < bytes.count, !bytes[index...].starts(with: section.end) { index += 1 }
                    continue
                }
                for stray in strayTags(ofTitleAt: index, in: bytes) {
                    output.append(contentsOf: bytes[copied..<stray])
                    output.append(contentsOf: "&lt;".utf8)
                    copied = stray + 1
                }
            }
            index += 1
        }
        guard copied > 0 else { return nil }
        output.append(contentsOf: bytes[copied...])
        return output
    }

    /// Where each `<` is in the title starting at `index`. Empty if no title starts there, it is never
    /// closed, or it holds anything that could be real markup.
    private static func strayTags(ofTitleAt index: Int, in bytes: [UInt8]) -> [Int] {
        let rest = bytes[(index + 1)...]
        guard let name = ["title", "itunes:title"].first(where: { rest.starts(with: $0.utf8) }),
              let next = rest.dropFirst(name.utf8.count).first, " >\t\r\n".utf8.contains(next),
              let open = rest.firstIndex(where: { "<>".utf8.contains($0) }), bytes[open] == UInt8(ascii: ">"),
              bytes[open - 1] != UInt8(ascii: "/") else { return [] }
        let end = Array("</\(name)>".utf8)
        var tags: [Int] = []
        for position in (open + 1)..<bytes.count where bytes[position] == UInt8(ascii: "<") {
            if bytes[position...].starts(with: end) { return tags }
            if couldBeMarkup(bytes[(position + 1)...]) { return [] }
            tags.append(position)
        }
        return []
    }

    /// Whether what follows a `<` is an end tag, comment, CDATA, empty element, a tag with attributes, or
    /// a feed's own element, which a title that is missing its end tag would run into.
    private static func couldBeMarkup(_ rest: ArraySlice<UInt8>) -> Bool {
        if let first = rest.first, "/!?".utf8.contains(first) { return true }
        let tag = String(decoding: rest.prefix { $0 != UInt8(ascii: ">") && $0 != UInt8(ascii: "<") }, as: UTF8.self)
        let name = tag.prefix { !$0.isWhitespace }.lowercased()
        return tag.hasSuffix("/") || tag.contains("=") || name.contains(":") || feedElements.contains(name)
    }

    private static let feedElements: Set<String> = [
        "author", "category", "channel", "content", "description", "enclosure", "entry", "feed", "guid", "id", "image",
        "item", "link", "name", "published", "pubdate", "source", "subtitle", "summary", "title", "updated",
    ]
}
