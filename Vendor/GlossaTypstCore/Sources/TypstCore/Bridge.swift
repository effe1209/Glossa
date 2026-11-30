//
//  Bridge.swift
//  TypstCore
//
//  The only place that touches pointers, lengths and buffers. Everything else in this module
//  sees Swift values.
//

import Foundation
import GlossaTypstCore

/// Passes a string as the UTF-8 pointer and length the C interface takes. The pointer is
/// valid only inside `body`. An empty string gives a length of 0 (the pointer may be nil). The
/// length is a `UInt` because the header's `uintptr_t` imports as one.
@inline(__always)
func withUTF8<R>(_ string: String, _ body: (UnsafePointer<UInt8>?, UInt) throws -> R) rethrows -> R {
    var copy = string
    return try copy.withUTF8 { try body($0.baseAddress, UInt($0.count)) }
}

/// Two strings at once.
func withUTF8<R>(_ a: String, _ b: String, _ body: (UnsafePointer<UInt8>?, UInt, UnsafePointer<UInt8>?, UInt) throws -> R) rethrows -> R {
    try withUTF8(a) { pa, la in try withUTF8(b) { pb, lb in try body(pa, la, pb, lb) } }
}

/// The bytes of a core buffer, copied.
func data(of buffer: GtBuffer) -> Data {
    guard let pointer = buffer.ptr, buffer.len > 0 else { return Data() }
    return Data(bytes: pointer, count: Int(buffer.len))
}

/// The text of a core buffer, copied.
func string(of buffer: GtBuffer) -> String {
    String(decoding: data(of: buffer), as: UTF8.self)
}

/// Reads a `GtResult` and releases it. Throws for any failure; returns the JSON data on success
/// (empty `Data` for calls that return none).
@discardableResult
func take(_ result: GtResult) throws -> Data {
    let status = result.status
    let reply = data(of: result.data)
    let message = string(of: result.error)
    gt_result_free(result)
    if let error = TypstError(status: status, message: message) { throw error }
    return reply
}
