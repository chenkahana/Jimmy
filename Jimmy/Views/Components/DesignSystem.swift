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

    /// Queue paints named/custom themes with generated roles. A nil theme keeps the original
    /// System/Light/Dark Queue, including its gradient and artwork wash.
    struct QueuePalette {
        let scheme: ColorScheme
        var theme: JimmyThemePalette? = nil
        var increased = false
        var isNamed: Bool { theme != nil }
        private var dark: Bool { scheme == .dark }

        var canvas: Color { ink(.canvas, or: tone(0x101319, 0xEDF0F4)) }
        var row: Color { ink(.row, or: tone(0x1B2028, 0xFCFCFE)) }
        var current: Color { ink(.current, or: tone(0x222833, 0xE6EAF2)) }
        var currentLight: Color { tone(0x303744, 0xFBFCFF) }
        var muted: Color { ink(.muted, or: tone(0xABB4C2, 0x576274)) }
        var signal: Color { ink(.signal, or: tone(0x80B5FA, 0x285D9C)) }
        var control: Color { ink(.control, or: tone(0x2C3440, 0xE9EDF3)) }
        var controlInk: Color { ink(.controlInk, or: tone(0xE7EDF7, 0x303A4B)) }
        var currentControl: Color { ink(.currentControl, or: tone(0xDFE7F3, 0x35425A)) }
        var currentControlInk: Color { ink(.currentControlInk, or: tone(0x1C2534, 0xF8FAFF)) }

        var text: Color { ink(.text, or: .primary) }
        var outline: Color? { JimmyQueuePaint.outline.rgb(in: theme, increased: increased)?.color }

        private func ink(_ paint: JimmyQueuePaint, or fallback: @autoclosure () -> Color) -> Color {
            paint.rgb(in: theme, increased: increased)?.color ?? fallback()
        }

        private func tone(_ night: UInt32, _ day: UInt32) -> Color {
            let hex = dark ? night : day
            return Color(red: Double((hex >> 16) & 255) / 255,
                         green: Double((hex >> 8) & 255) / 255,
                         blue: Double(hex & 255) / 255)
        }
    }

    /// Swipe actions are the one place system colors stand in for the accent, so a revealed action never reads as
    /// disabled. Remove keeps the system destructive red.
    enum SwipeTint {
        static let playNext = Color.indigo
        static let queue = Color.blue
        static let played = Color.green
        static let download = Color.orange
    }

    /// Existing elevated objects borrow color from the surface they float above. Neutral surfaces retain black.
    enum Shadow {
        static func tinted(by surface: Color?, opacity: Double) -> Color {
            (surface?.mix(with: .black, by: 0.62) ?? .black).opacity(opacity)
        }
        static let artworkColor = Color.black.opacity(0.18)
        static let artworkRadius: CGFloat = 20
        static let artworkY: CGFloat = 8
    }

    /// One fade curve across image masks and washes: flat at both ends, no hard opacity edge.
    enum Fade {
        static func stops(_ range: ClosedRange<CGFloat> = 0...1, tint: Color = .black,
                          from: Double, to: Double) -> [Gradient.Stop] {
            (0...8).map { index in
                let progress = Double(index) / 8
                let eased = JimmyDesignFalloff.opacity(at: progress)
                let position = range.lowerBound + (range.upperBound - range.lowerBound) * CGFloat(progress)
                return .init(color: tint.opacity(from + (to - from) * eased), location: position)
            }
        }
    }

    /// The blurred copy of the cover behind Now Playing artwork (craft rule 23).
    enum ArtworkGlow {
        static let blur: CGFloat = 40
        static let saturation: Double = 1.8
        static let scale: CGFloat = 1.1
        static let opacity: Double = 0.6
        /// How much further the glow grows, and how much more opaque it gets, at the loudest
        /// moment of an episode that plays (the "speaking" pulse). At rest it is the static glow.
        static let speakingScale: CGFloat = 0.2
        static let speakingOpacity: Double = 0.25
    }

    enum Typography {
        static let family = JimmyFontWeight.regular.rawValue
        static let titleBold = JimmyFontWeight.bold.rawValue
        static let titleSemiBold = JimmyFontWeight.semibold.rawValue

        static let largeTitle = Font.jimmy(.title2, weight: .semibold)
        static let title = Font.jimmy(.headline)
        static let body = Font.jimmy(.subheadline)
        static let caption = Font.jimmy(.caption, weight: .medium)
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

extension JimmyDesign.Typography {
    /// Apply Nunito to the navigation titles and segmented pickers Jimmy controls.
    /// The system owns some chrome, including native tab labels.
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
        let segments = UISegmentedControl.appearance()
        if let normal = UIFont(name: JimmyFontWeight.regular.rawValue, size: 13),
           let selected = UIFont(name: titleSemiBold, size: 13) {
            segments.setTitleTextAttributes([.font: normal], for: .normal)
            segments.setTitleTextAttributes([.font: selected], for: .selected)
        }
    }
}

extension View {
    /// Grows an icon-only or text-only control to the 44 pt minimum tap target. `alignment` places
    /// the content inside the target, so a control at the edge of a row can stay flush with it.
    func hitTarget(alignment: Alignment = .center) -> some View {
        frame(minWidth: JimmyDesign.minHit, minHeight: JimmyDesign.minHit, alignment: alignment)
            .contentShape(.rect)
    }
}

struct JimmyButtonAction {
    let label: LocalizedStringKey
    let systemImage: String
    let action: () -> Void
}

typealias JimmyEmptyStateAction = JimmyButtonAction

struct JimmyScreenBackground: View {
    var body: some View {
        JimmyDesign.Palette.canvas.ignoresSafeArea()
    }
}

struct JimmyPrimaryButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    var isLoading: Bool = false
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            if isLoading {
                HStack(spacing: JimmyDesign.Spacing.sm) {
                    ProgressView()
                    Text(title)
                }
            } else if typeSize.isAccessibilitySize {
                Label(title, systemImage: systemImage)
            } else {
                ViewThatFits(in: .horizontal) {
                    Label(title, systemImage: systemImage).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    Text(title).lineLimit(1).minimumScaleFactor(0.85)
                }
            }
        }
        .buttonStyle(.glassProminent)
        .jimmyProminentTint()
        .controlSize(.large)
        .disabled(isLoading)
        .accessibilityLabel(Text(title))
    }
}
