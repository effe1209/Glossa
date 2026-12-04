//
//  TypstFileWatcher.swift
//  Glossa
//
//  Tells a project when something in its folder changed on disk (a file edited in another app, a picture replaced, a
//  file added, renamed or deleted in Finder), so the explorer, the open buffers and the compiler can catch up. It is
//  an FSEvents stream over the folder; events that come close together (an app that saves a file in several steps) are
//  handed over as one batch, `latency` seconds after the last of them. Hidden files and folders (`.git`, `.DS_Store`,
//  the temporary items of a save) are not reported. Paths in a batch are from the project's root with `/` between
//  folders, sorted, each once.
//
//  The folder itself going away (deleted, renamed, its volume unmounted) is `rootGone`. FSEvents may also say it lost
//  track of what changed under a folder (`rescan`): then everything is to be looked at again.
//

import CoreServices
import Foundation

final class TypstFileWatcher: @unchecked Sendable {
    struct Batch: Equatable, Sendable {
        var paths: [String] = []
        var rootGone = false
        var rescan = false
        var isEmpty: Bool { paths.isEmpty && !rootGone && !rescan }
    }

    struct RawEvent: Equatable, Sendable {
        var path: String
        var flags: UInt32
    }

    /// The events of one callback as a batch for the project at `root`.
    static func batch(from events: [RawEvent], root: URL) -> Batch {
        let base = canonicalComponents(root)
        var batch = Batch()
        var seen = Set<String>()
        for event in events {
            if event.flags & UInt32(kFSEventStreamEventFlagRootChanged) != 0 { batch.rootGone = true }
            if event.flags & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 { batch.rescan = true }
            let target = canonicalComponents(URL(fileURLWithPath: event.path))
            guard target.count > base.count, Array(target.prefix(base.count)) == base else { continue }
            let parts = Array(target[base.count...])
            guard !parts.contains(where: { $0.hasPrefix(".") }) else { continue }
            seen.insert(parts.joined(separator: "/"))
        }
        batch.paths = seen.sorted()
        return batch
    }

    // `standardizedFileURL` only: the path of a deleted file cannot be resolved, and the root is resolved by the caller.
    private static func canonicalComponents(_ url: URL) -> [String] {
        url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
    }

    private final class Box {
        let root: URL
        let handler: @Sendable (Batch) -> Void
        init(root: URL, handler: @escaping @Sendable (Batch) -> Void) {
            self.root = root
            self.handler = handler
        }
    }

    private let root: URL
    private let latency: TimeInterval
    private let handler: @Sendable (Batch) -> Void
    private let queue = DispatchQueue(label: "com.pageflow.typst.filewatcher", qos: .utility)
    private let lock = NSLock()
    private var stream: FSEventStreamRef?

    init(root: URL, latency: TimeInterval = 0.2, handler: @escaping @Sendable (Batch) -> Void) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        self.latency = latency
        self.handler = handler
    }

    deinit { stop() }

    var isRunning: Bool { lock.withLock { stream != nil } }

    /// Starts watching. False when the system would not make the stream. Calling it again does nothing.
    @discardableResult
    func start() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if stream != nil { return true }
        let box = Box(root: root, handler: handler)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passRetained(box).toOpaque(), retain: nil,
                                           release: { info in if let info { Unmanaged<Box>.fromOpaque(info).release() } },
                                           copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
        let callback: FSEventStreamCallback = { _, info, count, paths, eventFlags, _ in
            guard let info else { return }
            let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            var events: [RawEvent] = []
            for index in 0..<min(count, list.count) { events.append(RawEvent(path: list[index], flags: eventFlags[index])) }
            let batch = TypstFileWatcher.batch(from: events, root: box.root)
            if !batch.isEmpty { box.handler(batch) }
        }
        guard let made = FSEventStreamCreate(nil, callback, &context, [root.path] as CFArray,
                                             FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return false }
        FSEventStreamSetDispatchQueue(made, queue)
        guard FSEventStreamStart(made) else {
            FSEventStreamInvalidate(made)
            FSEventStreamRelease(made)
            return false
        }
        stream = made
        return true
    }

    /// Stops watching; nothing is reported after this returns.
    func stop() {
        lock.lock()
        let made = stream
        stream = nil
        lock.unlock()
        guard let made else { return }
        FSEventStreamStop(made)
        FSEventStreamInvalidate(made)
        FSEventStreamRelease(made)
        // A callback already running on the queue finishes before this returns.
        queue.sync {}
    }
}
