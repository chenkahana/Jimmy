import SwiftUI

struct ScrollingEpisodeTitle: View {
    let title: String
    var edgeFade: CGFloat = 0
    @Environment(\.layoutDirection) private var direction
    @State private var textWidth: CGFloat = 0
    @State private var availableWidth: CGFloat = 0
    @State private var atEnd = false

    var body: some View {
        let overflow = max(0, textWidth - availableWidth)
        // A long title starts at its own beginning, also when it runs against the interface.
        let isOpposed = overflow > 0 && title.readingDirection(default: direction) != direction
        Text(title)
            .lineLimit(1)
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
            // SwiftUI mirrors x in a right-to-left interface.
            .offset(x: atEnd ? (isOpposed ? overflow : -overflow) : 0)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: isOpposed ? .trailing : .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
            .padding(.horizontal, edgeFade)
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(stops: JimmyDesign.Fade.stops(from: 0, to: 1),
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: edgeFade)
                    Rectangle()
                    LinearGradient(stops: JimmyDesign.Fade.stops(from: 1, to: 0),
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: edgeFade)
                }
            }
            .padding(.horizontal, -edgeFade)
            .task(id: overflow) {
                atEnd = false
                guard overflow > 0, availableWidth > 0 else { return }
                let duration = max(1.5, Double(overflow) / 22)
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: .seconds(2))
                        withAnimation(.linear(duration: duration)) { atEnd.toggle() }
                        try await Task.sleep(for: .seconds(duration))
                    } catch {
                        return
                    }
                }
            }
    }
}

extension String {
    /// The direction of the first letter; `fallback` for a title without letters.
    func readingDirection(default fallback: LayoutDirection) -> LayoutDirection {
        guard let letter = unicodeScalars.first(where: CharacterSet.letters.contains) else { return fallback }
        switch letter.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x1E800...0x1EEFF: return .rightToLeft
        default: return .leftToRight
        }
    }
}
