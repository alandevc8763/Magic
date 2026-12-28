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
    @State var showsOptions = false
    @FocusState private var isURLFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @StateObject private var signIn = SignIn()
    let onFinish: @MainActor (String) -> Void

    private var destination: String { (parent as NSString).appendingPathComponent(name) }

    private var isReady: Bool { !options.url.trimmingCharacters(in: .whitespaces).isEmpty && !name.isEmpty && !name.contains("/") }

    var body: some View {
        SheetLayout(title: L("Clone a Repository"), subtitle: L("Get a copy of a project from a server or another folder."), width: 560) {
            VStack(alignment: .leading, spacing: 16) {
                FormField("URL or path") {
                    TextField("URL or path", text: $options.url, prompt: Text(verbatim: "https://example.com/team/project.git"))
                        .focused($isURLFocused)
                        .onChange(of: options.url) { _, url in
                            if !editedName { name = CloneOptions.directoryName(for: url) }
                        }
                }
                HStack(alignment: .bottom, spacing: 12) {
                    FormField("Location") {
                        Button { chooseParent() } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "folder.fill").foregroundStyle(.tint)
                                Text((parent as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 4)
                                Text("Choose…").foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .help(parent)
                    }
                    FormField("Folder name") {
                        TextField("Folder name", text: Binding(get: { name }, set: { editedName = $0 != name || editedName; name = $0 }), prompt: Text(verbatim: "project"))
                    }
                    .frame(width: 190)
                }
                DisclosureGroup("More options", isExpanded: $showsOptions) {
                    VStack(alignment: .leading, spacing: 12) {
                        FormField("Branch") { TextField("Branch", text: $options.branch, prompt: Text("Default branch")) }
                        Toggle("Include submodules", isOn: $options.includesSubmodules)
                        Toggle("Latest version only, without the full history", isOn: $isShallow)
                    }
                    .padding(.top, 10)
                }
            }
            .disabled(task != nil)
            if let error {
                Label { Text(error).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .foregroundStyle(.red).font(.callout)
            }
        } buttons: {
            if task != nil {
                ProgressView().controlSize(.small)
                Text(progress).font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button("Cancel", role: .cancel) { if let task { task.cancel() } else { dismiss() } }.keyboardShortcut(.cancelAction)
            Button("Clone") { start() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!isReady || task != nil)
        }
        .signInSheet(signIn)
        .onAppear { isURLFocused = true }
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
        signIn.onRefuse = { task?.cancel() }
        progress = L("Connecting…")
        task = Task { [options] in
            do {
                try await GitGlobal.clone(options, environment: signIn.environment()) { line in Task { @MainActor in progress = line } }
                task = nil
                signIn.finish()
                onFinish(options.destination)
            } catch {
                let isCancelled = Task.isCancelled
                task = nil
                signIn.finish()
                if !isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
