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
        Text(title)
            .lineLimit(1)
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
            .offset(x: atEnd ? (direction == .rightToLeft ? overflow : -overflow) : 0)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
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
