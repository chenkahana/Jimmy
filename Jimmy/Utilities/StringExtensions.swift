import Foundation

nonisolated extension String {
    /// Removes HTML tags and entities from episode descriptions
    var cleanedEpisodeDescription: String {
        return self.cleanedDescription
    }
    
    /// Cleans episode and podcast titles by removing duplicates and handling Hebrew text properly
    var cleanedTitle: String {
        // First decode HTML entities properly
        let decodedTitle = self.cleanedDescription // Reuse existing HTML entity decoding
        let cleanedTitle = decodedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        
        // If the cleaned title is empty, return the original title
        guard !cleanedTitle.isEmpty else {
            return self
        }
        
        // Check if the title contains Hebrew characters
        let containsHebrew = cleanedTitle.unicodeScalars.contains { scalar in
            return (0x0590...0x05FF).contains(scalar.value) // Hebrew Unicode block
        }
        
        // If it contains Hebrew, be much more conservative about duplicate removal
        if containsHebrew {
            // For Hebrew text, only remove duplicates if it's an obvious exact repetition
            // Split by common separators that might indicate duplication
            let separators = [" - ", " | ", " – ", " — "]
            for separator in separators {
                let parts = cleanedTitle.components(separatedBy: separator)
                if parts.count == 2 && parts[0].trimmingCharacters(in: .whitespaces) == parts[1].trimmingCharacters(in: .whitespaces) {
                    return parts[0].trimmingCharacters(in: .whitespaces)
                }
            }
            
            // No obvious duplication found, return as-is
            return cleanedTitle
        }
        
        // For non-Hebrew text, use the original logic
        let words = cleanedTitle.components(separatedBy: " ")
        
        // Only check for duplicates if there are at least 4 words and even count
        if words.count >= 4 && words.count % 2 == 0 {
            let halfCount = words.count / 2
            let firstHalf = Array(words[0..<halfCount]).joined(separator: " ")
            let secondHalf = Array(words[halfCount..<words.count]).joined(separator: " ")
            
            // Only remove duplicates if the halves are exactly identical
            // and the first half is at least 3 characters long
            if firstHalf == secondHalf && !firstHalf.isEmpty && firstHalf.count >= 3 {
                return firstHalf
            }
        }
        
        return cleanedTitle
    }
    
    /// Removes HTML tags and entities from any description (episodes, podcasts, etc.)
    var cleanedDescription: String {
        var cleaned = self
        
        // Remove HTML tags using regex
        cleaned = cleaned.replacingOccurrences(
            of: "<[^>]+>",
            with: "",
            options: .regularExpression,
            range: nil
        )
        
        // Decode common HTML entities
        for (entity, replacement) in Self.htmlEntities {
            cleaned = cleaned.replacingOccurrences(of: entity, with: replacement)
        }
        
        // Handle numeric HTML entities (&#123;)
        let numericEntityPattern = "&#(\\d+);"
        if let regex = try? NSRegularExpression(pattern: numericEntityPattern, options: []) {
            var result = cleaned
            let matches = regex.matches(in: cleaned, options: [], range: NSRange(location: 0, length: cleaned.count))
            
            // Process matches in reverse order to avoid index shifting
            for match in matches.reversed() {
                guard let numberRange = Range(match.range(at: 1), in: cleaned),
                      let number = Int(String(cleaned[numberRange])),
                      let scalar = UnicodeScalar(number),
                      let fullRange = Range(match.range, in: cleaned) else {
                    continue
                }
                result.replaceSubrange(fullRange, with: String(scalar))
                cleaned = result
            }
        }
        
        // Handle hex HTML entities (&#x123;)
        let hexEntityPattern = "&#x([0-9a-fA-F]+);"
        if let regex = try? NSRegularExpression(pattern: hexEntityPattern, options: []) {
            var result = cleaned
            let matches = regex.matches(in: cleaned, options: [], range: NSRange(location: 0, length: cleaned.count))
            
            // Process matches in reverse order to avoid index shifting
            for match in matches.reversed() {
                guard let numberRange = Range(match.range(at: 1), in: cleaned),
                      let number = Int(String(cleaned[numberRange]), radix: 16),
                      let scalar = UnicodeScalar(number),
                      let fullRange = Range(match.range, in: cleaned) else {
                    continue
                }
                result.replaceSubrange(fullRange, with: String(scalar))
                cleaned = result
            }
        }
        
        // Remove extra whitespace and line breaks
        cleaned = cleaned.replacingOccurrences(
            of: "\\s+",
            with: " ",
            options: .regularExpression,
            range: nil
        )
        
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Named and numeric entities that feeds commonly use, keyed by the full entity text.
    private static let htmlEntities: [String: String] = [
        "&amp;": "&",
        "&lt;": "<",
        "&gt;": ">",
        "&quot;": "\"",
        "&apos;": "'",
        "&nbsp;": " ",
        "&#39;": "'",
        "&#x27;": "'",
        "&rsquo;": "'",
        "&lsquo;": "'",
        "&rdquo;": "\u{201D}",
        "&ldquo;": "\u{201C}",
        "&mdash;": "—",
        "&ndash;": "–",
        "&hellip;": "…",
        "&bull;": "•",
        "&copy;": "©",
        "&reg;": "®",
        "&trade;": "™",
        "&#8211;": "–",
        "&#8212;": "—",
        "&#8216;": "'",
        "&#8217;": "'",
        "&#8220;": "\u{201C}",
        "&#8221;": "\u{201D}",
        "&#8230;": "…"
    ]

    /// How many characters of a description `plainTextSnippet` reads at most, tags and tag
    /// lookahead included, so a long markup-only description costs no more than a short one.
    static let snippetScanLimit = 16_384

    /// A short plain-text line from HTML or plain show notes, for a list row: block boundaries
    /// become spaces, tags are dropped, entities are decoded once (so "&amp;lt;" stays "&lt;"),
    /// and whitespace collapses. Nil when nothing readable is left. Capped, since a row shows at
    /// most a few lines and the full text stays on the episode page.
    ///
    /// Feed text is untrusted, so this is one bounded scan rather than regular expressions: every
    /// character read, including a tag's lookahead, counts against `snippetScanLimit`. A "<" that
    /// meets another "<" before its ">" is plain text. A tag still open when the budget runs out
    /// ends the scan, so its attributes never show up as text.
    var plainTextSnippet: String? {
        let scalars = unicodeScalars
        var budget = Self.snippetScanLimit
        var text = String.UnicodeScalarView()
        var length = 0
        var pendingSpace = false
        var index = scalars.startIndex
        scan: while index < scalars.endIndex, length < 1_200, budget > 0 {
            let scalar = scalars[index]
            if scalar == "<" {
                switch Self.snippetTag(in: scalars, at: index, budget: &budget) {
                case .tag(let end, let isBlock):
                    if isBlock { pendingSpace = true }
                    index = end
                    continue scan
                case .unfinished:
                    break scan
                case .text:
                    guard budget > 0 else { break scan }
                }
            }
            budget -= 1
            if scalar.properties.isWhitespace {
                pendingSpace = true
            } else {
                if pendingSpace, length > 0 {
                    text.append(" ")
                    length += 1
                }
                pendingSpace = false
                text.append(scalar)
                length += 1
            }
            index = scalars.index(after: index)
        }
        let decoded = String(text).decodingHTMLEntitiesOnce
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !decoded.isEmpty else { return nil }
        return decoded.count > 300 ? String(decoded.prefix(300)) : decoded
    }

    private static let blockTags: Set<String> = [
        "br", "hr", "p", "div", "li", "ul", "ol", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote",
        "tr", "td", "th", "table", "section", "article", "header", "footer", "pre"
    ]

    private enum SnippetTag {
        /// A complete tag: where it ends and whether it breaks a block.
        case tag(end: String.UnicodeScalarView.Index, isBlock: Bool)
        /// Not a tag ("<" then a space, or another "<" before ">"): the "<" is text.
        case text
        /// Looks like a tag but has no ">" within the budget (or before the end).
        case unfinished
    }

    /// Reads the tag starting at `start` ("<" then a letter, "/" or "!"), charging every character
    /// it reads to `budget`.
    private static func snippetTag(
        in scalars: String.UnicodeScalarView, at start: String.UnicodeScalarView.Index, budget: inout Int
    ) -> SnippetTag {
        var index = scalars.index(after: start)
        guard index < scalars.endIndex else { return .text }
        let first = scalars[index]
        guard first == "/" || first == "!" || first.properties.isAlphabetic else { return .text }
        var name = ""
        var readingName = true
        while index < scalars.endIndex {
            guard budget > 0 else { return .unfinished }
            budget -= 1
            let scalar = scalars[index]
            if scalar == ">" {
                return .tag(end: scalars.index(after: index), isBlock: blockTags.contains(name.lowercased()))
            }
            if scalar == "<" { return .text }
            if readingName {
                if scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) {
                    name.unicodeScalars.append(scalar)
                } else if !(scalar == "/" && name.isEmpty) {
                    readingName = false
                }
            }
            index = scalars.index(after: index)
        }
        return .unfinished
    }

    /// Decodes each entity in one pass; unknown entities are left as written.
    var decodingHTMLEntitiesOnce: String {
        guard contains("&") else { return self }
        return replacing(/&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z][a-zA-Z0-9]{1,31});/) { match in
            let name = match.output.1
            let scalarValue: UInt32? = if name.hasPrefix("#x") || name.hasPrefix("#X") {
                UInt32(name.dropFirst(2), radix: 16)
            } else if name.hasPrefix("#") {
                UInt32(name.dropFirst())
            } else {
                nil
            }
            if let scalarValue {
                // A control character (e.g. "&#0;") would be invisible or break layout; a space collapses away.
                guard let scalar = Unicode.Scalar(scalarValue) else { return String(match.output.0) }
                return scalar.properties.generalCategory == .control ? " " : String(Character(scalar))
            }
            return Self.htmlEntities[String(match.output.0)] ?? String(match.output.0)
        }
    }

    /// Parses a date from a string using a list of common RSS date formats.
    static func date(fromRFC822 string: String) -> Date? {
        let formats = [
            "E, d MMM yyyy HH:mm:ss Z",
            "E, d MMM yyyy HH:mm:ss zzz",
            "E, d MMM yyyy HH:mm:ss z",
            "yyyy-MM-dd'T'HH:mm:ssZ",
            "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: string) {
                return date
            }
        }
        return nil
    }
} 