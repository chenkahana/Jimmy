import SwiftUI

/// Keep native empty-state layout and symbol sizing, but set the type on Jimmy's own copy.
struct JimmyEmptyStateLabel: View {
    let title: Text
    let systemImage: String

    var body: some View {
        Label {
            title.font(.jimmy(.title3, weight: .semibold))
        } icon: {
            Image(systemName: systemImage)
        }
    }
}

struct JimmyUnavailableView: View {
    let title: LocalizedStringKey
    let systemImage: String
    let description: Text?

    init(_ title: LocalizedStringKey, systemImage: String, description: Text? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.description = description
    }

    var body: some View {
        ContentUnavailableView {
            JimmyEmptyStateLabel(title: Text(title), systemImage: systemImage)
        } description: {
            if let description {
                description.font(.jimmy(.subheadline))
            }
        }
    }
}
