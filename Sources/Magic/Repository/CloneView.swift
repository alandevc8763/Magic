import GitCore
import SwiftUI

@MainActor
struct CloneView: View {
    @State private var options = CloneOptions()
    @State var parent = FileManager.default.homeDirectoryForCurrentUser.path
    @State private var name = ""
    @State private var editedName = false
    @State private var isShallow = false
    @State private var progress = ""
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    let onFinish: @MainActor (String) -> Void

    private var destination: String { (parent as NSString).appendingPathComponent(name) }

    var body: some View {
        Form {
            TextField("URL or path", text: $options.url).onChange(of: options.url) { _, url in
                if !editedName { name = CloneOptions.directoryName(for: url) }
            }
            LabeledContent("Location") {
                HStack {
                    Text((parent as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                    Button("Choose…") { chooseParent() }
                }
            }
            TextField("Folder name", text: Binding(get: { name }, set: { editedName = $0 != name || editedName; name = $0 }))
            TextField("Branch", text: $options.branch, prompt: Text("Default branch"))
            Toggle("Include submodules", isOn: $options.includesSubmodules)
            Toggle("Latest version only, without the full history", isOn: $isShallow)
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if task != nil { ProgressView().controlSize(.small); Text(progress).font(.caption.monospacedDigit()).lineLimit(1) }
                Spacer()
                if let task {
                    Button("Cancel") { task.cancel() }
                } else {
                    Button("Clone") { start() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(options.url.trimmingCharacters(in: .whitespaces).isEmpty || name.isEmpty || name.contains("/"))
                }
            }
        }
        .formStyle(.grouped).frame(width: 540).fixedSize(horizontal: false, vertical: true)
        .onDisappear { task?.cancel() }
    }

    private func chooseParent() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { parent = url.path }
    }

    private func start() {
        var options = options
        options.url = options.url.trimmingCharacters(in: .whitespaces)
        options.destination = destination
        options.depth = isShallow ? 1 : 0
        error = nil
        progress = L("Connecting…")
        task = Task { [options] in
            do {
                try await GitGlobal.clone(options) { line in Task { @MainActor in progress = line } }
                task = nil
                onFinish(options.destination)
            } catch {
                task = nil
                if !(error is CancellationError) { self.error = error.localizedDescription }
            }
        }
    }
}
