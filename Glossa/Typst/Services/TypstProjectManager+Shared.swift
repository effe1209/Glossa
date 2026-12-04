//
//  TypstProjectManager+Shared.swift
//  Glossa
//
//  The one project manager of the app, remembering projects in the app's preferences.
//

import Foundation

extension TypstProjectManager {
    static let shared = TypstProjectManager(store: TypstWorkspaceStore(storage: AppDefaults.store))
}
