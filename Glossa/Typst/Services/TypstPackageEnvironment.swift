//
//  TypstPackageEnvironment.swift
//  Glossa
//
//  Where Typst packages (`@preview/...`, `@local/...`) come from for the engine, and whether a missing one may be downloaded.
//  The cache and the user's own packages live in the app's own folders (the sandbox keeps Typst's usual ones out of reach,
//  and a cache shared with another Typst version is a bad neighbor). The only setting is whether downloads are allowed; with
//  them off a package that is in the cache still works and one that is not is reported as missing because of offline mode.
//  Read from `UserDefaults`, so the compiler and the settings pane agree without either knowing the other.
//

import Foundation

struct TypstPackageEnvironment: Equatable, Sendable {
    /// Where downloaded `@preview` packages are kept; nil leaves packages off altogether.
    var cacheDirectory: URL?
    /// The user's own packages: `<folder>/local/<name>/<version>`. Read only.
    var localDirectory: URL?
    var allowsNetwork: Bool

    /// No packages at all (what the engine had before this existed, and what tests that do not care use).
    static let none = TypstPackageEnvironment(cacheDirectory: nil, localDirectory: nil, allowsNetwork: false)

    static let downloadsKey = "glossa.typst.allowPackageDownloads"
    /// Posted when the setting changes: open Typst tabs make their compiler again.
    static let changedNotification = Notification.Name("glossa.typst.packageSettingsChanged")

    /// Whether downloads are allowed: on unless the reader turned them off.
    static func allowsDownloads(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: downloadsKey) == nil ? true : defaults.bool(forKey: downloadsKey)
    }

    /// The folders of the app: the cache under Caches (the system may clear it, and packages come back by download), the user's
    /// own packages under Application Support.
    static func standard(defaults: UserDefaults = .standard, fileManager: FileManager = .default) -> TypstPackageEnvironment {
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        return TypstPackageEnvironment(
            cacheDirectory: caches?.appendingPathComponent("Glossa/typst-packages", isDirectory: true),
            localDirectory: support?.appendingPathComponent("Glossa/Typst/packages", isDirectory: true),
            allowsNetwork: allowsDownloads(in: defaults))
    }

    /// What distinguishes one environment from another for the engine cache.
    var key: String { "\(cacheDirectory?.path ?? "-")|\(localDirectory?.path ?? "-")|\(allowsNetwork)" }
}
