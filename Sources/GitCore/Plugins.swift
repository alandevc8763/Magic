import Foundation

/// A directory with a `plugin.json` and an executable of any kind.
///
/// The context is passed in the environment, never as part of a command line, so that no path or branch name can be
/// interpreted by a shell.
public struct Plugin: Sendable, Identifiable, Equatable {
    public enum Context: String, Codable, Sendable { case repository, commit, file }

    public struct Manifest: Codable, Sendable, Equatable {
        public var name: String
        public var description: String?
        /// Where the menu item is shown.
        public var context: Context
        /// File name inside the directory of the plugin.
        public var executable: String
        public var confirm: Bool?
    }

    public let directory: URL
    public let manifest: Manifest
    public var id: String { directory.lastPathComponent }

    public struct Input: Sendable {
        public var branch: String?
        public var commit: ObjectID?
        public var files: [String] = []
        public init(branch: String? = nil, commit: ObjectID? = nil, files: [String] = []) {
            self.branch = branch
            self.commit = commit
            self.files = files
        }
    }

    /// Returns the plugins, and a message for each directory which does not contain a valid one.
    public static func load(from directory: URL) -> (plugins: [Plugin], problems: [String]) {
        var plugins: [Plugin] = [], problems: [String] = []
        let entries = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                    options: .skipsHiddenFiles)) ?? []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where entry.hasDirectoryPath {
            do {
                let data = try Data(contentsOf: entry.appendingPathComponent("plugin.json"))
                let plugin = Plugin(directory: entry, manifest: try JSONDecoder().decode(Manifest.self, from: data))
                guard !plugin.manifest.executable.contains("/"),
                      FileManager.default.isExecutableFile(atPath: plugin.executable.path) else {
                    problems.append(L("\(entry.lastPathComponent): executable “\(plugin.manifest.executable)” not found"))
                    continue
                }
                plugins.append(plugin)
            } catch {
                problems.append(L("\(entry.lastPathComponent): plugin.json cannot be read"))
            }
        }
        return (plugins, problems)
    }

    public var executable: URL { directory.appendingPathComponent(manifest.executable) }

    /// Returns the output of the plugin.
    public func run(in repository: URL, input: Input) async throws -> String {
        let runner = GitRunner(directory: repository, executable: executable.path, environment: [
            "MAGIC_REPOSITORY": repository.path,
            "MAGIC_BRANCH": input.branch ?? "",
            "MAGIC_COMMIT": input.commit?.description ?? "",
            // One path per line.
            "MAGIC_FILES": input.files.joined(separator: "\n"),
            "MAGIC_PLUGIN": directory.path,
        ])
        return String(decoding: try await runner.run([]), as: UTF8.self)
    }

    /// Creates a working plugin to start from.
    public static func createTemplate(in directory: URL) throws -> URL {
        var target = directory.appendingPathComponent("my-plugin"), number = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = directory.appendingPathComponent("my-plugin-\(number)")
            number += 1
        }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let manifest = """
        {
          "name": "\(L("Commits by Author"))",
          "description": "\(L("Counts the commits of each author. The context can be repository, commit or file."))",
          "context": "repository",
          "executable": "run.sh",
          "confirm": false
        }

        """
        let script = """
        #!/bin/bash
        # Environment: MAGIC_REPOSITORY, MAGIC_BRANCH, MAGIC_COMMIT, MAGIC_FILES (one path per line), MAGIC_PLUGIN
        # Runs in the root of the repository. The output is shown in a window, an exit code other than 0 is a failure.
        git shortlog --summary --numbered HEAD

        """
        try Data(manifest.utf8).write(to: target.appendingPathComponent("plugin.json"))
        let executable = target.appendingPathComponent("run.sh")
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return target
    }
}
