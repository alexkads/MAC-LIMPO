import XCTest
@testable import MAC_LIMPO

final class ScanResultTests: XCTestCase {
    private func scan(_ category: CleaningCategory, _ paths: [String: Int64], extra: Int64 = 0) -> ScanResult {
        ScanResult(
            category: category,
            estimatedSize: paths.values.reduce(extra, +),
            itemCount: paths.count,
            items: [],
            pathSizes: paths
        )
    }

    func testParentAndChildrenCountOnceWithinAndAcrossCategories() {
        let system = scan(.systemData, ["/cache": 1000, "/cache/Chrome": 300])
        let browser = scan(.browserCache, ["/cache/Chrome": 300])
        let cargo = scan(.cargo, ["/cargo/registry": 200])
        let dev = scan(.devPackages, ["/cargo/registry": 200])
        XCTAssertEqual(system.estimatedSize, 1000)
        XCTAssertEqual(ScanResult.totalEstimatedSize([system, browser, cargo, dev]), 1200)
        XCTAssertEqual(ScanResult.totalEstimatedSize([dev, cargo, browser, system]), 1200)
        // Seleção individual continua exibindo seu próprio tamanho.
        XCTAssertEqual(ScanResult.totalEstimatedSize([browser]), 300)
    }

    func testSiblingPrefixesAreDistinctAndToolEstimatesAreKept() {
        let first = scan(.devPackages, ["/cache/npm": 100])
        let second = scan(.homebrew, ["/cache/npm-other": 200], extra: 500)
        XCTAssertEqual(ScanResult.totalEstimatedSize([first, second]), 800)
        XCTAssertEqual(ScanResult.totalEstimatedSize([]), 0)
    }

    func testDuplicatePathsUseLargestMeasurement() {
        XCTAssertEqual(ScanResult.totalEstimatedSize([
            scan(.appCache, ["/cache/shared": 200]),
            scan(.browserCache, ["/cache/shared": 300])
        ]), 300)
    }

    func testSymlinkAliasesAreDeduplicated() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("cache"),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root.appendingPathComponent("cache"))
        XCTAssertEqual(ScanResult.totalEstimatedSize([
            scan(.appCache, [alias.path: 100]),
            scan(.systemData, [root.appendingPathComponent("cache").path: 100])
        ]), 100)
    }
    func testZeroParentDoesNotHideAReadableChild() {
        XCTAssertEqual(ScanResult.totalEstimatedSize([
            scan(.systemData, ["/cache": 0]),
            scan(.browserCache, ["/cache/browser": 100])
        ]), 100)
    }

}
