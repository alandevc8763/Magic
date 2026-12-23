import CoreServices
import Foundation

/// Reports changes below the given directories, coalesced by FSEvents.
final class FileWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: () -> Void

    init(directories: [URL], onChange: @escaping () -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info else { return }
            let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            if paths.contains(where: FileWatcher.isRelevant) {
                Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue().onChange()
            }
        }
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
        stream = FSEventStreamCreate(nil, callback, &context, Array(Set(directories.map(\.path))) as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4, FSEventStreamCreateFlags(flags))
        guard let stream else { return }
        // The main queue also serialises the callback with deinit.
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    /// Git writes these on nearly every command, including the ones started by a refresh.
    private static func isRelevant(_ path: String) -> Bool {
        guard let range = path.range(of: "/.git/") else { return true }
        let inside = path[range.upperBound...]
        return !(inside.hasSuffix(".lock") || inside.hasPrefix("objects/") || inside.hasPrefix("logs/")
                 || inside.hasPrefix("fsmonitor--daemon"))
    }
}
