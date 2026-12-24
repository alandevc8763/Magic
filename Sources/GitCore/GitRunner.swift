import Foundation

public struct GitError: LocalizedError, Sendable {
    public let command: String
    public let exitCode: Int32
    public let message: String
    public var errorDescription: String? {
        message.isEmpty ? "\(command) (exit \(exitCode))" : message
    }

    /// Whether the remote wants to know who is asking, or is a server not known yet: something only the user can solve.
    public var needsSignIn: Bool {
        ["could not read Username", "could not read Password", "Authentication failed", "Permission denied", "Host key verification failed",
         "terminal prompts disabled", "unable to read askpass"].contains { message.localizedCaseInsensitiveContains($0) }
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

    func adding(_ environment: [String: String]) -> GitRunner {
        GitRunner(directory: directory, executable: executable, environment: extraEnvironment.merging(environment) { $1 })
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

    /// Cancelling terminates the process, and returns when it has ended: until then it can hold a lock.
    /// - Parameter silenceLimit: Seconds without any output after which the process is terminated. Only for commands which report progress.
    @discardableResult
    public func run(_ arguments: [String], input: Data? = nil, readOnly: Bool = false, acceptedExitCodes: Set<Int32> = [0],
                    silenceLimit: Double? = nil, progress: (@Sendable (String) -> Void)? = nil) async throws -> Data {
        try Task.checkCancellation()
        var output = Data()
        let (stream, running, process) = start(arguments, input: input, readOnly: readOnly, acceptedExitCodes: acceptedExitCodes,
                                      silenceLimit: silenceLimit, progress: progress)
        for try await chunk in stream { output.append(chunk) }
        if Task.isCancelled {
            await withCheckedContinuation { done in running.notify(queue: .global()) { done.resume() } }
            await Self.waitForGroup(process.value)
            throw CancellationError()
        }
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
        start(arguments, input: input, readOnly: readOnly, acceptedExitCodes: acceptedExitCodes, silenceLimit: nil, progress: progress).stream
    }

    /// Git can end before the git it has started for each remote, which still holds locks then.
    private static func waitForGroup(_ id: pid_t) async {
        guard id > 0 else { return }
        for attempt in 0..<300 {
            guard kill(-id, 0) == 0 else { return }
            if attempt == 250 { kill(-id, SIGKILL) }
            // Also after being cancelled, when Task.sleep returns at once.
            await withCheckedContinuation { done in DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { done.resume() } }
        }
    }

    /// Also ends the programs started by git, such as ssh, which can wait for a server on their own.
    private static func stop(_ process: Process) {
        func send(_ signal: Int32) {
            guard process.isRunning else { return }
            let id = process.processIdentifier
            kill(getpgid(id) == id ? -id : id, signal)
        }
        let directory = process.currentDirectoryURL
        DispatchQueue.global().async {
            // Git leaves a lock behind if it ends right after creating it, and nothing can be fetched any more then.
            // So it is paused to look for locks, and goes on until it has none. A lock of another program only delays this.
            for _ in 0..<150 {
                send(SIGSTOP)
                usleep(2000)
                guard let directory, hasLocks(directory) else { break }
                send(SIGCONT)
                usleep(10_000)
            }
            send(SIGTERM)
            send(SIGCONT)
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { send(SIGKILL) }
        }
    }

    private static func hasLocks(_ directory: URL) -> Bool {
        func target(_ file: URL, relativeTo base: URL, dropping prefix: String = "") -> URL? {
            guard let text = try? String(contentsOf: file, encoding: .utf8), text.hasPrefix(prefix) else { return nil }
            return URL(fileURLWithPath: text.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: base)
        }
        let dotGit = directory.appendingPathComponent(".git")
        var folders = [target(dotGit, relativeTo: directory, dropping: "gitdir: ") ?? dotGit]
        // A linked worktree has its refs in the main repository.
        if let common = target(folders[0].appendingPathComponent("commondir"), relativeTo: folders[0]) { folders.append(common) }
        for folder in folders {
            guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in files {
                if file.pathExtension == "lock" { return true }
                if file.lastPathComponent == "objects" { files.skipDescendants() }
            }
        }
        return false
    }

    /// - Returns: The output, a group which is empty when the process has ended, and the process group if it has its own.
    private func start(_ arguments: [String], input: Data?, readOnly: Bool, acceptedExitCodes: Set<Int32>, silenceLimit: Double?,
                       progress: (@Sendable (String) -> Void)?) -> (stream: AsyncThrowingStream<Data, Error>, running: DispatchGroup, group: Locked<pid_t>) {
        let running = DispatchGroup(), started = Locked<pid_t>(0)
        let stream = AsyncThrowingStream<Data, Error> { continuation in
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
            running.enter()
            process.terminationHandler = { _ in exited.signal(); running.leave() }

            let command = (executable.map { ($0 as NSString).lastPathComponent } ?? "git") + " " + arguments.prefix(3).joined(separator: " ")
            do {
                try process.run()
            } catch {
                running.leave()
                continuation.finish(throwing: error)
                return
            }
            let id = process.processIdentifier
            if getpgid(id) == id { started.value = id }
            continuation.onTermination = { reason in
                if case .cancelled = reason { Self.stop(process) }
            }

            let lastOutput = Locked(DispatchTime.now()), wasSilent = Locked(false)
            func watch(_ limit: Double) {
                DispatchQueue.global().asyncAfter(deadline: lastOutput.value + limit) {
                    guard process.isRunning else { return }
                    if DispatchTime.now() >= lastOutput.value + limit { wasSilent.value = true; Self.stop(process) } else { watch(limit) }
                }
            }
            if let silenceLimit { watch(silenceLimit) }

            // Every pipe is drained on its own thread, otherwise git blocks as soon as one of them is full.
            let errorText = Locked(Data())
            let group = DispatchGroup()
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                guard progress != nil || silenceLimit != nil else {
                    errorText.value = err.fileHandleForReading.readDataToEndOfFile()
                    return
                }
                var line = Data(), kept = Data()
                Self.readAll(err.fileHandleForReading) { chunk in
                    lastOutput.value = .now()
                    for byte in chunk {
                        guard byte == 0x0A || byte == 0x0D else { line.append(byte); continue }
                        progress?(String(decoding: line, as: UTF8.self))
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
                Self.readAll(out.fileHandleForReading) { lastOutput.value = .now(); continuation.yield($0) }
                group.wait()
                exited.wait()
                if wasSilent.value, let silenceLimit {
                    continuation.finish(throwing: GitError(command: command, exitCode: process.terminationStatus,
                                                           message: L("The remote did not answer for \(Int(silenceLimit)) seconds.")))
                } else if acceptedExitCodes.contains(process.terminationStatus) {
                    continuation.finish()
                } else {
                    let message = String(decoding: errorText.value, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.finish(throwing: GitError(command: command, exitCode: process.terminationStatus, message: message))
                }
            }
        }
        return (stream, running, started)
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
