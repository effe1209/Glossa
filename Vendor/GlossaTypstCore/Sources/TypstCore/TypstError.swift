//
//  TypstError.swift
//  TypstCore
//
//  What can go wrong in a call to the core. A document with errors is not one of these:
//  that is a normal `TypstCompileOutput` with diagnostics.
//

import Foundation
import GlossaTypstCore

public enum TypstError: Error, Equatable, Sendable, CustomStringConvertible {
    /// An argument was refused: not a project path, an empty folder, and so on.
    case invalidArgument(String)
    /// A folder could not be opened.
    case io(String)
    /// The call is not allowed now (fonts cannot be added once a world exists).
    case state(String)
    /// A Rust panic was caught at the boundary. The engine and world stay usable.
    case panic(String)
    /// The library and the header it was built against disagree.
    case abiMismatch(library: UInt32, header: UInt32)
    /// The core returned something this wrapper cannot read.
    case malformedReply(String)

    public var description: String {
        switch self {
        case .invalidArgument(let message): "invalid argument: \(message)"
        case .io(let message): "I/O error: \(message)"
        case .state(let message): "not allowed now: \(message)"
        case .panic(let message): "internal error: \(message)"
        case .abiMismatch(let library, let header): "Typst core ABI \(library) does not match the header's \(header)"
        case .malformedReply(let message): "unreadable reply from the Typst core: \(message)"
        }
    }

    /// The error for a non-OK status, or nil for `GT_OK` and `GT_ERR_COMPILE` (which is not an error here).
    init?(status: Int32, message: String) {
        switch status {
        case GT_OK, GT_ERR_COMPILE: return nil
        case GT_ERR_INVALID_ARG: self = .invalidArgument(message)
        case GT_ERR_IO: self = .io(message)
        case GT_ERR_STATE: self = .state(message)
        case GT_ERR_PANIC: self = .panic(message)
        default: self = .malformedReply("status \(status): \(message)")
        }
    }
}
