//
//  TypstFolderOpening.swift
//  Glossa
//
//  What happens when a folder is opened as a Typst project (File ▸ Open Folder…, a folder dropped on a window, a folder
//  sent by Finder): the folder becomes a project (or is found to be one already, and its tab is brought forward), the
//  main file is found, and the reader is asked only when it cannot be told, which of several documents it is. The main
//  file opens in a tab, and the project is tied to that tab until the tab closes. The tab, the choice and the
//  messages are handed in, so the ways it can go can be tested.
//

import Foundation

@MainActor
enum TypstFolderOpening {
    struct Seams {
        /// Opens the file in a tab (or finds the tab that has it); the tab, or nil if it could not be opened.
        var openFile: (URL) -> UUID?
        /// Brings forward the tab that shows an already open project; whether there was one.
        var activate: (TypstProject) -> Bool
        /// Asks the reader which of these is the main file (paths from the root); nil if they cancel.
        var chooseMainFile: (_ folderName: String, _ candidates: [String]) -> String?
        /// A message for the reader.
        var tell: (String) -> Void
    }

    enum Outcome: Equatable {
        /// The main file is open in this tab, and the project is tied to it.
        case opened(UUID)
        /// The project was already open, and its tab is in front.
        case activated
        /// The reader backed out.
        case cancelled
        /// Something went wrong and the reader has been told.
        case failed
    }

    static func run(folder url: URL, manager: TypstProjectManager, owner: AnyObject, seams: Seams) -> Outcome {
        let project: TypstProject
        switch manager.open(folder: url) {
        case .failed(let failure):
            let name = url.lastPathComponent
            seams.tell(failure == .notAFolder ? "“\(name)” is not a folder." : "Glossa can’t read the folder “\(name)”.")
            return .failed
        case .alreadyOpen(let existing):
            if seams.activate(existing) { return .activated }
            project = existing   // open, but shown nowhere: show it again
        case .opened(let new):
            project = new
        }

        switch project.mainFile {
        case .resolved:
            break
        case .choose(let candidates):
            guard let chosen = seams.chooseMainFile(project.folder.lastPathComponent, candidates),
                  manager.setMainFile(chosen, for: project) else {
                manager.close(project)
                return .cancelled
            }
        case .none:
            seams.tell("There is no Typst file in “\(project.folder.lastPathComponent)”.")
            manager.close(project)
            return .failed
        }

        guard let mainURL = project.mainFileURL, let tab = seams.openFile(mainURL) else {
            seams.tell("Couldn’t open the main file of “\(project.folder.lastPathComponent)”.")
            manager.close(project)
            return .failed
        }
        manager.attach(project, owner: owner, tabID: tab)
        return .opened(tab)
    }
}
