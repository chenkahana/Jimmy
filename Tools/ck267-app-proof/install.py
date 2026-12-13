from pathlib import Path

# Apply only in a disposable copy of the exact public draft. No production commit.
view = Path('Jimmy/Views/DiscoverView.swift')
s = view.read_text()
a = '    private func observeRecommendationAvailability() async {\n'
b = '            .task {\n                await viewModel.loadDataIfNeeded()\n            }'
assert s.count(a) == 1 and s.count(b) == 1
s = s.replace(a, a + '''        if CK267Probe.isEnabled {
            recommendations = CK267Probe.section
            return
        }
''')
s = s.replace(b, '''            .task {
                if CK267Probe.isEnabled {
                    viewModel.charts = CK267Probe.charts
                    viewModel.isLoading = false
                } else {
                    await viewModel.loadDataIfNeeded()
                }
            }''')
view.write_text(s)
hero = Path('Jimmy/Views/DiscoverFeaturedEpisodes.swift')
s = hero.read_text()
a = '                            select(DiscoverFeaturePaging.moved(index: index, by: delta, count: cards.count), in: cards)'
b = '        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { selectedID = id }'
assert s.count(a) == s.count(b) == 1
s = s.replace(b, '''        if CK267Probe.isEnabled {
            accessibilityMotionReceipt(reduced: systemReduceMotion, animated: !reduceMotion)
        }
''' + b)
a = '    private func select(_ index: Int, in cards: [DiscoverRecommendationAdapter.Card]) {'
s = s.replace(a, '''    private func accessibilityMotionReceipt(reduced: Bool, animated: Bool) {
        CK267Probe.record(reduced: reduced, animated: animated)
    }

''' + a)
# Status is a test-only accessibility element. Append beyond the pager, not over controls.
a = '                .padding(.vertical, JimmyDesign.Spacing.sm)'
assert s.count(a) == 1
s = s.replace(a, a + '''
                .overlay(alignment: .topTrailing) {
                    if CK267Probe.isEnabled {
                        Text(CK267Probe.motionReceipt)
                            .font(.caption2)
                            .padding(2)
                            .background(.background)
                            .accessibilityIdentifier("ck267.motion.receipt")
                            .allowsHitTesting(false)
                    }
                }
''')
hero.write_text(s)
