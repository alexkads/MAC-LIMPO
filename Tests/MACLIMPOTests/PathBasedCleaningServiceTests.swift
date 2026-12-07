import XCTest
@testable import MAC_LIMPO

final class PathBasedCleaningServiceTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("maclimpo-pbcs-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    private func makeFile(_ relPath: String, bytes: Int, modifiedDaysAgo: Int? = nil) throws -> URL {
        let url = root.appendingPathComponent(relPath)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0, count: bytes).write(to: url)
        if let days = modifiedDaysAgo {
            let date = Date().addingTimeInterval(-Double(days) * 86400)
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        return url
    }

    /// Base direta p/ testar; useTrash:false apaga em tmp sem poluir a Lixeira real.
    private func service(_ targets: [CleanTarget]) -> PathBasedCleaningService {
        PathBasedCleaningService(category: .homebrew, targets: targets, useTrash: false)
    }

    // MARK: - keepNewest e curingas

    func testKeepNewestRemovesOnlyOlderVersionsAndKeepsLinkedOne() async throws {
        try makeFile("pkg/releases/1.0/bin", bytes: 1000)
        try makeFile("pkg/releases/2.0/bin", bytes: 1000)
        try makeFile("pkg/releases/3.0/bin", bytes: 1000)
        let releases = root.appendingPathComponent("pkg/releases")
        for (name, days) in [("1.0", 30), ("2.0", 20), ("3.0", 1)] {
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-Double(days) * 86400)],
                                 ofItemAtPath: releases.appendingPathComponent(name).path)
        }
        // `current` ainda aponta para a 1.0: ela fica, mesmo sendo a mais velha.
        try fm.createSymbolicLink(at: root.appendingPathComponent("pkg/current"),
                                  withDestinationURL: releases.appendingPathComponent("1.0"))

        let svc = service([CleanTarget(root.path + "/*/releases", strategy: .removeContents, keepNewest: 1)])
        let target = svc.targets[0]
        let removable = svc.expandedRoots(of: target).flatMap { svc.removablePaths(for: target, expanded: $0) }

        XCTAssertEqual(removable.map { ($0 as NSString).lastPathComponent }, ["2.0"])
        _ = await svc.clean()
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: releases.path)), ["1.0", "3.0"])
    }

    func testKeepNewestWithLinkToNewestRemovesTheOlderOnes() throws {
        try makeFile("pkg/releases/1.0/bin", bytes: 10)
        try makeFile("pkg/releases/2.0/bin", bytes: 10)
        let releases = root.appendingPathComponent("pkg/releases")
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-86400 * 10)],
                             ofItemAtPath: releases.appendingPathComponent("1.0").path)
        try fm.createSymbolicLink(at: root.appendingPathComponent("pkg/current"),
                                  withDestinationURL: releases.appendingPathComponent("2.0"))

        let svc = service([CleanTarget(releases.path, strategy: .removeContents, keepNewest: 1)])

        XCTAssertEqual(svc.removablePaths(for: svc.targets[0], expanded: releases.path).map { ($0 as NSString).lastPathComponent },
                       ["1.0"])
    }

    func testWildcardExpandsEachComponentAndKeepsAgeFilter() throws {
        try makeFile("projects/a/s1/tool-results/x.txt", bytes: 10)
        try makeFile("projects/b/s2/tool-results/y.txt", bytes: 10)
        try makeFile("projects/b/s2.jsonl", bytes: 10)
        let old = Date().addingTimeInterval(-40 * 86400)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: root.appendingPathComponent("projects/a/s1/tool-results").path)

        let svc = service([CleanTarget(root.path + "/projects/*/*/tool-results", olderThanDays: 30)])
        let target = svc.targets[0]

        XCTAssertEqual(svc.expandedRoots(of: target).count, 2)
        XCTAssertEqual(svc.expandedRoots(of: target).flatMap { svc.removablePaths(for: target, expanded: $0) },
                       [root.appendingPathComponent("projects/a/s1/tool-results").path])
    }

    // MARK: - removeItem

    func testRemoveItemDeletesWholeDirectory() async throws {
        try makeFile("cache/a.bin", bytes: 100_000)
        try makeFile("cache/b.bin", bytes: 100_000)
        let dir = root.appendingPathComponent("cache").path

        let svc = service([CleanTarget(dir)])
        let scan = await svc.scan(progress: nil)
        XCTAssertGreaterThan(scan.estimatedSize, 0)

        let result = await svc.clean()
        XCTAssertTrue(result.success)
        XCTAssertGreaterThan(result.bytesRemoved, 0)
        XCTAssertFalse(fm.fileExists(atPath: dir), "diretório inteiro deve ser removido")
    }

    // MARK: - removeContents

    func testRemoveContentsPreservesParentDir() async throws {
        try makeFile("keep/x.bin", bytes: 50000)
        try makeFile("keep/y.bin", bytes: 50000)
        let dir = root.appendingPathComponent("keep").path

        let svc = service([CleanTarget(dir, strategy: .removeContents)])
        let result = await svc.clean()

        XCTAssertTrue(result.success)
        XCTAssertTrue(fm.fileExists(atPath: dir), "a pasta pai deve ser preservada")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir).count, 0, "os filhos devem ser removidos")
    }

    // MARK: - age filter

    func testOlderThanDaysOnlyRemovesOldChildren() async throws {
        _ = try makeFile("logs/old.log", bytes: 10000, modifiedDaysAgo: 40)
        let fresh = try makeFile("logs/new.log", bytes: 10000, modifiedDaysAgo: 1)
        let dir = root.appendingPathComponent("logs").path

        let svc = service([CleanTarget(dir, strategy: .removeContents, olderThanDays: 30)])
        let result = await svc.clean()

        XCTAssertTrue(result.success)
        XCTAssertTrue(fm.fileExists(atPath: fresh.path), "arquivo recente NÃO deve ser removido")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir), ["new.log"])
    }

    // MARK: - aggressive mode

    func testAggressiveTargetSkippedWhenModeOff() async throws {
        CleaningOptions.shared.aggressiveMode = false
        defer { CleaningOptions.shared.aggressiveMode = false }

        try makeFile("big/model.bin", bytes: 80000)
        let dir = root.appendingPathComponent("big").path
        let svc = service([CleanTarget(dir, aggressive: true)])

        let scan = await svc.scan(progress: nil)
        let result = await svc.clean()

        XCTAssertEqual(scan.estimatedSize, 0, "alvo agressivo não deve contar com modo desligado")
        XCTAssertEqual(result.bytesRemoved, 0)
        XCTAssertTrue(fm.fileExists(atPath: dir), "não deve remover alvo agressivo com modo desligado")
    }

    func testAggressiveTargetCleanedWhenModeOn() async throws {
        CleaningOptions.shared.aggressiveMode = true
        defer { CleaningOptions.shared.aggressiveMode = false }

        try makeFile("big/model.bin", bytes: 80000)
        let dir = root.appendingPathComponent("big").path
        let svc = service([CleanTarget(dir, aggressive: true)])

        let scan = await svc.scan(progress: nil)
        let result = await svc.clean()

        XCTAssertGreaterThan(scan.estimatedSize, 0, "alvo agressivo deve contar com modo ligado")
        XCTAssertGreaterThan(result.bytesRemoved, 0)
        XCTAssertFalse(fm.fileExists(atPath: dir))
    }

    // MARK: - parallel measurement

    func testAsyncMeasurementMatchesSyncForMultiPathTarget() async throws {
        for i in 0 ..< 6 {
            try makeFile("multi/f\(i).bin", bytes: 40000)
        }
        let dir = root.appendingPathComponent("multi").path
        let svc = service([CleanTarget(dir, strategy: .removeContents)])
        let target = svc.targets[0]

        let sync = svc.measuredSize(of: target)
        let async = await svc.measuredSizeAsync(of: target)
        XCTAssertEqual(sync, async, "medição paralela deve bater com a sequencial")
        XCTAssertGreaterThan(async, 0)
    }

    func testParallelScanTotalAndStableOrder() async throws {
        try makeFile("a/x.bin", bytes: 30000)
        try makeFile("b/x.bin", bytes: 60000)
        try makeFile("c/x.bin", bytes: 90000)
        let svc = service([
            CleanTarget(root.appendingPathComponent("a").path, label: "A"),
            CleanTarget(root.appendingPathComponent("b").path, label: "B"),
            CleanTarget(root.appendingPathComponent("c").path, label: "C")
        ])

        let scan = await svc.scan(progress: nil)
        XCTAssertGreaterThan(scan.estimatedSize, 0)
        XCTAssertEqual(scan.itemCount, 3)
        // Ordem estável = ordem dos alvos (A, B, C), apesar da medição concorrente.
        XCTAssertEqual(scan.items.map { String($0.prefix(1)) }, ["A", "B", "C"])
    }

    // MARK: - missing paths

    func testMissingTargetsAreSkippedCleanly() async {
        let svc = service([CleanTarget("/nonexistent/maclimpo/\(UUID().uuidString)")])
        let scan = await svc.scan(progress: nil)
        let result = await svc.clean()
        XCTAssertEqual(scan.estimatedSize, 0)
        XCTAssertTrue(result.success)
        XCTAssertEqual(result.bytesRemoved, 0)
    }
    func testOverlappingTargetsReportAUnionOfMeasuredPaths() async throws {
        _ = try makeFile("cache/nested/data.bin", bytes: 100_000)
        let cache = root.appendingPathComponent("cache").path
        let nested = root.appendingPathComponent("cache/nested").path
        let overlapping = await service([CleanTarget(cache), CleanTarget(nested), CleanTarget(cache)]).scan(progress: nil)
        let single = await service([CleanTarget(cache)]).scan(progress: nil)
        XCTAssertEqual(overlapping.estimatedSize, single.estimatedSize)
        XCTAssertEqual(ScanResult.totalEstimatedSize([single, overlapping]), single.estimatedSize)
    }

    func testAgeFilteredMeasurementOnlyClaimsEligibleChildren() async throws {
        let old = try makeFile("cache/old.bin", bytes: 100_000, modifiedDaysAgo: 40)
        let fresh = try makeFile("cache/new.bin", bytes: 100_000, modifiedDaysAgo: 1)
        let cache = root.appendingPathComponent("cache").path
        let scanned = await service([CleanTarget(cache, strategy: .removeContents, olderThanDays: 30)]).scan(progress: nil)
        XCTAssertNotNil(scanned.pathSizes[old.resolvingSymlinksInPath().path])
        XCTAssertNil(scanned.pathSizes[fresh.resolvingSymlinksInPath().path])
        XCTAssertNil(scanned.pathSizes[root.appendingPathComponent("cache").resolvingSymlinksInPath().path])
    }

}
