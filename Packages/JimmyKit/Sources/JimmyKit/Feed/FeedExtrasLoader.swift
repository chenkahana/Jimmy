import Foundation

/// Load only the episode being opened, not every attachment in a refreshed feed.
public nonisolated struct FeedExtrasLoader: Sendable {
    public typealias Fetch = @Sendable (URL) async throws -> Data
    public enum LoadError: Error { case unavailable, oversized, malformed }

    private let fetch: Fetch
    public init(fetch: @escaping Fetch = FeedExtrasLoader.download) { self.fetch = fetch }

    @concurrent public func transcript(_ source: Transcript) async throws -> Transcript {
        var result = source
        let data = try await fetch(source.url)
        switch source.format {
        case .json:
            result.segments = try JSONDecoder().decode(JSONTranscript.self, from: data).segments
                .map { TranscriptSegment(startTime: $0.startTime, endTime: $0.endTime, text: $0.body, speaker: $0.speaker) }
                .filter(Self.validSegment)
                .sorted { $0.startTime < $1.startTime }
        case .srt, .vtt:
            result.segments = try Self.parseTimedText(data, format: source.format)
        }
        return result
    }

    @concurrent public func chapters(from url: URL) async throws -> [Chapter] {
        let data = try await fetch(url)
        let sorted = try JSONDecoder().decode(JSONChapters.self, from: data).chapters
            .filter { $0.start.isFinite && (0...Self.maxTime).contains($0.start) && !$0.title.isEmpty }
            .sorted { $0.start < $1.start }
        var starts = Set<TimeInterval>()
        return sorted.filter { starts.insert($0.start).inserted }
    }

    private struct JSONTranscript: Decodable {
        var segments: [Segment]
        struct Segment: Decodable {
            var startTime: TimeInterval
            var endTime: TimeInterval
            var body: String
            var speaker: String?
        }
    }

    private struct JSONChapters: Decodable { var chapters: [Chapter] }
    private static let maxTime: TimeInterval = 31_536_000
    private static let maxBytes = 8 * 1024 * 1024

    private static func validSegment(_ s: TranscriptSegment) -> Bool {
        s.startTime.isFinite && s.endTime.isFinite && s.startTime >= 0 && s.endTime <= maxTime &&
            s.startTime < s.endTime && !s.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func parseTimedText(_ data: Data, format: TranscriptFormat) throws -> [TranscriptSegment] {
        guard let decoded = String(data: data, encoding: .utf8) else { throw LoadError.malformed }
        let text = decoded.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if format == .vtt && lines.first?.drop(while: { $0 == "\u{FEFF}" }).hasPrefix("WEBVTT") != true {
            throw LoadError.malformed
        }
        var block: [Substring] = []
        var segments: [TranscriptSegment] = []
        func finishBlock() {
            defer { block.removeAll(keepingCapacity: true) }
            guard let first = block.first, !["NOTE", "STYLE", "REGION", "WEBVTT"].contains(first.split(separator: " ").first.map(String.init) ?? "") else { return }
            let timing = first.contains("-->") ? 0 : 1 // VTT may omit IDs; SRT usually has one.
            guard block.indices.contains(timing + 1) else { return }
            let ends = block[timing].components(separatedBy: "-->")
            guard ends.count == 2, let from = timestamp(ends[0]), let to = timestamp(ends[1]) else { return }
            var body = block.dropFirst(timing + 1).joined(separator: "\n")
            var speaker: String?
            if format == .vtt && body.hasPrefix("<v "), let endTag = body.firstIndex(of: ">") {
                speaker = String(body[body.index(body.startIndex, offsetBy: 3)..<endTag])
                body = String(body[body.index(after: endTag)...]).replacingOccurrences(of: "</v>", with: "")
            }
            let segment = TranscriptSegment(startTime: from, endTime: to, text: body, speaker: speaker)
            if validSegment(segment) { segments.append(segment) }
        }
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { finishBlock() } else { block.append(line) }
        }
        finishBlock()
        return segments.sorted { $0.startTime < $1.startTime }
    }

    private static func timestamp(_ field: String) -> Double? {
        guard let time = field.split(whereSeparator: { $0.isWhitespace }).first else { return nil }
        let parts = time.replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count),
              let minutes = Double(parts[parts.count - 2]), (0..<60).contains(minutes),
              let seconds = parts.last.flatMap({ Double($0) }), (0..<60).contains(seconds) else { return nil }
        let hours = parts.count == 3 ? Double(parts[0]) : 0
        guard let hours, hours.isFinite, hours >= 0 else { return nil }
        return hours * 3600 + minutes * 60 + seconds
    }

    @concurrent public static func download(_ url: URL) async throws -> Data {
        guard Store.feedExtrasURL(url) != nil else { throw LoadError.unavailable }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: SecureURL.upgraded(url))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let responseURL = http.url, Store.feedExtrasURL(responseURL) != nil else { throw LoadError.unavailable }
        guard response.expectedContentLength <= Int64(maxBytes) else { throw LoadError.oversized }
        var data = Data()
        if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
        for try await byte in bytes {
            guard data.count < maxBytes else { throw LoadError.oversized }
            data.append(byte)
        }
        return data
    }
}
