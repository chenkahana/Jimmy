//
//  DesignSystem.swift
//  Jimmy
//
//  Tokens and shared pieces for Jimmy's look. The rules are in docs/design.md:
//  system colors, one accent, color from artwork, no decoration.
//

import SwiftUI

enum JimmyDesign {

    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    enum Radius {
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
    }

    /// The smallest tap target for a control, in points.
    static let minHit: CGFloat = 44

    /// Swipe actions are the one place system colors stand in for the accent, so a revealed action never reads as
    /// disabled. Remove keeps the system destructive red.
    enum SwipeTint {
        static let playNext = Color.indigo
        static let queue = Color.blue
        static let played = Color.green
        static let download = Color.orange
    }

    /// The only shadow: under artwork that floats, such as the Now Playing art.
    enum Shadow {
        static let artworkColor = Color.black.opacity(0.18)
        static let artworkRadius: CGFloat = 20
        static let artworkY: CGFloat = 8
    }

    /// The blurred copy of the cover behind Now Playing artwork (craft rule 23).
    enum ArtworkGlow {
        static let blur: CGFloat = 40
        static let saturation: Double = 1.8
        static let scale: CGFloat = 1.1
        static let opacity: Double = 0.75
        /// How much further the glow grows, and how much more opaque it gets, at the loudest
        /// moment of an episode that plays (the "speaking" pulse). At rest it is the static glow.
        static let speakingScale: CGFloat = 0.3
        static let speakingOpacity: Double = 0.25
        /// How much the cover itself swells at the loudest moment, so it talks along with its light.
        static let speakingCoverScale: CGFloat = 0.02
    }

    enum Typography {
        /// Titles: Nunito (SIL OFL 1.1, Jimmy/Resources/Fonts), Bold for title sizes and SemiBold
        /// for headlines. Everything else: Geist Serif (same license and folder), which ships one
        /// weight, so `.weight(_:)` and `.bold()` leave it at Regular.
        static let family = "Geist Serif"
        static let titleBold = "Nunito-Bold"
        static let titleSemiBold = "Nunito-SemiBold"

        static let largeTitle = Font.jimmy(.title2).weight(.semibold)
        static let title = Font.jimmy(.headline)
        static let body = Font.jimmy(.subheadline)
        static let caption = Font.jimmy(.caption).weight(.medium)
        static let detail = Font.jimmy(.caption2)
    }

    enum Palette {
        static let canvas = Color(uiColor: .systemGroupedBackground)
        static let canvasElevated = Color(uiColor: .secondarySystemGroupedBackground)
        static let fieldFill = Color(uiColor: .tertiarySystemFill)
        static let divider = Color(uiColor: .separator)
        /// Secondary text that stays at 4.5:1 or more on the page and grouped backgrounds, and darkens
        /// further with Increase Contrast. `.secondary` measures about 3.4:1 in light mode.
        static let mutedText = Color(uiColor: mutedTextUIColor)

        static let mutedTextUIColor = UIColor { traits in
            let increased = traits.accessibilityContrast == .high
            let white: CGFloat
            if traits.userInterfaceStyle == .dark {
                white = increased ? 0xC7 : 0x98
            } else {
                white = increased ? 0x48 : 0x6C
            }
            return UIColor(white: white / 255, alpha: 1)
        }
    }
}

extension Font {
    /// Jimmy's face for a text style at its default size, scaling with Dynamic Type like that style:
    /// Nunito for the title styles and headline, Geist Serif for the rest.
    static func jimmy(_ style: TextStyle) -> Font {
        let name = switch style {
        case .largeTitle, .title, .title2, .title3: JimmyDesign.Typography.titleBold
        case .headline: JimmyDesign.Typography.titleSemiBold
        default: JimmyDesign.Typography.family
        }
        return .custom(name, size: style.defaultPointSize, relativeTo: style)
    }
}

private extension Font.TextStyle {
    /// The system size at the default (Large) text size.
    var defaultPointSize: CGFloat {
        switch self {
        case .largeTitle: 34
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .headline, .body: 17
        case .callout: 16
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        @unknown default: 17
        }
    }
}

