import Foundation

/// Repairs the most common mistake in hand-made feeds: a bare `&` in a title or address.
nonisolated enum StrayAmpersands {
    /// `data` with every `&` that doesn't start a reference written as `&amp;`, or nil if there is none.
    /// CDATA, comments and declarations, where a bare `&` is allowed, are copied as they are.
    static func escaped(in data: Data) -> Data? {
        let bytes = [UInt8](data)
        // An ASCII-based encoding is assumed below.
        if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) { return nil }
        let declaresEntities = data.range(of: Data("<!ENTITY".utf8)) != nil
        let verbatim: [(start: [UInt8], end: [UInt8])] = [
            (Array("<![CDATA[".utf8), Array("]]>".utf8)), (Array("<!--".utf8), Array("-->".utf8)),
            (Array("<?".utf8), Array("?>".utf8))
        ]

        var output = Data(capacity: bytes.count + 64)
        var copied = 0
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "<"),
               let section = verbatim.first(where: { bytes[index...].starts(with: $0.start) }) {
                index += section.start.count
                while index < bytes.count, !bytes[index...].starts(with: section.end) { index += 1 }
            } else if bytes[index] == UInt8(ascii: "&"), !startsReference(bytes, at: index, allowNamed: declaresEntities) {
                output.append(contentsOf: bytes[copied...index])
                output.append(contentsOf: "amp;".utf8)
                index += 1
                copied = index
            } else {
                index += 1
            }
        }
        guard copied > 0 else { return nil }
        output.append(contentsOf: bytes[copied...])
        return output
    }

    private static func startsReference(_ bytes: [UInt8], at index: Int, allowNamed: Bool) -> Bool {
        guard let end = bytes[index...].prefix(34).firstIndex(of: UInt8(ascii: ";")) else { return false }
        let name = String(decoding: bytes[(index + 1)..<end], as: UTF8.self)
        if ["amp", "lt", "gt", "quot", "apos"].contains(name) { return true }
        if name.hasPrefix("#x") { return UInt32(name.dropFirst(2), radix: 16) != nil }
        if name.hasPrefix("#") { return UInt32(name.dropFirst()) != nil }
        return allowNamed && !name.isEmpty && name.allSatisfy { $0.isLetter || $0.isNumber || "._-:".contains($0) }
    }
}
