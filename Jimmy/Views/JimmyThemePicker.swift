import SwiftUI

struct JimmyThemePicker: View {
    @Environment(JimmyThemeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.jimmyTheme) private var theme
    @State private var selected: JimmyThemeChoice?
    @State private var editor: EditorRoute?
    @State private var deleting: JimmyCustomTheme?
    @State private var failed = false

    init(initialChoice: JimmyThemeChoice? = nil) {
        _selected = State(initialValue: initialChoice)
    }

    private var choice: JimmyThemeChoice { selected ?? store.committed }

    var body: some View {
        Form {
            Section {
                ThemeSample(appearance: store.active)
                    .listRowBackground(rowBackground)
            } footer: {
                Text("Choose a theme to preview it. Apply keeps it; Cancel restores your current theme.")
            }
            Section("Device Appearance") {
                option(.system, id: "system", name: JimmyThemeAppearance.system.name, subtitle: String(localized: "Follows your iPhone"))
                option(.nativeLight, id: "light", name: String(localized: "Light"), subtitle: String(localized: "Jimmy’s original light appearance"))
                option(.nativeDark, id: "dark", name: String(localized: "Dark"), subtitle: String(localized: "Jimmy’s original dark appearance"))
            }
            if !store.presets.isEmpty {
                Section("Presets") {
                    ForEach(store.presets) { preset in
                        option(.preset(preset.id), id: preset.id, name: preset.name, 
                               subtitle: Bundle.main.localizedString(forKey: preset.note, value: preset.note, table: "ThemeNotes"))
                    }
                }
            }
            Section("My Themes") {
                ForEach(store.custom) { profile in
                    HStack(spacing: JimmyDesign.Spacing.sm) {
                        option(.custom(profile.id), id: "custom.\(profile.id.uuidString)", name: profile.name,
                               subtitle: String(localized: "Custom theme"))
                        Menu {
                            Button("Edit Theme", systemImage: "pencil") { editor = EditorRoute(profile: profile, seed: nil) }
                            Button("Delete Theme", systemImage: "trash", role: .destructive) { deleting = profile }
                        } label: {
                            Image(systemName: "ellipsis.circle").hitTarget()
                        }
                        .accessibilityLabel("Options for \(profile.name)")
                        .accessibilityIdentifier("theme.custom-options")
                    }
                    .listRowBackground(rowBackground)
                }
                if let seed = seed {
                    Button("Create Theme", systemImage: "plus.circle") { editor = EditorRoute(profile: nil, seed: seed) }
                        .accessibilityIdentifier("theme.create")
                        .listRowBackground(rowBackground)
                }
            }
        }
        .jimmyThemeCanvas(scrolls: true)
        .navigationTitle("Theme")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { store.clearPreview(); dismiss() }
                    .accessibilityIdentifier("theme.cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Apply") {
                    if store.apply(choice) { dismiss() }
                    else { failed = true }
                }
                .accessibilityIdentifier("theme.apply")
            }
        }
        .sheet(item: $editor, onDismiss: restorePreview) { route in
            NavigationStack {
                JimmyCustomThemeEditor(profile: route.profile, seed: route.seed, onSave: save)
            }
            .jimmyThemeScope(store.active)
        }
        .alert("Couldn’t Save Theme", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        }
        .confirmationDialog("Delete Theme?", isPresented: Binding(get: { deleting != nil }, set: {
            if !$0 { deleting = nil }
        }), titleVisibility: .visible, presenting: deleting) { profile in
            Button("Delete Theme", role: .destructive) {
                if store.delete(profile.id) {
                    if choice == .custom(profile.id) { selected = .system }
                    restorePreview()
                } else { failed = true }
                deleting = nil
            }
        } message: { profile in
            Text("Delete \(profile.name)? If it’s in use, Jimmy returns to System.")
        }
        #if DEBUG
        .task { ThemePreviewFixture.reportReady(screen: "settings") }
        #endif
        .onDisappear { store.clearPreview() }
    }

    private var rowBackground: Color { theme.palette?.surfaceColor ?? JimmyDesign.Palette.canvasElevated }

    private var seed: JimmyStockTheme? {
        if case .preset(let id) = choice, let selected = store.presets.first(where: { $0.id == id }) { return selected }
        if store.active.scheme == .dark { return store.presets.first { $0.scheme == .dark } }
        return store.presets.first { $0.scheme == .light } ?? store.presets.first
    }

    private func save(_ profile: JimmyCustomTheme) -> Bool {
        guard store.saveProfile(profile) else { return false }
        selected = .custom(profile.id)
        return true
    }

    private func restorePreview() {
        if let selected { store.showPreview(selected) }
        else { store.clearPreview() }
    }

    private func option(_ value: JimmyThemeChoice, id: String, name: String, subtitle: String) -> some View {
        let isSelected = choice == value
        return Button {
            selected = value
            store.showPreview(value)
        } label: {
            HStack(spacing: JimmyDesign.Spacing.md) {
                ThemeSwatch(appearance: store.appearance(for: value) ?? .system)
                VStack(alignment: .leading, spacing: JimmyDesign.Spacing.xs) {
                    Text(name).font(.jimmy(.body, weight: .semibold)).foregroundStyle(themeInk(.text, fallback: .primary))
                    Text(subtitle).font(.jimmy(.footnote)).foregroundStyle(themeInk(.muted, fallback: JimmyDesign.Palette.mutedText))
                }
                Spacer(minLength: JimmyDesign.Spacing.sm)
                Image(systemName: "checkmark.circle.fill")
                    .font(.jimmy(.title3))
                    .foregroundStyle(.tint)
                    .opacity(isSelected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, JimmyDesign.Spacing.xs)
            .frame(minHeight: JimmyDesign.minHit)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(name))
        .accessibilityHint(Text(subtitle))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("theme.\(id)")
        .listRowBackground(rowBackground)
    }

    @Environment(\.colorSchemeContrast) private var contrast
    private func themeInk(_ role: JimmyThemeRole, fallback: Color) -> Color {
        theme.palette?.color(role, increased: contrast == .increased) ?? fallback
    }

    private struct EditorRoute: Identifiable {
        let id = UUID()
        let profile: JimmyCustomTheme?
        let seed: JimmyStockTheme?
    }
}

