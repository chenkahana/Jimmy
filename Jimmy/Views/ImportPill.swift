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

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .contentTransition(.symbolEffect(.replace))
            Text(label)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .foregroundStyle(isFilled ? Color.white : tint)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background {
            Capsule().fill(tint.opacity(0.14))
                .overlay(alignment: .leading) {
                    GeometryReader { geo in
                        Capsule().fill(tint)
                            .frame(width: geo.size.width * (isFilled ? 1 : fill))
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
