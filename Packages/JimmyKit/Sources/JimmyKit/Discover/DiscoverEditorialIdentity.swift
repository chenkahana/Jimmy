import Foundation

/// A catalog ID is not a Store ID. Verify the approved origin, case-sensitive item GUID,
/// and exact enclosure together; never choose an item by title, synthetic UUID or redirect.
public nonisolated enum DiscoverEditorialIdentity {
    public static func matches(
        _ card: DiscoverRecommendationAdapter.Card, source: URL, parsed: ParsedFeed
    ) -> Bool {
        guard source.absoluteString == card.canonicalFeed.absoluteString,
              parsed.episodes.count == parsed.publisherItemGUIDs.count else { return false }
        let matching = parsed.publisherItemGUIDs.indices.filter { parsed.publisherItemGUIDs[$0]?.utf8.elementsEqual(card.id.guid.utf8) == true }
        guard matching.count == 1, let index = matching.first else { return false }
        return parsed.episodes[index].audioURL?.absoluteString == card.enclosure.absoluteString
    }
}
