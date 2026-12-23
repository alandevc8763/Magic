import GitCore
import SwiftUI

struct NameSheet: View {
    let prompt: NamePrompt
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss
    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(prompt.title).font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 320)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(prompt.button) { dismiss(); prompt.action(trimmed) }
                    .keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty && !prompt.allowsEmpty)
            }
        }
        .padding(20)
    }
}
