import Foundation

/// Managing remotes and tags.
extension GitRepository {
    /// The address fetched from, without a password contained in it.
    public func fetchURL(of remote: String) async throws -> String {
        Self.withoutPassword(try await git.text(["remote", "get-url", remote]))
    }

    static func withoutPassword(_ url: String) -> String {
        guard var parts = URLComponents(string: url), parts.password != nil else { return url }
        parts.password = nil
        return parts.string ?? ""
    }

    public func addRemote(_ name: String, url: String) async throws {
        try await git.run(["remote", "add", "--", name, url])
    }

    /// - Parameter url: `nil` keeps the address, together with a password in it.
    public func editRemote(_ name: String, newName: String, url: String?) async throws {
        if let url { try await git.run(["remote", "set-url", "--", name, url]) }
        if newName != name { try await git.run(["remote", "rename", "--", name, newName]) }
    }

    public func removeRemote(_ name: String) async throws { try await git.run(["remote", "remove", "--", name]) }
    public func fetch(_ remote: String) async throws { try await git.run(["fetch", "--", remote]) }

    public func deleteTag(_ name: String) async throws { try await git.run(["tag", "--delete", "--", name]) }
    public func pushTag(_ name: String, to remote: String) async throws {
        try await git.run(["push", "--", remote, "refs/tags/" + name])
    }
    public func deleteTag(_ name: String, from remote: String) async throws {
        try await git.run(["push", "--delete", "--", remote, "refs/tags/" + name])
    }
}
