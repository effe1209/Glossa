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

    struct Seams {
        /// The picture the reader chooses, or nil if they cancel.
        var pickImage: () -> URL?
        /// Asks the reader to allow access to `folder`; the folder they allowed, or nil if they refuse.
        var requestFolderAccess: (_ folder: URL) -> URL?
        /// A message for the reader: a title and what to do.
        var tell: (_ title: String, _ message: String) -> Void
        var importer: (_ source: URL, _ folder: URL) throws -> TypstAssetImporter.Result = {
            try TypstAssetImporter.importImage($0, documentDirectory: $1)
        }
    }

    /// Runs the whole thing for the document at `documentURL` (nil for one never saved).
    static func run(_ kind: Kind, documentURL: URL?, seams: Seams) -> Outcome {
        guard let documentURL else {
            seams.tell("Save the document first",
                       "Pictures are copied next to the document, in an assets folder. Save this document, then insert the image.")
            return .failed
        }
        guard let source = seams.pickImage() else { return .cancelled }
        let folder = documentURL.deletingLastPathComponent()

        func finish(_ result: TypstAssetImporter.Result) -> Outcome {
            .insert(kind == .image ? TypstSnippets.image(path: result.relativePath) : TypstSnippets.figure(path: result.relativePath))
        }

        do {
            return finish(try seams.importer(source, folder))
        } catch let error as TypstAssetImporter.ImportError {
            guard case .notWritable = error else {
                seams.tell("Couldn’t insert the image", error.message)
                return .failed
            }
            // The sandbox lets the app write only where the reader has allowed it: ask for the document's folder.
            guard let granted = seams.requestFolderAccess(folder) else {
                seams.tell("Couldn’t copy the image",
                           "Without access to the document’s folder the image cannot be copied next to it, and Typst can only use pictures from there.")
                return .failed
            }
            guard covers(granted, folder) else {
                seams.tell("That is not the document’s folder",
                           "Choose the folder that contains “\(documentURL.lastPathComponent)” to let Glossa copy images next to it.")
                return .failed
            }
            do {
                return finish(try seams.importer(source, folder))
            } catch let retryError as TypstAssetImporter.ImportError {
                seams.tell("Couldn’t insert the image", retryError.message)
                return .failed
            } catch {
                seams.tell("Couldn’t insert the image", error.localizedDescription)
                return .failed
            }
        } catch {
            seams.tell("Couldn’t insert the image", error.localizedDescription)
            return .failed
        }
    }

    /// Whether what the reader allowed is `folder` itself or a folder above it.
    static func covers(_ granted: URL, _ folder: URL) -> Bool {
        let allowed = granted.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let needed = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return needed.count >= allowed.count && Array(needed[..<allowed.count]) == allowed
    }
}
