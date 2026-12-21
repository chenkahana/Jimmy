from pathlib import Path
source = Path('Packages/JimmyKit/Sources/JimmyKit/Import/PodcastExportParser.swift').read_text()
old = '        dates.formatOptions = [.withInternetDateTime]\n'
new = old + '''        let iso = Date.ISO8601FormatStyle()
        func parseDate(_ text: String) -> Date? {
            // The exporter writes UTC whole seconds. Confirm an exact canonical round trip
            // before accepting the fast path. Other formats retain the original semantics.
            if text.utf8.count == 20 && text.hasSuffix("Z"),
               let parsed = try? iso.parse(text), parsed.timeIntervalSince1970 >= 0,
               iso.format(parsed) == text {
                return parsed
            }
            return dates.date(from: text)
        }
'''
assert source.count(old) == 1
source = source.replace(old, new)
assert source.count('.flatMap { dates.date(from: $0) }') == 2
source = source.replace('.flatMap { dates.date(from: $0) }', '.flatMap(parseDate)')
source = source.replace('public nonisolated enum PodcastExportParser', 'nonisolated enum CandidatePodcastExportParser')
assert source.count('enum CandidatePodcastExportParser') == 1
Path('Packages/JimmyKit/Tests/JimmyKitTests/CandidatePodcastExportParser.swift').write_text(
    '@testable import JimmyKit\n' + source)
