import SwiftUI
import UIKit

struct JimmyCustomThemeEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(JimmyThemeStore.self) private var store
    @Environment(\.jimmyTheme) private var theme
    @State private var name: String
    @State private var draft: [String: String]
    @State private var scheme: JimmyThemeScheme
    @State private var advanced = false
    @State private var failed = false

    private let id: UUID
    private let isEditing: Bool
    let onSave: (JimmyCustomTheme) -> Bool

    init(profile: JimmyCustomTheme?, seed: JimmyStockTheme?, onSave: @escaping (JimmyCustomTheme) -> Bool) {
        id = profile?.id ?? UUID()
        isEditing = profile != nil
        self.onSave = onSave
        _name = State(initialValue: profile?.name ?? "")
        _draft = State(initialValue: profile?.palette.normal ?? seed?.palette.normal ?? [:])
        _scheme = State(initialValue: profile?.scheme ?? seed?.scheme ?? .light)
    }

    var body: some View {
        Form {
            Section {
                TextField("Theme Name", text: $name)
                    .submitLabel(.done)
                    .accessibilityIdentifier("theme.editor.name")
            } footer: {
                Text("Saved themes stay on this device.")
            }
            Section("Colors") {
                colorField(.main, label: "Main")
                colorField(.accent, label: "Accent")
                DisclosureGroup("Advanced Colors", isExpanded: $advanced) {
                    colorField(.background, label: "Background")
                    colorField(.surface, label: "Surface")
                    colorField(.text, label: "Text")
                    colorField(.muted, label: "Secondary Text")
                }
            }
            Section {
                if let appearance {
                    ThemeSample(appearance: appearance)
                    Button("Preview Theme") { store.showPreview(appearance) }
                        .accessibilityIdentifier("theme.editor.preview")
                } else {
                    Label(validationMessage, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("theme.editor.validation")
                }
            } footer: {
                Text("Jimmy derives readable control colors. It keeps the exact Main and Accent colors you save.")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .jimmyThemeCanvas(scrolls: true)
        .navigationTitle(isEditing ? "Edit Theme" : "Create Theme")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }.accessibilityIdentifier("theme.editor.cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save Theme") { save() }
                    .disabled(trimmedName.isEmpty || trimmedName.count > 40 || palette == nil)
                    .accessibilityIdentifier("theme.editor.save")
            }
        }
        .alert("Couldn’t Save Theme", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var checked: Result<JimmyThemePalette, JimmyThemeValidation.DraftError> {
        JimmyThemeValidation.build(from: draft, scheme: scheme)
    }
    private var palette: JimmyThemePalette? { try? checked.get() }
    private var appearance: JimmyThemeAppearance? {
        palette.map { .init(name: trimmedName.isEmpty ? String(localized: "Custom Theme") : trimmedName, scheme: scheme, palette: $0) }
    }

    private var validationMessage: LocalizedStringKey {
        guard case .failure(let error) = checked else { return "" }
        switch error.issue {
        case .invalidColor: return "Use six hex digits, such as #284BC1."
        case .wrongScheme: return "Main, Background, and Surface must stay near the light or dark tone you started with."
        case .unreadable(.accent): return "Make Accent lighter or darker so it reads clearly on these surfaces."
        case .unreadable(.text), .unreadable(.muted): return "Text needs more contrast against these surfaces."
        default: return "These colors don’t leave enough contrast for controls."
        }
    }

    private func colorField(_ role: JimmyThemeRole, label: LocalizedStringKey) -> some View {
        let hex = Binding(get: { draft[role.rawValue] ?? "" }, set: { value in
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            draft[role.rawValue] = text.hasPrefix("#") || text.isEmpty ? text : "#" + text
        })
        let color = Binding(get: { JimmyThemeRGB(hex.wrappedValue)?.color ?? .gray }, set: { color in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return }
            func digit(_ value: CGFloat) -> UInt32 { UInt32((min(max(value, 0), 1) * 255).rounded()) }
            hex.wrappedValue = JimmyThemeRGB(digit(r) << 16 | digit(g) << 8 | digit(b)).string
        })
        return VStack(alignment: .leading, spacing: JimmyDesign.Spacing.xs) {
            ColorPicker(label, selection: color, supportsOpacity: false)
            TextField("Hex Color", text: hex)
                .font(.system(.footnote, design: .monospaced))
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .accessibilityLabel(Text("Hex Color") + Text(" ") + Text(label))
                .accessibilityIdentifier("theme.editor.\(role.rawValue)")
        }
    }

    private func save() {
        guard let palette, !trimmedName.isEmpty, trimmedName.count <= 40 else { return }
        let profile = JimmyCustomTheme(id: id, name: trimmedName, scheme: scheme, palette: palette)
        if onSave(profile) { dismiss() } else { failed = true }
    }
}
