//
//  TypstEngine.swift
//  TypstCore
//
//  The settings and shared state for every project being compiled: the fonts, built once, and
//  where packages come from. One engine serves any number of worlds (`TypstWorld`).
//
//  Thread safety: every call may be made from any thread, but none should be made on the main
//  thread for long: building the fonts and compiling take real time. Calls on one world are
//  serialized by the core; different worlds compile in parallel.
//

import Foundation
import GlossaTypstCore

public struct TypstEngineConfig: Sendable {
    /// Folders of fonts to add, in priority order: the first wins when two fonts match equally,
    /// and the fonts built into the core come after all of them.
    public var fontDirectories: [URL]
    /// Where downloaded `@preview` packages are kept. Required if packages are to work at all.
    public var packageCacheDirectory: URL?
    /// The user's own packages (`@local/...`). Read only.
    public var localPackagesDirectory: URL?
    /// Whether a `@preview` package that is not in the cache may be downloaded.
    public var allowsNetwork: Bool

    public init(
        fontDirectories: [URL] = [],
        packageCacheDirectory: URL? = nil,
        localPackagesDirectory: URL? = nil,
        allowsNetwork: Bool = false
    ) {
        self.fontDirectories = fontDirectories
        self.packageCacheDirectory = packageCacheDirectory
        self.localPackagesDirectory = localPackagesDirectory
        self.allowsNetwork = allowsNetwork
    }
}

/// What the library was built from.
public enum TypstCore {
    /// The Typst version compiled in.
    public static var typstVersion: String {
        String(cString: gt_typst_version())
    }

    /// The version of the interface between this wrapper and the Rust library.
    public static var abiVersion: UInt32 { gt_abi_version() }
}

public final class TypstEngine: @unchecked Sendable {
    // A raw handle owned by this object and freed in `deinit`; worlds keep the engine alive.
    let handle: OpaquePointer

    /// Creates the engine and scans the font folders. **This reads every font file once**
    /// (about a second for a Mac's system fonts): call it off the main thread.
    public init(config: TypstEngineConfig = TypstEngineConfig()) throws {
        let header = UInt32(GT_ABI_VERSION)
        guard TypstCore.abiVersion == header else {
            throw TypstError.abiMismatch(library: TypstCore.abiVersion, header: header)
        }
        if config.packageCacheDirectory == nil, config.localPackagesDirectory != nil || config.allowsNetwork {
            throw TypstError.invalidArgument("packages need a cache folder")
        }
        guard let handle = gt_engine_new() else {
            throw TypstError.panic("the engine could not be created")
        }
        do {
            for folder in config.fontDirectories {
                try take(withUTF8(folder.path) { gt_engine_add_font_dir(handle, $0, $1) })
            }
            if let cache = config.packageCacheDirectory {
                let local = config.localPackagesDirectory?.path ?? ""
                try take(withUTF8(cache.path, local) { c, cl, l, ll in
                    gt_engine_set_packages(handle, c, cl, l, ll, config.allowsNetwork)
                })
            }
        } catch {
            gt_engine_free(handle)
            throw error
        }
        self.handle = handle
    }

    deinit {
        gt_engine_free(handle)
    }

    /// How many font faces the engine has. Asking freezes the set: fonts cannot be added after.
    public var fontCount: Int {
        Int(gt_engine_font_count(handle))
    }

    /// A world over the project folder `root`, whose main file is `main` (a path inside it; it may
    /// exist only as an overlay).
    public func makeWorld(root: URL, main: String) throws -> TypstWorld {
        var world: OpaquePointer?
        try take(withUTF8(root.path, main) { r, rl, m, ml in
            gt_world_new(handle, r, rl, m, ml, &world)
        })
        guard let world else { throw TypstError.malformedReply("no world was returned") }
        return TypstWorld(engine: self, handle: world)
    }

    /// Trims the compiler's memoization cache. Call it after a compilation; with 0 it drops
    /// everything, for when memory is short. `maxAge` counts compilations a result may go unused.
    public static func evict(maxAge: Int) {
        gt_evict(UInt32(clamping: max(0, maxAge)))
    }
}
