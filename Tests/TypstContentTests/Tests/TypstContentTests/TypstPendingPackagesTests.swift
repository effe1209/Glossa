import Foundation
import XCTest
@testable import TypstContent

/// Which packages a compilation is about to fetch, worked out from the text.
final class TypstPendingPackagesTests: XCTestCase {
    private let fm = FileManager.default
    private var cache: URL!

    override func setUpWithError() throws {
        cache = fm.temporaryDirectory.appendingPathComponent("glossa-pend-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
    }

    override func tearDown() { try? fm.removeItem(at: cache) }

    private func env(network: Bool = true, cache: URL? = nil) -> TypstPackageEnvironment {
        TypstPackageEnvironment(cacheDirectory: cache ?? self.cache, localDirectory: nil, allowsNetwork: network)
    }

    private func keep(_ name: String, _ version: String) throws {
        try fm.createDirectory(at: cache.appendingPathComponent("preview/\(name)/\(version)"), withIntermediateDirectories: true)
    }

    func testAPackageNotInTheCacheIsPending() {
        XCTAssertEqual(TypstPendingPackages.missing(in: ["#import \"@preview/oxifmt:0.2.1\": strfmt"], environment: env()),
                       ["@preview/oxifmt:0.2.1"])
    }

    func testAPackageInTheCacheIsNot() throws {
        try keep("oxifmt", "0.2.1")
        XCTAssertEqual(TypstPendingPackages.missing(in: ["#import \"@preview/oxifmt:0.2.1\""], environment: env()), [])
    }

    func testAnotherVersionIsAnotherPackage() throws {
        try keep("oxifmt", "0.2.0")
        XCTAssertEqual(TypstPendingPackages.missing(in: ["#import \"@preview/oxifmt:0.2.1\""], environment: env()), ["@preview/oxifmt:0.2.1"])
    }

    func testNothingIsPendingWhenDownloadsAreOffOrThereIsNoCache() {
        let text = "#import \"@preview/oxifmt:0.2.1\""
        XCTAssertEqual(TypstPendingPackages.missing(in: [text], environment: env(network: false)), [])
        XCTAssertEqual(TypstPendingPackages.missing(in: [text], environment: .none), [])
    }

    func testIncludesCountAndEachPackageIsListedOnceInOrder() {
        let a = "#import \"@preview/zed:1.0.0\"\n#include \"@preview/alpha:2.0.0\""
        let b = "#import \"@preview/zed:1.0.0\"\n#import \"@preview/mid:0.1\": *"
        XCTAssertEqual(TypstPendingPackages.missing(in: [a, b], environment: env()),
                       ["@preview/zed:1.0.0", "@preview/alpha:2.0.0", "@preview/mid:0.1"])
    }

    func testOnlyImportsOfThePreviewNamespaceCount() {
        let text = "#import \"@local/mine:1.0.0\"\n#image(\"@preview/x:1.0.0\")\n#import \"lib.typ\"\n#import \"@preview/ok:1.0.0\""
        XCTAssertEqual(TypstPendingPackages.missing(in: [text], environment: env()), ["@preview/ok:1.0.0"])
    }

    func testAWholeLineCommentIsSkipped() {
        let text = "// #import \"@preview/old:1.0.0\"\n   \t// #import \"@preview/old2:1.0.0\"\n#import \"@preview/new:1.0.0\""
        XCTAssertEqual(TypstPendingPackages.missing(in: [text], environment: env()), ["@preview/new:1.0.0"])
    }

    func testTextWithoutPackagesIsNothing() {
        XCTAssertEqual(TypstPendingPackages.missing(in: ["= Title\nplain", ""], environment: env()), [])
        XCTAssertEqual(TypstPendingPackages.missing(in: [], environment: env()), [])
    }
}
