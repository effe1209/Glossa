import Foundation
import XCTest
import TypstCore
@testable import TypstContent

/// Where packages come from for the app's engine, and what the download setting does.
final class TypstPackageEnvironmentTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!
    private var root: URL!
    private var cache: URL!
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("glossa-pkg-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("project", isDirectory: true)
        cache = base.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        suite = "glossa-pkg-test-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        try? fm.removeItem(at: base)
        defaults.removePersistentDomain(forName: suite)
    }

    private func environment(network: Bool) -> TypstPackageEnvironment {
        TypstPackageEnvironment(cacheDirectory: cache, localDirectory: base.appendingPathComponent("local"), allowsNetwork: network)
    }

    private func put(_ package: String, version: String, in namespace: URL) throws {
        let folder = namespace.appendingPathComponent("\(package)/\(version)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("[package]\nname = \"\(package)\"\nversion = \"\(version)\"\nentrypoint = \"lib.typ\"\n".utf8).write(to: folder.appendingPathComponent("typst.toml"))
        try Data("#let shout(x) = upper(x)\n".utf8).write(to: folder.appendingPathComponent("lib.typ"))
    }

    private func compile(_ source: String, with environment: TypstPackageEnvironment) async throws -> TypstCompileOutput {
        try Data(source.utf8).write(to: root.appendingPathComponent("main.typ"))
        let engine = try await TypstEngineProvider().engine(forProjectAt: root, environment: environment)
        return try engine.makeWorld(root: root, main: "main.typ").compile(generation: 1)
    }

    // MARK: The setting

    func testDownloadsAreAllowedUntilTheReaderTurnsThemOff() {
        XCTAssertTrue(TypstPackageEnvironment.allowsDownloads(in: defaults))
        defaults.set(false, forKey: TypstPackageEnvironment.downloadsKey)
        XCTAssertFalse(TypstPackageEnvironment.allowsDownloads(in: defaults))
        defaults.set(true, forKey: TypstPackageEnvironment.downloadsKey)
        XCTAssertTrue(TypstPackageEnvironment.allowsDownloads(in: defaults))
    }

    func testTheStandardFoldersAreTheAppsOwnAndFollowTheSetting() {
        let on = TypstPackageEnvironment.standard(defaults: defaults)
        XCTAssertTrue(on.allowsNetwork)
        XCTAssertEqual(on.cacheDirectory?.lastPathComponent, "typst-packages")
        XCTAssertTrue(on.cacheDirectory?.path.contains("/Caches/") == true)
        XCTAssertTrue(on.localDirectory?.path.contains("/Application Support/") == true)
        defaults.set(false, forKey: TypstPackageEnvironment.downloadsKey)
        let off = TypstPackageEnvironment.standard(defaults: defaults)
        XCTAssertFalse(off.allowsNetwork)
        XCTAssertEqual(off.cacheDirectory, on.cacheDirectory)
        XCTAssertNotEqual(on.key, off.key)
    }

    func testEnvironmentsThatDifferInTheirFoldersAreDifferent() {
        let a = environment(network: true)
        var otherCache = a
        otherCache.cacheDirectory = base.appendingPathComponent("elsewhere")
        var otherLocal = a
        otherLocal.localDirectory = base.appendingPathComponent("else-local")
        XCTAssertNotEqual(a.key, otherCache.key)
        XCTAssertNotEqual(a.key, otherLocal.key)
        XCTAssertEqual(a.key, environment(network: true).key)
    }

    // MARK: Engines

    func testAnotherSettingMakesAnotherEngineAndTheSameSettingKeepsIt() async throws {
        let provider = TypstEngineProvider()
        let online = try await provider.engine(environment: environment(network: true))
        let again = try await provider.engine(environment: environment(network: true))
        XCTAssertTrue(online === again)
        let offline = try await provider.engine(environment: environment(network: false))
        XCTAssertFalse(online === offline)
    }

    func testAnotherSettingMakesAnotherEngineForAProjectWithFontsToo() async throws {
        let fonts = root.appendingPathComponent("fonts")
        try fm.createDirectory(at: fonts, withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Arial.ttf"), to: fonts.appendingPathComponent("Arial.ttf"))
        let provider = TypstEngineProvider()
        let online = try await provider.engine(forProjectAt: root, environment: environment(network: true))
        let offline = try await provider.engine(forProjectAt: root, environment: environment(network: false))
        XCTAssertFalse(online === offline)
    }

    // MARK: Compiling

    func testAPackageInTheCacheCompilesOfflineAndAMissingOneSaysItIsOffline() async throws {
        try put("demo", version: "0.1.0", in: cache.appendingPathComponent("preview"))
        let ok = try await compile("#import \"@preview/demo:0.1.0\": shout\n#shout(\"hi\")", with: environment(network: false))
        XCTAssertTrue(ok.diagnostics.filter { $0.severity == .error }.isEmpty, "\(ok.diagnostics.map(\.message))")
        XCTAssertNotNil(ok.pdf)
        let missing = try await compile("#import \"@preview/absent:0.1.0\": x", with: environment(network: false))
        XCTAssertEqual(missing.diagnostics.first?.kind, .packageOffline)
    }

    func testWithDownloadsAllowedAMissingPackageIsNotReportedAsOffline() async throws {
        // Whether the registry answers or not, this is not the offline message: a download was tried.
        let output = try await compile("#import \"@preview/glossa-no-such-package-zz:0.0.1\": x", with: environment(network: true))
        let first = try XCTUnwrap(output.diagnostics.first)
        XCTAssertNotEqual(first.kind, .packageOffline, first.message)
        XCTAssertTrue(first.message.contains("package"), first.message)
    }

    func testAPackageOfTheUserIsFoundInTheLocalFolder() async throws {
        let local = base.appendingPathComponent("local")
        try put("mine", version: "1.0.0", in: local.appendingPathComponent("local"))
        let output = try await compile("#import \"@local/mine:1.0.0\": shout\n#shout(\"hi\")", with: environment(network: false))
        XCTAssertTrue(output.diagnostics.filter { $0.severity == .error }.isEmpty, "\(output.diagnostics.map(\.message))")
    }

    func testWithNoPackageFoldersNoPackageIsFound() async throws {
        try put("demo", version: "0.1.0", in: cache.appendingPathComponent("preview"))
        let output = try await compile("#import \"@preview/demo:0.1.0\": shout", with: .none)
        XCTAssertFalse(output.diagnostics.filter { $0.severity == .error }.isEmpty)
    }
}