/// A compact native color sample, not a rendering of the rest of the app.
struct ThemeSample: View {
    let appearance: JimmyThemeAppearance
    @Environment(\.colorSchemeContrast) private var contrast

    private func color(_ role: JimmyThemeRole, _ fallback: Color) -> Color {
        appearance.palette?.color(role, increased: contrast == .increased) ?? fallback
    }

    var body: some View {
        HStack(spacing: JimmyDesign.Spacing.md) {
            ThemeSwatch(appearance: appearance)
            VStack(alignment: .leading, spacing: JimmyDesign.Spacing.xs) {
                Text(appearance.name)
                    .font(.jimmy(.headline))
                    .foregroundStyle(color(.text, .primary))
                Text("Theme Preview")
                    .font(.jimmy(.footnote))
                    .foregroundStyle(color(.muted, JimmyDesign.Palette.mutedText))
                Capsule().fill(color(.accent, .accentColor)).frame(width: 44, height: 3)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
        }
        .padding(JimmyDesign.Spacing.md)
        .background(color(.main, JimmyDesign.Palette.fieldFill), in: .rect(cornerRadius: JimmyDesign.Radius.md))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("theme.sample")
    }
}

private struct ThemeSwatch: View {
    let appearance: JimmyThemeAppearance
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let canvas = appearance.palette?.canvasColor ?? (appearance.scheme == .dark ? Color.black : Color(white: 0.94))
        let surface = appearance.palette?.surfaceColor ?? (appearance.scheme == .dark ? Color(white: 0.12) : .white)
        let accent = appearance.palette?.color(.accent, increased: contrast == .increased)
            ?? JimmyThemeRGB(appearance.scheme == .dark ? 0x5563FF : 0x3139FB).color
        let fill = appearance.palette?.color(.accentFill, increased: contrast == .increased) ?? accent
        let shape = RoundedRectangle(cornerRadius: 9)
        Group {
            if appearance.scheme == nil {
                HStack(spacing: 0) {
                    Color(white: 0.94).overlay { Image(systemName: "sun.max").foregroundStyle(.black) }
                    Color(white: 0.12).overlay { Image(systemName: "moon").foregroundStyle(.white) }
                }
                .font(.system(size: 9, weight: .semibold))
            } else {
                canvas.overlay {
                    RoundedRectangle(cornerRadius: 5).fill(surface)
                        .overlay(alignment: .leading) {
                            HStack(spacing: 3) {
                                Circle().fill(fill).frame(width: 7, height: 7)
                                Circle().fill(accent).frame(width: 7, height: 7)
                            }
                            .padding(.leading, 4)
                        }
                        .padding(4)
                }
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.primary.opacity(0.17), lineWidth: 1) }
        .frame(width: 46, height: 31)
        .accessibilityHidden(true)
    }
}
