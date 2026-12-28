import GitCore
import SwiftUI

struct SignInRequest: Identifiable {
    let id = UUID()
    let prompt: AskPassPrompt
    let answer: CheckedContinuation<String?, Never>
}

/// Shows the questions of git and ssh in a window, one after the other.
@MainActor
final class SignIn: ObservableObject {
    @Published private(set) var requests: [SignInRequest] = []
    /// Called when the user refuses: ssh would ask again otherwise.
    var onRefuse: (@MainActor () -> Void)?
    private var server: AskPassServer?
    /// Git asks for the name first and for the password afterwards, but both are entered together.
    private var password: (server: String, user: String, text: String)?

    /// For the commands which may ask. Empty if the questions cannot be received; git fails then as it does without a terminal.
    func environment() -> [String: String] {
        if server == nil { server = try? AskPassServer { [weak self] in await self?.ask($0) } }
        return server?.environment ?? [:]
    }

    /// Forgets the password at the end of a command, whether it was asked for or not.
    func finish() { password = nil }

    private func ask(_ prompt: AskPassPrompt) async -> String? {
        if case .password(let server, let user) = prompt.kind, let saved = password {
            password = nil
            if saved.server == server, user == nil || user == saved.user { return saved.text }
        }
        var id: UUID?
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let request = SignInRequest(prompt: prompt, answer: continuation)
                id = request.id
                requests.append(request)
                if Task.isCancelled { close(request.id, nil) }
            }
        } onCancel: {
            Task { @MainActor [self] in if let id { close(id, nil) } }
        }
    }

    private func close(_ id: UUID, _ text: String?) {
        guard let index = requests.firstIndex(where: { $0.id == id }) else { return }
        requests.remove(at: index).answer.resume(returning: text)
    }

    func answer(_ request: SignInRequest, _ text: String, password: String = "") {
        if case .username(let server) = request.prompt.kind { self.password = (server, text, password) }
        close(request.id, text)
    }

    func refuse() {
        guard !requests.isEmpty else { return }
        onRefuse?()
        for request in requests { close(request.id, nil) }
    }
}

extension View {
    func signInSheet(_ signIn: SignIn) -> some View { modifier(SignInPresenter(signIn: signIn)) }
}

private struct SignInPresenter: ViewModifier {
    @ObservedObject var signIn: SignIn
    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { signIn.requests.first }, set: { _ in })) { SignInSheet(signIn: signIn, request: $0) }
            .onDisappear { signIn.refuse() }
    }
}

@MainActor
struct SignInSheet: View {
    let signIn: SignIn
    let request: SignInRequest
    @State private var name = ""
    @State private var secret = ""

    var body: some View {
        SheetLayout(title: title, subtitle: subtitle, symbol: symbol) {
            switch request.prompt.kind {
            case .username:
                FormField("User name") { TextField("User name", text: $name) }
                FormField("Password or access token") { SecureField("Password or access token", text: $secret) }
            case .password: FormField("Password or access token") { SecureField("Password or access token", text: $secret) }
            case .passphrase: FormField("Passphrase") { SecureField("Passphrase", text: $secret) }
            case .serverPassword: FormField("Password") { SecureField("Password", text: $secret) }
            case .unknownServer, .confirmation, .notice: FormNote { Text(request.prompt.text).monospaced().textSelection(.enabled) }
            case .other:
                Text(request.prompt.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                SecureField("Answer", text: $secret)
            }
            if let note { Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        } buttons: {
            Spacer()
            Button("Cancel", role: .cancel) { signIn.refuse() }.keyboardShortcut(.cancelAction)
            switch request.prompt.kind {
            case .notice: EmptyView()
            // Return does not trust a server.
            case .unknownServer: Button("Trust and Connect") { signIn.answer(request, "yes") }
            case .confirmation: Button("Allow") { signIn.answer(request, "yes") }
            default: Button("Continue") { submit() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!isComplete)
            }
        }
        .interactiveDismissDisabled()
    }

    private var isComplete: Bool {
        if case .username = request.prompt.kind { return !name.isEmpty && !secret.isEmpty }
        return !secret.isEmpty
    }

    @MainActor private func submit() {
        if case .username = request.prompt.kind { signIn.answer(request, name, password: secret) } else { signIn.answer(request, secret) }
    }

    /// Whom the answer goes to.
    private var subtitle: String? {
        switch request.prompt.kind {
        case .username(let server): return server
        case .password(let server, let user): return user.map { "\($0) · \(server)" } ?? server
        case .passphrase(let key): return (key as NSString).abbreviatingWithTildeInPath
        case .serverPassword(let account): return account
        case .unknownServer, .confirmation, .notice, .other: return nil
        }
    }

    private var symbol: String {
        switch request.prompt.kind {
        case .username, .password, .serverPassword: return "person.badge.key"
        case .passphrase: return "key"
        case .unknownServer: return "exclamationmark.shield"
        case .confirmation, .notice, .other: return "questionmark.bubble"
        }
    }

    private var title: String {
        switch request.prompt.kind {
        case .username, .password, .serverPassword: return L("Sign In")
        case .passphrase: return L("Unlock SSH Key")
        case .unknownServer: return L("Unknown Server")
        case .confirmation, .notice, .other: return L("Question from Git")
        }
    }

    private var note: String? {
        switch request.prompt.kind {
        case .username, .password: return L("Many servers, such as GitHub, want an access token in place of the password. Git saves it in the keychain, unless you have configured it differently.")
        case .passphrase: return L("Magic does not save it. Add the key to ssh-agent, or fetching in the background cannot use it.")
        case .unknownServer: return L("Compare the fingerprint with the one published by the owner of the server. If it is a different one, somebody may be listening.")
        case .serverPassword: return L("Magic does not save it, so fetching in the background cannot sign in to this server.")
        case .confirmation, .notice, .other: return nil
        }
    }
}
