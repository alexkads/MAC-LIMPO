import XCTest
@testable import MAC_LIMPO

/// `~/.cargo/build` numa categoria própria (`CargoBuildCacheCleaningService`).
final class CargoBuildCacheCleaningServiceTests: XCTestCase {
    private let cargoTag = "Signature: 8a477f597d28d172789f06886806bc55\n# This file is a cache directory tag created by cargo.\n"

    private func makeCargoHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("cargo-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return home
    }

    /// Uma pasta de build do Cargo com 4 KB em `debug/deps`, sem build há `hoursAgo`.
    @discardableResult
    private func makeBuildDir(_ hash: String, in home: URL, hoursAgo: Double) throws -> String {
        let dir = home.appendingPathComponent("build/\(hash)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("debug/deps"), withIntermediateDirectories: true)
        try Data(cargoTag.utf8).write(to: dir.appendingPathComponent("CACHEDIR.TAG"))
        try Data("{}".utf8).write(to: dir.appendingPathComponent(".rustc_info.json"))
        try Data(count: 4096).write(to: dir.appendingPathComponent("debug/deps/libx.rlib"))
        let date = Date().addingTimeInterval(-hoursAgo * 3600)
        let items = try FileManager.default.subpathsOfDirectory(atPath: dir.path).map { dir.path + "/" + $0 } + [dir.path]
        for item in items { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: item) }
        return dir.path
    }

    func testScanCountsIdleFoldersAndShowsRecentOnesAsKept() async throws {
        let home = try makeCargoHome()
        let idle = try makeBuildDir("aa/00000000000001", in: home, hoursAgo: 3)
        try makeBuildDir("bb/00000000000002", in: home, hoursAgo: 0)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("build/xyz/00000000000003"),
                                                withIntermediateDirectories: true)
        let service = CargoBuildCacheCleaningService(cargoHome: home.path)

        let scan = await service.scan(progress: nil)

        XCTAssertEqual(scan.itemCount, 1)
        XCTAssertEqual(Array(scan.pathSizes.keys), [URL(fileURLWithPath: idle).resolvingSymlinksInPath().path])
        XCTAssertGreaterThan(scan.estimatedSize, 0)
        XCTAssertEqual(scan.keptItems.count, 1, "built just now: a session may be compiling there")
        XCTAssertGreaterThan(scan.keptSize, 0)
    }

    /// Na Lixeira, dezenas de GB não liberariam nada: sai de vez, como `cargo clean`.
    func testCleanRemovesIdleFoldersPermanentlyAndSkipsBusyOnes() async throws {
        let home = try makeCargoHome()
        let idle = try makeBuildDir("aa/00000000000001", in: home, hoursAgo: 3)
        let locked = try makeBuildDir("cc/00000000000004", in: home, hoursAgo: 3)
        let lock = locked + "/debug/.cargo-build-lock"
        try Data().write(to: URL(fileURLWithPath: lock))
        let descriptor = open(lock, O_RDONLY)
        defer { close(descriptor) }
        XCTAssertEqual(flock(descriptor, LOCK_EX), 0)
        let service = CargoBuildCacheCleaningService(cargoHome: home.path)

        let result = await service.clean()

        XCTAssertTrue(result.success, result.errors.joined(separator: "\n"))
        XCTAssertEqual(result.filesRemoved, 1)
        XCTAssertGreaterThan(result.bytesRemoved, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: idle))
        XCTAssertTrue(FileManager.default.fileExists(atPath: locked), "a running build is never touched")
        let trash = (try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/.Trash")) ?? []
        XCTAssertFalse(trash.contains("00000000000001"), "must not go to the Trash")
    }

    // MARK: - Só com build-dir configurado (#31)

    func testReadsBuildDirFromCargoConfig() {
        XCTAssertEqual(CargoBuildCacheCleaningService.buildDirValue(
            inConfig: "[build]\njobs = 4\nbuild-dir = \"{cargo-cache-home}/build/{workspace-path-hash}\" # global\n"),
            "\"{cargo-cache-home}/build/{workspace-path-hash}\"")
        XCTAssertEqual(CargoBuildCacheCleaningService.buildDirValue(inConfig: "build.build-dir = \"x\"\n"), "\"x\"")
        XCTAssertNil(CargoBuildCacheCleaningService.buildDirValue(inConfig: "[target.x]\nbuild-dir = \"x\"\n"))
        XCTAssertNil(CargoBuildCacheCleaningService.buildDirValue(inConfig: "[build]\n# build-dir = \"x\"\n"))
    }

    /// Home de outra pessoa, sem `build-dir`: a categoria não aparece.
    func testHiddenWithoutBuildDir() throws {
        let home = try makeCargoHome()
        XCTAssertFalse(CargoBuildCacheCleaningService.isRelevant(home: home.path, environment: [:]))
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".cargo"), withIntermediateDirectories: true)
        try Data("[build]\njobs = 8\n".utf8).write(to: home.appendingPathComponent(".cargo/config.toml"))
        XCTAssertFalse(CargoBuildCacheCleaningService.isRelevant(home: home.path, environment: [:]))
        // build-dir de projeto fora do cache do Cargo não conta.
        try Data("[build]\nbuild-dir = \"target\"\n".utf8).write(to: home.appendingPathComponent(".cargo/config.toml"))
        XCTAssertFalse(CargoBuildCacheCleaningService.isRelevant(home: home.path, environment: [:]))
    }

    func testShownWithBuildDirInConfigOrEnvironment() throws {
        let home = try makeCargoHome()
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".cargo"), withIntermediateDirectories: true)
        try Data("[build]\nbuild-dir = \"{cargo-cache-home}/build/{workspace-path-hash}\"\n".utf8)
            .write(to: home.appendingPathComponent(".cargo/config.toml"))
        XCTAssertTrue(CargoBuildCacheCleaningService.isRelevant(home: home.path, environment: [:]))

        let other = try makeCargoHome()
        XCTAssertTrue(CargoBuildCacheCleaningService.isRelevant(
            home: other.path, environment: ["CARGO_BUILD_BUILD_DIR": "{cargo-cache-home}/build/{workspace-path-hash}"]))
        // CARGO_HOME próprio, config dentro dele.
        let cargoHome = other.appendingPathComponent("rust/cargo")
        try FileManager.default.createDirectory(at: cargoHome, withIntermediateDirectories: true)
        try Data("build.build-dir = \"\(cargoHome.path)/build/x\"\n".utf8).write(to: cargoHome.appendingPathComponent("config.toml"))
        XCTAssertTrue(CargoBuildCacheCleaningService.isRelevant(home: other.path, environment: ["CARGO_HOME": cargoHome.path]))
    }

    /// Pastas deixadas por uma configuração antiga continuam aparecendo: são lixo.
    func testShownWhenAnOldConfigLeftFoldersBehind() throws {
        let home = try makeCargoHome()
        try makeBuildDir("aa/00000000000001", in: home.appendingPathComponent(".cargo"), hoursAgo: 48)
        XCTAssertTrue(CargoBuildCacheCleaningService.isRelevant(home: home.path, environment: [:]))
    }
}
