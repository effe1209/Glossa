//
//  TypstPackageCacheModel.swift
//  Glossa
//
//  What the settings pane shows of the package cache: the packages kept and how much room they take. The folder is read off
//  the main thread (a cache can hold many files). Taking packages away tells open tabs to compile again, so a document that
//  needed one fetches it again (or says it is missing) at once.
//

import Foundation
import Observation

@MainActor
@Observable
final class TypstPackageCacheModel {
    private(set) var entries: [TypstPackageCache.Entry] = []
    private(set) var totalBytes: Int64 = 0
    private(set) var isLoading = false

    let cache: TypstPackageCache?
    /// Where the reader's own packages go; made when asked for.
    let localFolder: URL?

    init(environment: TypstPackageEnvironment = .standard()) {
        cache = environment.cacheDirectory.map { TypstPackageCache(root: $0) }
        localFolder = environment.localDirectory
    }

    func reload() async {
        guard let cache else { return }
        isLoading = true
        let result = await Task.detached(priority: .userInitiated) { (cache.entries(), cache.totalBytes()) }.value
        entries = result.0
        totalBytes = result.1
        isLoading = false
    }

    func remove(_ entry: TypstPackageCache.Entry) async {
        guard let cache else { return }
        await Task.detached(priority: .userInitiated) { cache.remove(entry) }.value
        await reload()
        NotificationCenter.default.post(name: TypstPackageEnvironment.changedNotification, object: nil)
    }

    func clear() async {
        guard let cache else { return }
        await Task.detached(priority: .userInitiated) { cache.clear() }.value
        await reload()
        NotificationCenter.default.post(name: TypstPackageEnvironment.changedNotification, object: nil)
    }

    /// The local packages folder, made if it is not there yet, so that Finder can show it.
    func localFolderToShow() -> URL? {
        guard let localFolder else { return nil }
        try? FileManager.default.createDirectory(at: localFolder.appendingPathComponent("local", isDirectory: true), withIntermediateDirectories: true)
        return localFolder
    }
}
