//
//  TypstPasteboardImage.swift
//  Glossa
//
//  What a paste carries that is a picture: image files copied in Finder, or the picture itself (a screenshot, an image
//  copied from a browser or a design app) as PNG bytes. A paste that also carries text is the text's (a spreadsheet
//  range comes with a picture of itself), and nothing else is touched: the editor pastes as usual when this says nil.
//

import AppKit
import UniformTypeIdentifiers

enum TypstPasteboardImage {
    enum Content: Equatable {
        /// Picture files Typst can show, as copied in Finder.
        case files([URL])
        /// A picture with no file behind it, as PNG.
        case data(Data)
    }

    static func content(in pasteboard: NSPasteboard) -> Content? {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        // Files that are all pictures; a mix with other files is not a paste of pictures.
        if !urls.isEmpty {
            return urls.allSatisfy(TypstAssetImporter.isImage) ? .files(urls) : nil
        }
        // Text on the pasteboard wins over a picture that came with it.
        if let text = pasteboard.string(forType: .string), !text.isEmpty { return nil }
        return imageData(in: pasteboard).map(Content.data)
    }

    /// The picture on the pasteboard as PNG: PNG as it is, TIFF and other image formats re-encoded.
    static func imageData(in pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png), !png.isEmpty { return png }
        if let tiff = pasteboard.data(forType: .tiff), let png = png(from: NSBitmapImageRep(data: tiff)) { return png }
        for type in pasteboard.types ?? [] where type != .png && type != .tiff {
            guard UTType(type.rawValue)?.conforms(to: .image) == true,
                  let data = pasteboard.data(forType: type), !data.isEmpty,
                  let png = png(from: NSBitmapImageRep(data: data)) else { continue }
            return png
        }
        return nil
    }

    private static func png(from rep: NSBitmapImageRep?) -> Data? {
        rep?.representation(using: .png, properties: [:])
    }
}
