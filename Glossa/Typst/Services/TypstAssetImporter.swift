//
//  TypstAssetImporter.swift
//  Glossa
//
//  Copies a picture next to the Typst document that uses it: into an `assets` folder beside the file, under a
//  name no other picture there has, and says the path to write in `#image(...)`, relative to the document
//  (Typst reads files relative to the document's folder, so the document and its pictures travel together).
//  A picture that is already in `assets` is used where it is; the same picture inserted twice is one file.
//  Plain file work, no UI: the panels and the sandbox permission live in `TypstImageInsertion`.
//

import Foundation

enum TypstAssetImporter {
    static let folderName = "assets"

    /// What Typst can show with `#image`.
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "svg", "webp", "pdf"]

    enum ImportError: Error, Equatable {
        case notAnImage(String)
        /// The assets folder cannot be made or written to: the sandbox, a read-only volume, a file in the way.
        case notWritable(String)
        case copyFailed(String)

        var message: String {
            switch self {
            case .notAnImage(let name): return "“\(name)” is not an image Typst can show (PNG, JPEG, GIF, SVG, WebP or PDF)."
            case .notWritable: return "The assets folder next to the document cannot be written to."
            case .copyFailed(let reason): return "The image could not be copied: \(reason)"
            }
        }
    }

    struct Result: Equatable {
        /// What goes between the quotes of `#image("…")`.
        let relativePath: String
        /// False when the picture was already there.
        let copied: Bool
    }

    static func isImage(_ url: URL) -> Bool { imageExtensions.contains(url.pathExtension.lowercased()) }

    /// The files among `urls` that are pictures Typst can show (what a drop on the explorer takes; the rest is left alone).
    static func pictures(in urls: [URL]) -> [URL] { urls.filter { $0.isFileURL && isImage($0) } }

    // MARK: Names and paths

    /// `name`, or `name 2`, `name 3`… (before the extension) until `isTaken` says no.
    static func uniqueName(for name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        let url = URL(fileURLWithPath: name)
        let ext = url.pathExtension
        let stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        var number = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
            if !isTaken(candidate) { return candidate }
            number += 1
        }
    }

    /// The components of `url`'s path with links resolved, also for a part that does not exist yet: the longest
    /// existing folder is resolved and what follows it is kept as written. (`resolvingSymlinksInPath` alone leaves
    /// `/private/tmp/x` and `/tmp/x` different while `x` does not exist.)
    static func canonicalComponents(of url: URL, fileManager: FileManager = .default) -> [String] {
        var existing = url.standardizedFileURL
        var tail: [String] = []
        while existing.pathComponents.count > 1, !fileManager.fileExists(atPath: existing.path) {
            tail.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        return existing.resolvingSymlinksInPath().pathComponents + tail
    }

    /// The path of `file` from `directory`, with `..` where it must go up. Links are resolved on both sides
    /// first, so `/tmp` and `/private/tmp` are the same place.
    static func relativePath(of file: URL, from directory: URL) -> String {
        let target = canonicalComponents(of: file)
        let base = canonicalComponents(of: directory)
        var common = 0
        while common < min(target.count, base.count), target[common] == base[common] { common += 1 }
        let ups = Array(repeating: "..", count: base.count - common)
        return (ups + target[common...]).joined(separator: "/")
    }

    /// Whether `file` lies inside `folder`.
    static func isInside(_ file: URL, folder: URL) -> Bool {
        let target = canonicalComponents(of: file)
        let base = canonicalComponents(of: folder)
        return target.count > base.count && Array(target[..<base.count]) == base
    }

    // MARK: Importing

    /// Brings `source` into `documentDirectory/assets` and returns the path to write.
    static func importImage(_ source: URL, documentDirectory: URL, fileManager: FileManager = .default) throws -> Result {
        guard isImage(source) else { throw ImportError.notAnImage(source.lastPathComponent) }
        return try importFile(source, documentDirectory: documentDirectory, fileManager: fileManager)
    }

    /// Brings any file `source` into `documentDirectory/assets` the same way (a data file or bibliography a document reads).
    static func importFile(_ source: URL, documentDirectory: URL, fileManager: FileManager = .default) throws -> Result {
        let assets = documentDirectory.appendingPathComponent(folderName, isDirectory: true)

        // Already among the assets: used where it is.
        if isInside(source, folder: assets) {
            return Result(relativePath: relativePath(of: source, from: documentDirectory), copied: false)
        }

        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: assets.path, isDirectory: &isDirectory), !isDirectory.boolValue {
            throw ImportError.notWritable("a file named \(folderName) is in the way")
        }
        do {
            try fileManager.createDirectory(at: assets, withIntermediateDirectories: true)
        } catch {
            throw ImportError.notWritable(error.localizedDescription)
        }

        // The same picture again is the file already there, not another copy of it.
        let name = source.lastPathComponent
        var candidate = name
        var attempt = 0
        while attempt < 10_000 {
            let destination = assets.appendingPathComponent(candidate)
            if fileManager.fileExists(atPath: destination.path) {
                if fileManager.contentsEqual(atPath: source.path, andPath: destination.path) {
                    return Result(relativePath: "\(folderName)/\(candidate)", copied: false)
                }
                candidate = uniqueName(for: name) { taken in
                    fileManager.fileExists(atPath: assets.appendingPathComponent(taken).path)
                        && !fileManager.contentsEqual(atPath: source.path, andPath: assets.appendingPathComponent(taken).path)
                }
                attempt += 1
                continue
            }
            do {
                try fileManager.copyItem(at: source, to: destination)
                return Result(relativePath: "\(folderName)/\(candidate)", copied: true)
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                // Someone made it between the check and the copy: look again.
                attempt += 1
                continue
            } catch let error as CocoaError where error.code == .fileWriteNoPermission || error.code == .fileWriteVolumeReadOnly {
                throw ImportError.notWritable(error.localizedDescription)
            } catch {
                throw ImportError.copyFailed(error.localizedDescription)
            }
        }
        throw ImportError.copyFailed("no free name for \(name)")
    }

    // MARK: Importing image data (a picture on the clipboard)

    /// The name a pasted picture gets: `Pasted image 20261204153000.png`.
    static func pastedImageName(at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMddHHmmss"
        return "Pasted image \(formatter.string(from: date)).png"
    }

    /// Writes picture `data` into `documentDirectory/assets` as `name` (or `name 2`… if another picture has it) and
    /// returns the path to write. The same bytes again are the file already there.
    static func importImageData(_ data: Data, name: String, documentDirectory: URL,
                                fileManager: FileManager = .default) throws -> Result {
        let assets = documentDirectory.appendingPathComponent(folderName, isDirectory: true)
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: assets.path, isDirectory: &isDirectory), !isDirectory.boolValue {
            throw ImportError.notWritable("a file named \(folderName) is in the way")
        }
        do {
            try fileManager.createDirectory(at: assets, withIntermediateDirectories: true)
        } catch {
            throw ImportError.notWritable(error.localizedDescription)
        }

        var candidate = name
        var attempt = 0
        while attempt < 10_000 {
            let destination = assets.appendingPathComponent(candidate)
            if let existing = fileManager.contents(atPath: destination.path) {
                if existing == data { return Result(relativePath: "\(folderName)/\(candidate)", copied: false) }
                candidate = uniqueName(for: name) { taken in
                    guard let other = fileManager.contents(atPath: assets.appendingPathComponent(taken).path) else { return false }
                    return other != data
                }
                attempt += 1
                continue
            }
            do {
                // Never over a file made in the meantime.
                try data.write(to: destination, options: .withoutOverwriting)
                return Result(relativePath: "\(folderName)/\(candidate)", copied: true)
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                attempt += 1
                continue
            } catch let error as CocoaError where error.code == .fileWriteNoPermission || error.code == .fileWriteVolumeReadOnly {
                throw ImportError.notWritable(error.localizedDescription)
            } catch {
                throw ImportError.copyFailed(error.localizedDescription)
            }
        }
        throw ImportError.copyFailed("no free name for \(name)")
    }
}
