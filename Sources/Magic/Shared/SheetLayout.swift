import SwiftUI

/// The look all windows with a form share: what it is about, the fields, and the buttons below them.
struct SheetLayout<Content: View, Buttons: View>: View {
    let title: String
    var subtitle: String?
    /// `nil` shows the icon of the app.
    var symbol: String?
    var width: CGFloat = 500
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                icon.accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.title2.weight(.semibold)).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                    if let subtitle { Text(subtitle).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(subtitle) }
                }
            }
            VStack(alignment: .leading, spacing: 16) { content }
            HStack(spacing: 10) { buttons }
        }
        .toggleStyle(.checkbox).textFieldStyle(.roundedBorder).controlSize(.large)
        .padding(24).frame(width: width).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var icon: some View {
        if let symbol {
            Image(systemName: symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(.tint)
                .frame(width: 44, height: 44).background(.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
        } else {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
        }
    }
}

/// A control with its name above it. The control needs the same name for VoiceOver.
struct FormField<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout.weight(.medium)).foregroundStyle(.secondary).accessibilityHidden(true)
            content.labelsHidden()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What a command is going to do, set apart from the fields.
struct FormNote<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 5) { content }
            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}
