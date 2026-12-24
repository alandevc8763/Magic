import Foundation

/// A question of git or ssh.
public struct AskPassPrompt: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The address without a user name in it, like "https://example.com".
        case username(server: String)
        case password(server: String, user: String?)
        case passphrase(key: String)
        case serverPassword(account: String)
        /// The server is not known yet; the answer is "yes".
        case unknownServer
        /// Only an answer or none, no text.
        case confirmation
        /// Something to do elsewhere, such as touching a security key. Withdrawn by ssh when it is done.
        case notice
        case other
    }
    public let text: String
    public let kind: Kind

    /// - Parameter hint: `SSH_ASKPASS_PROMPT`, by which ssh tells that no text is expected.
    public init(_ text: String, hint: String = "") {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        kind = Self.kind(of: self.text, hint: hint)
    }

    private static func kind(of text: String, hint: String) -> Kind {
        if hint == "none" { return .notice }
        if hint == "confirm" { return .confirmation }
        if text.contains("(yes/no") { return .unknownServer }
        func quoted(after prefix: String) -> String? {
            guard text.hasPrefix(prefix), let end = text.lastIndex(of: "'") else { return nil }
            let start = text.index(text.startIndex, offsetBy: prefix.count)
            return start <= end ? String(text[start..<end]) : nil
        }
        if let address = quoted(after: "Username for '") { return .username(server: split(address).server) }
        if let address = quoted(after: "Password for '") {
            let (server, user) = split(address)
            return .password(server: server, user: user)
        }
        if let key = quoted(after: "Enter passphrase for key '") { return .passphrase(key: key) }
        if text.hasPrefix("Enter passphrase for ") {
            return .passphrase(key: text.dropFirst("Enter passphrase for ".count).trimmingCharacters(in: CharacterSet(charactersIn: "\": ")))
        }
        if text.hasSuffix("'s password:") { return .serverPassword(account: String(text.dropLast("'s password:".count))) }
        return .other
    }

    private static func split(_ address: String) -> (server: String, user: String?) {
        guard let scheme = address.range(of: "://") else { return (address, nil) }
        let rest = address[scheme.upperBound...]
        let end = rest.firstIndex(of: "/") ?? rest.endIndex
        guard let at = rest[..<end].lastIndex(of: "@") else { return (address, nil) }
        let user = String(rest[..<at])
        return (String(address[..<scheme.upperBound]) + String(rest[rest.index(after: at)...]), user.removingPercentEncoding ?? user)
    }
}

/// Lets git and ssh ask the user through this app.
///
/// Both start a program with the question as its argument, and read the answer from its output. The program is this app itself,
/// which passes the question on to the running one through a socket only the user can open. The answer is never written to a file.
public final class AskPassServer: @unchecked Sendable {
    private static let variable = "MAGIC_ASKPASS"
    private struct Question: Codable { let text: String, hint: String }
    private struct Answer: Codable { let text: String? }

    private let directory: URL
    private let source: DispatchSourceRead
    /// For the commands which may ask.
    public let environment: [String: String]

    /// - Parameter answer: Returns `nil` to refuse. Its task is cancelled if the question is withdrawn.
    public init(answer: @escaping @Sendable (AskPassPrompt) async -> String?) throws {
        // Short, as the path of a socket is limited to 103 bytes; only accessible by the user.
        var template = Array((NSTemporaryDirectory() + "magic.XXXXXX").utf8CString)
        guard mkdtemp(&template) != nil else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let directory = URL(fileURLWithPath: String(cString: template), isDirectory: true)
        self.directory = directory
        let path = directory.appendingPathComponent("s").path
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0, Self.withAddress(path, { bind(listener, $0, $1) }) == 0, listen(listener, 8) == 0 else {
            let code = errno
            close(listener)
            try? FileManager.default.removeItem(at: directory)
            throw POSIXError(.init(rawValue: code) ?? .EIO)
        }
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: .global(qos: .userInitiated))
        source.setEventHandler {
            let connection = accept(listener, nil, nil)
            guard connection >= 0 else { return }
            _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
            var on: Int32 = 1
            setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            DispatchQueue.global(qos: .userInitiated).async { Self.serve(connection, answer) }
        }
        source.setCancelHandler { close(listener) }
        source.resume()

        let program = Bundle.main.executablePath ?? CommandLine.arguments[0]
        environment = ["GIT_ASKPASS": program, "SSH_ASKPASS": program, "SSH_ASKPASS_REQUIRE": "force", Self.variable: path]
    }

    deinit {
        source.cancel()
        try? FileManager.default.removeItem(at: directory)
    }

    private static func serve(_ connection: Int32, _ answer: @escaping @Sendable (AskPassPrompt) async -> String?) {
        guard let line = readLine(connection), let question = try? JSONDecoder().decode(Question.self, from: line) else { close(connection); return }
        let task = Task {
            let text = await answer(AskPassPrompt(question.text, hint: question.hint))
            if let data = try? JSONEncoder().encode(Answer(text: text)) { send(data, connection) }
            // Ends the read below.
            shutdown(connection, SHUT_RDWR)
        }
        // The program says nothing more, so this returns when it has ended.
        _ = readLine(connection)
        task.cancel()
        Task { await task.value; close(connection) }
    }

    /// To be called first by the app. Asks the running app and exits, if this process was started to ask a question.
    public static func answerIfAsked() {
        guard let path = ProcessInfo.processInfo.environment[variable], CommandLine.arguments.count == 2 else { return }
        let connection = socket(AF_UNIX, SOCK_STREAM, 0)
        let question = Question(text: CommandLine.arguments[1], hint: ProcessInfo.processInfo.environment["SSH_ASKPASS_PROMPT"] ?? "")
        guard connection >= 0, withAddress(path, { connect(connection, $0, $1) }) == 0, let data = try? JSONEncoder().encode(question) else { exit(1) }
        send(data, connection)
        guard let line = readLine(connection), let text = (try? JSONDecoder().decode(Answer.self, from: line))?.text else { exit(1) }
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
        exit(0)
    }

    private static func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { errno = ENAMETOOLONG; return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    /// JSON has no line feed inside, so one ends the message.
    private static func send(_ data: Data, _ connection: Int32) {
        let bytes = Array(data) + [0x0A]
        var offset = 0
        while offset < bytes.count {
            let count = bytes[offset...].withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
            if count > 0 { offset += count } else if errno != EINTR { return }
        }
    }

    private static func readLine(_ connection: Int32) -> Data? {
        var data = Data(), byte: UInt8 = 0
        while data.count < 1 << 16 {
            let count = read(connection, &byte, 1)
            if count == 1 { if byte == 0x0A { return data } else { data.append(byte) } } else if count == 0 || errno != EINTR { return nil }
        }
        return nil
    }
}
