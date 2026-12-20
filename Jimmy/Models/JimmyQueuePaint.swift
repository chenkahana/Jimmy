/// The Queue consumes the same authored roles as other screens, without deriving a new palette.
/// System and legacy Light/Dark supply no authored palette and keep their original Queue colors.
nonisolated enum JimmyQueuePaint: CaseIterable, Equatable, Sendable {
    case canvas, row, current, text, muted, signal, control, controlInk, currentControl, currentControlInk, outline

    var role: JimmyThemeRole {
        switch self {
        case .canvas: .background
        case .row, .control: .surface
        case .current: .main
        case .text: .text
        case .muted: .muted
        case .signal, .controlInk: .accent
        case .currentControl: .accentFill
        case .currentControlInk: .onAccent
        case .outline: .outline
        }
    }

    func rgb(in palette: JimmyThemePalette?, increased: Bool) -> JimmyThemeRGB? {
        palette?.rgb(role, increased: increased)
    }
}
