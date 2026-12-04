//
//  TypstRecoveryStore+Shared.swift
//  Glossa
//
//  Where the app keeps its Typst recovery copies: `Recovery/Typst/` in Glossa's folder, below the Markdown
//  copies. A QA run that has its own recovery folder (`RecoveryQA`) uses a `Typst` folder inside it.
//

import Foundation

extension TypstRecoveryStore {
    static let shared: TypstRecoveryStore = {
        #if DEBUG
        if let directory = RecoveryQA.directory {
            return TypstRecoveryStore(directory: directory.appendingPathComponent("Typst", isDirectory: true))
        }
        #endif
        return TypstRecoveryStore(directory: ApplicationSupportPaths.current().recovery.appendingPathComponent("Typst", isDirectory: true))
    }()
}
