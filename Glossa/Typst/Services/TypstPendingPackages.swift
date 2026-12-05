//
//  TypstPendingPackages.swift
//  Glossa
//
//  Which `@preview` packages a compilation is about to download: the ones the document's sources import that the cache does
//  not hold yet, when downloads are allowed. The compiler does not report a download while it happens, so this is worked
//  out beforehand from the text; it is what the toolbar's "Downloading…" is based on.
//
//  Limits: a package that another package imports is not seen (it is only known once the first one is read), and a path
//  built from pieces is not either. An import inside a comment is skipped when the comment is a whole line.
//

import Foundation

enum TypstPendingPackages {
    /// `@preview/name:1.2.3` as an import or include names it.
    private static let pattern = try! NSRegularExpression(
        pattern: "\\b(?:import|include)\\s+\"@preview/([A-Za-z0-9_-]+):([0-9]+(?:\\.[0-9]+){0,2}[A-Za-z0-9.+-]*)\"")

    /// The `@preview/name:version` specs in `texts` that would be downloaded, each once, in order of appearance.
    static func missing(in texts: [String], environment: TypstPackageEnvironment, fileManager: FileManager = .default) -> [String] {
        guard environment.allowsNetwork, let cache = environment.cacheDirectory else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        for text in texts where text.contains("@preview/") {
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                if line.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("//") { continue }
                let string = String(line) as NSString
                for match in pattern.matches(in: String(line), range: NSRange(location: 0, length: string.length)) {
                    let name = string.substring(with: match.range(at: 1))
                    let version = string.substring(with: match.range(at: 2))
                    let spec = "@preview/\(name):\(version)"
                    guard seen.insert(spec).inserted else { continue }
                    let folder = cache.appendingPathComponent("preview/\(name)/\(version)", isDirectory: true)
                    var isDirectory: ObjCBool = false
                    if fileManager.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue { continue }
                    result.append(spec)
                }
            }
        }
        return result
    }
}
