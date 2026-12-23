import Foundation

public struct GitError: LocalizedError, Sendable {
    public let command: String
    public let exitCode: Int32
    public let message: String
    public var errorDescription: String? {
        message.isEmpty ? "\(command) (exit \(exitCode))" : message
    }
}

/// Starts git, or another executable, in a directory. All blocking I/O happens on dispatch threads, never on the caller's thread.
public struct GitRunner: Sendable {
    public let directory: URL
    private let executable: String?
    private let extraEnvironment: [String: String]

    public init(directory: URL, executable: String? = nil, environment: [String: String] = [:]) {
        self.directory = directory
        self.executable = executable
        extraEnvironment = environment
    }

    private static let customPath = Locked<String?>(nil)
    /// Path of git chosen by the user; `nil` or a path which is not executable selects the default.
    public static var gitPath: String? {
        get { customPath.value }
        set { customPath.value = newValue }
    }

    private static var git: String {
        if let path = gitPath, FileManager.default.isExecutableFile(atPath: path) { return path }
        return defaultGit
    }

    public static let defaultGit: String = {
        let candidates = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/git"
    }()

    private static let environment: [String: String] = {
        // A write to a process which has already exited must be an error, not a signal terminating the app.
        signal(SIGPIPE, SIG_IGN)
        var env = ProcessInfo.processInfo.environment
        // Apps started from Finder get a minimal PATH, but hooks and credential helpers expect the usual tools.
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        // There is no terminal to answer in.
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_EDITOR"] = "true"
        env["GIT_SEQUENCE_EDITOR"] = "true"
        env["LC_ALL"] = "en_US.UTF-8"
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_PREFIX"] { env[key] = nil }
        return env
    }()

    @discardableResult
    public func run(_ arguments: [String], input: Data? = nil, readOnly: Bool = false,
                    acceptedExitCodes: Set<Int32> = [0], progress: (@Sendable (String) -> Void)? = nil) async throws -> Data {
        var output = Data()
        for try await chunk in stream(arguments, input: input, readOnly: readOnly, acceptedExitCodes: acceptedExitCodes,
                                      progress: progress) {
            output.append(chunk)
        }
        try Task.checkCancellation()
        return output
    }

    public func text(_ arguments: [String], acceptedExitCodes: Set<Int32> = [0]) async throws -> String {
        let data = try await run(arguments, readOnly: true, acceptedExitCodes: acceptedExitCodes)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    /// Streams standard output. Cancelling the consuming task terminates the process.
    /// - Parameter progress: Receives each line written to standard error, including those overwritten in a terminal.
    public func stream(_ arguments: [String], input: Data? = nil, readOnly: Bool = true,
                       acceptedExitCodes: Set<Int32> = [0],
                       progress: (@Sendable (String) -> Void)? = nil) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable ?? Self.git)
            process.arguments = arguments
            process.currentDirectoryURL = directory
            var env = Self.environment
            // A background status must neither take index.lock nor touch the index, which would trigger the file watcher.
            if readOnly { env["GIT_OPTIONAL_LOCKS"] = "0" }
            env.merge(extraEnvironment) { $1 }
            process.environment = env
            let out = Pipe(), err = Pipe(), stdin = input.map { _ in Pipe() }
            process.standardOutput = out
            process.standardError = err
            process.standardInput = stdin ?? FileHandle.nullDevice

            // Not waitUntilExit(): it can miss the exit, and wait forever, when called on another thread than run().
            let exited = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in exited.signal() }

            let command = (executable.map { ($0 as NSString).lastPathComponent } ?? "git") + " " + arguments.prefix(3).joined(separator: " ")
            do {
                try process.run()
            } catch {
                continuation.finish(throwing: error)
                return
            }
            continuation.onTermination = { reason in
                if case .cancelled = reason, process.isRunning { process.terminate() }
            }

            // Every pipe is drained on its own thread, otherwise git blocks as soon as one of them is full.
            let errorText = Locked(Data())
            let group = DispatchGroup()
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                guard let progress else {
                    errorText.value = err.fileHandleForReading.readDataToEndOfFile()
                    return
                }
                var line = Data(), kept = Data()
                Self.readAll(err.fileHandleForReading) { chunk in
                    for byte in chunk {
                        guard byte == 0x0A || byte == 0x0D else { line.append(byte); continue }
                        progress(String(decoding: line, as: UTF8.self))
                        // Overwritten progress is not part of the error message.
                        if byte == 0x0A { kept.append(line); kept.append(0x0A) }
                        line = Data()
                    }
                }
                errorText.value = kept + line
            }
            if let input, let stdin {
                DispatchQueue.global(qos: .userInitiated).async {
                    try? stdin.fileHandleForWriting.write(contentsOf: input)
                    try? stdin.fileHandleForWriting.close()
                }
            }
            DispatchQueue.global(qos: .userInitiated).async {
                Self.readAll(out.fileHandleForReading) { continuation.yield($0) }
                group.wait()
                exited.wait()
                if acceptedExitCodes.contains(process.terminationStatus) {
                    continuation.finish()
                } else {
                    let message = String(decoding: errorText.value, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.finish(throwing: GitError(command: command, exitCode: process.terminationStatus, message: message))
                }
            }
        }
    }

    private static func readAll(_ handle: FileHandle, _ consume: (Data) -> Void) {
        var buffer = [UInt8](repeating: 0, count: 1 << 17)
        while true {
            let count = read(handle.fileDescriptor, &buffer, buffer.count)
            if count > 0 { consume(Data(buffer[0..<count])) } else if count == 0 || errno != EINTR { return }
        }
    }
}

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
