import SwiftUI

/// The app-owned text faces shared by iPhone, Watch, and widgets. Uncovered glyphs are left to
/// the system so scripts outside Nunito's character set remain readable.
enum JimmyFontWeight: String, CaseIterable {
    case regular = "Nunito-Regular"
    case medium = "Nunito-Medium"
    case semibold = "Nunito-SemiBold"
    case bold = "Nunito-Bold"
}

extension Font {
    static func jimmy(_ style: TextStyle, weight: JimmyFontWeight? = nil) -> Font {
        let defaultFace: JimmyFontWeight = switch style {
        case .largeTitle, .title, .title2, .title3: .bold
        case .headline: .semibold
        default: .regular
        }
        return .custom((weight ?? defaultFace).rawValue, size: style.jimmyPointSize, relativeTo: style)
    }
}

private extension Font.TextStyle {
    /// The default (Large) system text sizes. `relativeTo` applies the platform’s Dynamic Type scale.
    var jimmyPointSize: CGFloat {
        #if os(watchOS)
        switch self {
        case .largeTitle: 36
        case .title: 34
        case .title2: 28
        case .title3: 19
        case .headline, .body: 16
        case .callout: 15
        case .subheadline: 14
        case .footnote: 13
        case .caption: 15
        case .caption2: 14
        @unknown default: 16
        }
        #else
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
        #endif
    }
}
