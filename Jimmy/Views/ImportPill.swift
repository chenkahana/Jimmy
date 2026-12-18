import SwiftUI

/// Craft rule 24 (design repo, B3): one pill that carries a file import from
/// working to done. iPhone shows the progress, full and done states after the picker.
enum ImportPillState: Equatable {
    case working(name: String)
    case done(text: String)
    case failed(text: String)
}

struct ImportPill: View {
    let state: ImportPillState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var fill: CGFloat = 0

    private var label: String {
        switch state {
        case .working(let name): return name
        case .done(let text), .failed(let text): return text
        }
    }

    private var icon: String {
        switch state {
        case .working: return "arrow.up.doc"
        case .done: return "checkmark"
        case .failed: return "exclamationmark.triangle"
        }
    }

    private var tint: Color {
        if case .failed = state { return .orange }
        return .green
    }

    private var content: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.jimmy(.subheadline, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
            Text(label)
                .font(.jimmy(.subheadline, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var progress: CGFloat { isFilled ? 1 : fill }

    var body: some View {
        // Tinted text on the pale pill, the same text in white on the green fill, so the name stays
        // readable while the fill grows.
        content
            .foregroundStyle(tint)
            .background {
                Capsule().fill(.regularMaterial)
                Capsule().fill(tint.opacity(0.14))
            }
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(tint)
                        content.foregroundStyle(.white)
                            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: geo.size.width * progress)
                    }
                }
                .clipShape(Capsule())
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.35), value: state)
            .onAppear { startFill() }
            .onChange(of: state) { _, _ in startFill() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityAddTraits(.updatesFrequently)
    }

    private var isFilled: Bool {
        if case .working = state { return false }
        return true
    }

    private func startFill() {
        guard case .working = state else { return }
        fill = 0
        withAnimation(.easeOut(duration: 1.6)) { fill = 0.9 }
    }
}
