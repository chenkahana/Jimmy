import SwiftUI

extension EnvironmentValues {
    @Entry var jimmyTheme = JimmyThemeAppearance.system
}

private struct JimmyThemeScope: ViewModifier {
    let theme: JimmyThemeAppearance
    let fallbackColorScheme: ColorScheme?
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let accent = theme.palette?.color(.accent, increased: contrast == .increased)
        content
            .environment(\.jimmyTheme, theme)
            .preferredColorScheme(theme.colorScheme ?? fallbackColorScheme)
            // Some existing progress tracks use Color.accentColor; native controls use tint.
            .accentColor(accent)
            .tint(accent)
    }
}

private struct JimmyThemeCanvas: ViewModifier {
    var scrolls: Bool
    @Environment(\.jimmyTheme) private var theme

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(scrolls && theme.palette != nil ? .hidden : .automatic)
            .background {
                if let palette = theme.palette {
                    palette.canvasColor.ignoresSafeArea()
                }
            }
    }
}

private struct JimmyThemeButtonTint: ViewModifier {
    @Environment(\.jimmyTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if let palette = theme.palette {
            content.tint(palette.color(.accentFill, increased: contrast == .increased))
                .foregroundStyle(palette.color(.onAccent, increased: contrast == .increased))
        } else {
            content
        }
    }
}

extension View {
    func jimmyThemeScope(_ theme: JimmyThemeAppearance, fallbackColorScheme: ColorScheme? = nil) -> some View {
        modifier(JimmyThemeScope(theme: theme, fallbackColorScheme: fallbackColorScheme))
    }

    /// Opt common native screen containers into a theme without rebuilding their content.
    func jimmyThemeCanvas(scrolls: Bool = false) -> some View {
        modifier(JimmyThemeCanvas(scrolls: scrolls))
    }

    func jimmyProminentTint() -> some View {
        modifier(JimmyThemeButtonTint())
    }
}