extension JimmyDesign.Typography {
    /// Sets Jimmy's faces on the UIKit chrome SwiftUI draws with: Nunito on navigation titles,
    /// Geist Serif on segmented pickers. The tab bar keeps the system font; it ignores
    /// `UITabBarItem` appearance.
    @MainActor static func applyToSystemBars() {
        func scaled(_ name: String, _ style: UIFont.TextStyle, size: CGFloat) -> UIFont {
            guard let font = UIFont(name: name, size: size) else {
                return .preferredFont(forTextStyle: style)
            }
            return UIFontMetrics(forTextStyle: style).scaledFont(for: font)
        }
        let navigationBar = UINavigationBar.appearance()
        navigationBar.titleTextAttributes = [.font: scaled(titleSemiBold, .headline, size: 17)]
        navigationBar.largeTitleTextAttributes = [.font: scaled(titleBold, .largeTitle, size: 34)]
        // Fixed, like the system's segment labels: the control's height doesn't grow with its text.
        if let segmentFont = UIFont(name: "GeistSerif-Regular", size: 13) {
            UISegmentedControl.appearance().setTitleTextAttributes([.font: segmentFont], for: .normal)
        }
    }
}

/// A flat grouped surface, like a row group in an inset-grouped list. No border, no shadow.
struct JimmyCardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.background(
            JimmyDesign.Palette.canvasElevated,
            in: RoundedRectangle(cornerRadius: JimmyDesign.Radius.lg, style: .continuous)
        )
    }
}

extension View {
    func jimmyCard() -> some View {
        modifier(JimmyCardStyle())
    }

    /// Grows an icon-only or text-only control to the 44 pt minimum tap target. `alignment` places
    /// the content inside the target, so a control at the edge of a row can stay flush with it.
    func hitTarget(alignment: Alignment = .center) -> some View {
        frame(minWidth: JimmyDesign.minHit, minHeight: JimmyDesign.minHit, alignment: alignment)
            .contentShape(.rect)
    }
}

struct JimmyButtonAction {
    let label: String
    let systemImage: String
    let action: () -> Void
}

typealias JimmyEmptyStateAction = JimmyButtonAction

struct JimmyScreenBackground: View {
    var body: some View {
        JimmyDesign.Palette.canvas.ignoresSafeArea()
    }
}

struct JimmyCard<Content: View>: View {
    private let content: Content
    private let padding: CGFloat

    init(padding: CGFloat = JimmyDesign.Spacing.lg, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .jimmyCard()
    }
}

struct JimmySectionHeader<Trailing: View>: View {
    private let title: String
    private let subtitle: String?
    private let trailing: Trailing

    init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    init(_ title: String, subtitle: String? = nil) where Trailing == EmptyView {
        self.init(title, subtitle: subtitle) { EmptyView() }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: JimmyDesign.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.jimmy(.title3).weight(.semibold))
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.jimmy(.subheadline))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: JimmyDesign.Spacing.md)

            trailing
        }
    }
}

struct JimmySearchField: View {
    @Binding var text: String
    let placeholder: String
    let prompt: String
    let accessibilityLabel: String?
    let icon: String
    private let focus: FocusState<Bool>.Binding?

    @FocusState private var isFocused: Bool

    init(
        text: Binding<String>,
        placeholder: String = "Search",
        prompt: String? = nil,
        accessibilityLabel: String? = nil,
        focus: FocusState<Bool>.Binding? = nil,
        icon: String = "magnifyingglass"
    ) {
        self._text = text
        self.placeholder = placeholder
        self.prompt = prompt ?? placeholder
        self.accessibilityLabel = accessibilityLabel
        self.focus = focus
        self.icon = icon
    }

    var body: some View {
        HStack(spacing: JimmyDesign.Spacing.sm) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            searchInput

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, JimmyDesign.Spacing.md)
        .padding(.vertical, JimmyDesign.Spacing.sm)
        .background(JimmyDesign.Palette.fieldFill, in: Capsule())
    }

    @ViewBuilder
    private var searchInput: some View {
        if let focus {
            TextField(prompt, text: $text, prompt: Text(placeholder).foregroundStyle(.secondary))
                .focused(focus)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .accessibilityLabel(accessibilityLabel ?? placeholder)
        } else {
            TextField(prompt, text: $text, prompt: Text(placeholder).foregroundStyle(.secondary))
                .focused($isFocused)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .accessibilityLabel(accessibilityLabel ?? placeholder)
        }
    }
}

struct JimmyPrimaryButton: View {
    let title: String
    let systemImage: String
    var isLoading: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if isLoading {
                HStack(spacing: JimmyDesign.Spacing.sm) {
                    ProgressView()
                    Text(title)
                }
            } else {
                Label(title, systemImage: systemImage)
            }
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
        .disabled(isLoading)
    }
}

struct JimmySecondaryButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
    }
}
