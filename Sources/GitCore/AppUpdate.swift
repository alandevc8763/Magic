import CryptoKit
import Foundation

/// "0.2.0" or "v0.2.0"; missing parts count as 0.
public struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    private let parts: [Int]
    public let description: String

    public init?(_ text: String) {
        let plain = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let fields = plain.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = fields.compactMap { $0.allSatisfy(\.isNumber) ? Int($0) : nil }
        guard !numbers.isEmpty, numbers.count == fields.count, numbers.count <= 4 else { return nil }
        parts = numbers + Array(repeating: 0, count: 4 - numbers.count)
        description = plain
    }

    public static func == (a: Self, b: Self) -> Bool { a.parts == b.parts }
    public static func < (a: Self, b: Self) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
}

public struct AppRelease: Equatable, Sendable {
    public let version: AppVersion
    public let page: URL
    let archive: URL
    /// Lowercase hexadecimal digits.
    let sha256: String
}

public enum UpdateError: LocalizedError, Equatable {
    case server(Int), noArchive, damaged, wrongApp, systemTooOld(String), cannotReplace(String)

    public var errorDescription: String? {
        switch self {
        case .server(let status): return L("The update server answered with status \(status).")
        case .noArchive: return L("The release has no app to download.")
        case .damaged: return L("The downloaded update is damaged.")
        case .wrongApp: return L("The downloaded update is not the expected app.")
        case .systemTooOld(let version): return L("The update needs macOS \(version) or newer.")
        case .cannotReplace(let reason): return L("The app could not be replaced: \(reason)")
        }
    }
}

/// Finds, downloads and installs a new version of the app.
public struct AppUpdater: Sendable {
    public let feed: URL
    /// The installed app.
    public let app: URL
    let bundleID: String
    public let version: AppVersion

    /// - Parameter feed: Describes the latest release in the format of GitHub.
    public init?(feed: URL, app: URL) {
        guard let info = Self.info(of: app), let id = info["CFBundleIdentifier"] as? String,
              let version = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init) else { return nil }
        self.feed = feed
        self.app = app
        bundleID = id
        self.version = version
    }

    /// Not through Bundle, which remembers the content of a replaced app.
    private static func info(of app: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    /// The latest release if it is newer than the installed app.
    public func newRelease() async throws -> AppRelease? {
        struct Release: Decodable {
            struct Asset: Decodable { let name: String, browser_download_url: URL, digest: String? }
            let tag_name: String, html_url: URL, assets: [Asset]
        }
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        // There is no release yet.
        if status == 404 { return nil }
        guard status == 200 else { throw UpdateError.server(status) }
        let latest = try JSONDecoder().decode(Release.self, from: data)
        guard let found = AppVersion(latest.tag_name), found > version else { return nil }
        guard let asset = latest.assets.first(where: { $0.name.hasSuffix(".zip") }), let digest = asset.digest, digest.hasPrefix("sha256:"),
              asset.browser_download_url.scheme == "https" || asset.browser_download_url.scheme == feed.scheme else { throw UpdateError.noArchive }
        return AppRelease(version: found, page: latest.html_url, archive: asset.browser_download_url, sha256: String(digest.dropFirst(7)).lowercased())
    }

    /// Downloads and checks the release. Returns the new app, on the same volume as the installed one.
    public func prepare(_ release: AppRelease) async throws -> URL {
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        do {
            let (download, response) = try await URLSession.shared.download(from: release.archive)
            defer { try? FileManager.default.removeItem(at: download) }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            guard status == 200 else { throw UpdateError.server(status) }
            let hash = SHA256.hash(data: try Data(contentsOf: download, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
            guard hash == release.sha256 else { throw UpdateError.damaged }

            func run(_ tool: String, _ arguments: [String]) async throws {
                do { try await GitRunner(directory: folder, executable: tool).run(arguments) }
                catch is CancellationError { throw CancellationError() }
                catch { throw UpdateError.damaged }
            }
            try await run("/usr/bin/ditto", ["-x", "-k", download.path, folder.path])
            let apps = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "app" }
            guard apps.count == 1, let info = Self.info(of: apps[0]) else { throw UpdateError.damaged }
            guard info["CFBundleIdentifier"] as? String == bundleID,
                  (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init) == release.version else { throw UpdateError.wrongApp }
            try await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", apps[0].path])
            if let needed = info["LSMinimumSystemVersion"] as? String, let minimum = AppVersion(needed) {
                let system = ProcessInfo.processInfo.operatingSystemVersion
                guard let current = AppVersion("\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"), current >= minimum else {
                    throw UpdateError.systemTooOld(needed)
                }
            }
            return apps[0]
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// Exchanges the installed app with the prepared one in a single step: at no time is there no app, or half of one.
    public func install(_ prepared: URL) throws {
        guard renamex_np(prepared.path, app.path, UInt32(RENAME_SWAP)) == 0 else {
            throw UpdateError.cannotReplace(String(cString: strerror(errno)))
        }
        // The old version is there now.
        try? FileManager.default.removeItem(at: prepared.deletingLastPathComponent())
    }
}
