//
//  TypstImageInsertion.swift
//  Glossa
//
//  What happens when someone inserts an image or a figure: pick a picture, copy it next to the document, and
//  insert the snippet that points at the copy. The ways it can go are decided here, apart from any window, so
//  they can be tested: the document has no folder yet (it was never saved), the reader cancels, the sandbox
//  does not let the app write next to the document (it then asks the reader to allow that folder, once), the
//  reader says no, the copy fails. The panels and alerts are handed in as closures.
//

import Foundation

@MainActor
struct TypstImageInsertion {
    enum Kind: Equatable {
        case image, figure
    }

    enum Outcome: Equatable {
        case insert(TypstSnippet)
        /// The reader backed out: nothing to say.
        case cancelled
        /// Something went wrong and the reader has been told.
        case failed
    }

    /// A picture to bring in: a file, or the bytes of a picture that has none (pasted).
    enum Item: Equatable {
        case file(URL)
        case data(Data)
    }

    struct Seams {
        /// The picture the reader chooses, or nil if they cancel.
        var pickImage: () -> URL? = { nil }
        /// Asks the reader to allow access to `folder`; the folder they allowed, or nil if they refuse.
        var requestFolderAccess: (_ folder: URL) -> URL?
        /// A message for the reader: a title and what to do.
        var tell: (_ title: String, _ message: String) -> Void
        var importer: (_ source: URL, _ folder: URL) throws -> TypstAssetImporter.Result = {
            try TypstAssetImporter.importImage($0, documentDirectory: $1)
        }
        var dataImporter: (_ data: Data, _ name: String, _ folder: URL) throws -> TypstAssetImporter.Result = {
            try TypstAssetImporter.importImageData($0, name: $1, documentDirectory: $2)
        }
        /// The name a pasted picture is given.
        var pastedName: () -> String = { TypstAssetImporter.pastedImageName() }
    }

    /// Picks a picture and runs the whole thing for the document at `documentURL` (nil for one never saved).
    static func run(_ kind: Kind, documentURL: URL?, seams: Seams) -> Outcome {
        guard let documentURL else { return refuseUnsaved(seams) }
        guard let source = seams.pickImage() else { return .cancelled }
        return insert([.file(source)], kind: kind, documentURL: documentURL, seams: seams)
    }

    /// Brings in pictures that were pasted, and inserts the snippet that points at them.
    static func paste(_ items: [Item], documentURL: URL?, seams: Seams) -> Outcome {
        guard let documentURL else { return refuseUnsaved(seams) }
        return insert(items, kind: .image, documentURL: documentURL, seams: seams)
    }

    private static func refuseUnsaved(_ seams: Seams) -> Outcome {
        seams.tell("Save the document first",
                   "Pictures are copied next to the document, in an assets folder. Save this document, then insert the image.")
        return .failed
    }

    private static func insert(_ items: [Item], kind: Kind, documentURL: URL, seams: Seams) -> Outcome {
        guard !items.isEmpty else { return .cancelled }
        let folder = documentURL.deletingLastPathComponent()

        func bringIn(_ item: Item) throws -> TypstAssetImporter.Result {
            switch item {
            case .file(let url): return try seams.importer(url, folder)
            case .data(let data): return try seams.dataImporter(data, seams.pastedName(), folder)
            }
        }
        func message(_ error: Error) -> String {
            (error as? TypstAssetImporter.ImportError)?.message ?? error.localizedDescription
        }

        var paths: [String] = []
        var askedForFolder = false
        for item in items {
            do {
                paths.append(try bringIn(item).relativePath)
                continue
            } catch let error as TypstAssetImporter.ImportError {
                guard case .notWritable = error else {
                    seams.tell("Couldn’t insert the image", error.message)
                    return .failed
                }
            } catch {
                seams.tell("Couldn’t insert the image", error.localizedDescription)
                return .failed
            }
            // The sandbox lets the app write only where the reader has allowed it: ask for the document's folder, once.
            guard !askedForFolder, let granted = seams.requestFolderAccess(folder) else {
                seams.tell("Couldn’t copy the image",
                           "Without access to the document’s folder the image cannot be copied next to it, and Typst can only use pictures from there.")
                return .failed
            }
            askedForFolder = true
            guard covers(granted, folder) else {
                seams.tell("That is not the document’s folder",
                           "Choose the folder that contains “\(documentURL.lastPathComponent)” to let Glossa copy images next to it.")
                return .failed
            }
            do {
                paths.append(try bringIn(item).relativePath)
            } catch {
                seams.tell("Couldn’t insert the image", message(error))
                return .failed
            }
        }

        if paths.count > 1 { return .insert(TypstSnippets.images(paths: paths)) }
        let path = paths[0]
        return .insert(kind == .image ? TypstSnippets.image(path: path) : TypstSnippets.figure(path: path))
    }

    /// Whether what the reader allowed is `folder` itself or a folder above it.
    static func covers(_ granted: URL, _ folder: URL) -> Bool {
        let allowed = TypstAssetImporter.canonicalComponents(of: granted)
        let needed = TypstAssetImporter.canonicalComponents(of: folder)
        return needed.count >= allowed.count && Array(needed[..<allowed.count]) == allowed
    }
}
