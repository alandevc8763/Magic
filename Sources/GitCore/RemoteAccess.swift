import Foundation

extension GitRepository {
    /// - Parameter asking: False fails instead of asking for a password, for a command nobody has requested.
    func remoteGit(asking: Bool = true) async throws -> GitRunner { try await git.forRemote(asking: asking) }
}

extension GitRunner {
    /// Gives up on a server which has stopped answering. Git and ssh would wait for a long time, or forever.
    /// Nothing the user has configured is replaced.
    func forRemote(asking: Bool = true) async throws -> GitRunner {
        let configured = try await text(["config", "--name-only", "--get-regexp", #"^(core\.sshcommand|ssh\.variant|http\.(.*\.)?lowspeed(limit|time))$"#],
                                        acceptedExitCodes: [0, 1]).lowercased()
        let inherited = ProcessInfo.processInfo.environment
        var added: [String: String] = [:]
        if !configured.contains("lowspeed"), inherited["GIT_HTTP_LOW_SPEED_LIMIT"] == nil, inherited["GIT_HTTP_LOW_SPEED_TIME"] == nil {
            // Bytes per second, and seconds. Servers send something at least every few seconds while they are working.
            added["GIT_HTTP_LOW_SPEED_LIMIT"] = "1"
            added["GIT_HTTP_LOW_SPEED_TIME"] = "60"
        }
        if !configured.contains("ssh"), inherited["GIT_SSH_COMMAND"] == nil, inherited["GIT_SSH"] == nil {
            added["GIT_SSH_COMMAND"] = "ssh -o ConnectTimeout=30 -o ServerAliveInterval=15 -o ServerAliveCountMax=4" + (asking ? "" : " -o BatchMode=yes")
        }
        if !asking {
            added.merge(["GIT_ASKPASS": "/usr/bin/false", "SSH_ASKPASS_REQUIRE": "never", "GCM_INTERACTIVE": "never"]) { $1 }
        }
        return adding(added)
    }
}
