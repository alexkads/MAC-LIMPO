import XCTest
@testable import MAC_LIMPO

/// Testes de caracterização das funções puras do FileSystemHelper.
/// Fixam o comportamento atual antes do refactor (Fase 0 do REFACTOR_PLAN).
final class FileSystemHelperTests: XCTestCase {
    // MARK: - expandPath

    func testExpandPathResolvesTilde() {
        let expanded = FileSystemHelper.shared.expandPath("~/Library/Caches")
        XCTAssertFalse(expanded.hasPrefix("~"))
        XCTAssertTrue(expanded.hasSuffix("/Library/Caches"))
        XCTAssertTrue(expanded.hasPrefix("/"))
    }

    func testExpandPathLeavesAbsoluteUnchanged() {
        XCTAssertEqual(FileSystemHelper.shared.expandPath("/tmp/x"), "/tmp/x")
    }

    // MARK: - formatBytes

    func testFormatBytesProducesHumanReadable() {
        // ByteCountFormatter usa unidades; validamos que não é vazio e reflete a ordem de grandeza.
        let formatted = FileSystemHelper.shared.formatBytes(0)
        XCTAssertFalse(formatted.isEmpty)
        XCTAssertTrue(FileSystemHelper.shared.formatBytes(5_000_000).contains("MB"))
    }

    // MARK: - sizeOfDirectory (integração leve com tmp real)

    func testSizeOfDirectoryOnRealTempDir() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("maclimpo-test-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let data = Data(repeating: 0, count: 200_000) // ~200 KB
        try data.write(to: dir.appendingPathComponent("blob.bin"))

        let size = FileSystemHelper.shared.sizeOfDirectory(atPath: dir.path)
        XCTAssertGreaterThan(size, 0, "diretório com conteúdo deve reportar tamanho > 0")
    }

    // MARK: - trashItem

    func testTrashItemMovesFileToTrashAndReportsSuccess() throws {
        let fm = FileManager.default
        let name = "maclimpo-trash-\(UUID().uuidString).bin"
        let src = fm.temporaryDirectory.appendingPathComponent(name)
        try Data(repeating: 1, count: 1024).write(to: src)

        let ok = FileSystemHelper.shared.trashItem(atPath: src.path)
        XCTAssertTrue(ok, "deve conseguir mover para a Lixeira")
        XCTAssertFalse(fm.fileExists(atPath: src.path), "arquivo não deve mais estar no path original")

        // Limpa o item da Lixeira (nome único evita colisão/renomeação).
        let trashed = fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash/\(name)")
        try? fm.removeItem(at: trashed)
    }

    /// Regressão: a versão antiga interpolava o path em `du -sk '...'`, quebrando
    /// em paths com aspa simples ou espaço. Agora o path vai como argumento.
    func testSizeOfDirectoryHandlesPathWithQuotesAndSpaces() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("maclimpo it's a \"test\" \(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        try Data(repeating: 0, count: 120_000).write(to: dir.appendingPathComponent("f.bin"))

        XCTAssertGreaterThan(FileSystemHelper.shared.sizeOfDirectory(atPath: dir.path), 0)
    }

    func testSizeOfDirectoryOnMissingPathIsZero() {
        XCTAssertEqual(FileSystemHelper.shared.sizeOfDirectory(atPath: "/nonexistent/maclimpo/\(UUID().uuidString)"), 0)
    }

    // MARK: - sizesOfDirectories

    func testSizesOfDirectoriesMeasuresAcrossBatchesAndSkipsMissing() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("du-batch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirs = ["one", "two", "with space"].map { root.appendingPathComponent($0) }
        for dir in dirs {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 0xAB, count: 64 * 1024).write(to: dir.appendingPathComponent("blob"))
        }
        let missing = root.appendingPathComponent("missing").path

        let sizes = FileSystemHelper.shared.sizesOfDirectories(atPaths: dirs.map(\.path) + [missing])

        XCTAssertEqual(Set(sizes.keys), Set(dirs.map(\.path)))
        for dir in dirs {
            XCTAssertGreaterThanOrEqual(sizes[dir.path] ?? 0, 64 * 1024)
        }
        XCTAssertNil(sizes[missing])
    }

    func testSizesOfDirectoriesEmptyInput() {
        XCTAssertTrue(FileSystemHelper.shared.sizesOfDirectories(atPaths: []).isEmpty)
    }

    func testSizesOfDirectoriesStopsWhenCancelled() {
        let flag = CancellationFlag()
        flag.cancel()
        let sizes = FileSystemHelper.shared.sizesOfDirectories(
            atPaths: [FileManager.default.temporaryDirectory.path], cancellation: flag
        )
        XCTAssertTrue(sizes.isEmpty)
    }


    /// Pasta que não mudou não passa pelo `du` de novo; mexer na raiz invalida.
    func testReuseUnchangedSkipsRemeasuringUntilTheFolderChanges() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("du-cache-\(UUID().uuidString)/node_modules")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let nested = dir.appendingPathComponent("pkg")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 64 * 1024).write(to: nested.appendingPathComponent("a"))

        let helper = FileSystemHelper.shared
        let firstSizes = await helper.sizesOfDirectoriesAsync(atPaths: [dir.path], reuseUnchanged: true)
        let first = try XCTUnwrap(firstSizes[dir.path])

        // Arquivo novo numa subpasta não muda a data da raiz: a medição antiga vale.
        try Data(repeating: 2, count: 512 * 1024).write(to: nested.appendingPathComponent("b"))
        let cached = await helper.sizesOfDirectoriesAsync(atPaths: [dir.path], reuseUnchanged: true)[dir.path]
        XCTAssertEqual(cached, first)

        // Instalar pacotes regrava um arquivo na raiz (ex.: .package-lock.json).
        try Data("{}".utf8).write(to: dir.appendingPathComponent(".package-lock.json"))
        let later = Date().addingTimeInterval(5)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: dir.path)
        let laterSizes = await helper.sizesOfDirectoriesAsync(atPaths: [dir.path], reuseUnchanged: true)
        let remeasured = try XCTUnwrap(laterSizes[dir.path])
        XCTAssertGreaterThan(remeasured, first)
    }

    func testDirectorySizeCacheExpires() {
        final class Clock: @unchecked Sendable { var now = Date() }
        let clock = Clock()
        let cache = DirectorySizeCache(lifetime: 60, now: { clock.now })
        let stamp = Date(timeIntervalSince1970: 1000)
        cache.store(42, for: "/x", modifiedAt: stamp)

        XCTAssertEqual(cache.size(for: "/x", modifiedAt: stamp), 42)
        XCTAssertNil(cache.size(for: "/x", modifiedAt: stamp.addingTimeInterval(1)), "data diferente invalida")
        clock.now = clock.now.addingTimeInterval(61)
        XCTAssertNil(cache.size(for: "/x", modifiedAt: stamp), "expira depois do tempo de vida")
    }

    // MARK: - hasModifications / dateAdded

    /// Base de quem só apaga o que está parado: olha a árvore inteira, não só o topo.
    func testHasModificationsLooksInsideFolders() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("maclimpo-age-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        let deep = dir.appendingPathComponent("a/b/file.txt")
        try fm.createDirectory(at: deep.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: deep)

        let helper = FileSystemHelper.shared
        let future = Date().addingTimeInterval(30 * 86400)
        XCTAssertFalse(helper.hasModifications(since: future, atPath: dir.path))
        XCTAssertTrue(helper.hasModifications(since: Date().addingTimeInterval(-86400), atPath: dir.path))

        // Só o arquivo lá no fundo "muda daqui a 40 dias": a pasta inteira conta como mexida.
        try fm.setAttributes([.modificationDate: future.addingTimeInterval(10 * 86400)], ofItemAtPath: deep.path)
        XCTAssertTrue(helper.hasModifications(since: future, atPath: dir.path))
    }

    /// Sem conseguir ler, não dá para provar que está parado.
    func testHasModificationsIsTrueWhenUnknown() {
        XCTAssertTrue(FileSystemHelper.shared.hasModifications(
            since: Date(),
            atPath: "/nonexistent/\(UUID().uuidString)"
        ))
    }

    func testDateAddedOfNewFileIsNow() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("maclimpo-added-\(UUID().uuidString)")
        try Data("x".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let added = try XCTUnwrap(FileSystemHelper.shared.dateAdded(atPath: url.path))
        XCTAssertLessThan(abs(added.timeIntervalSinceNow), 60)
    }
}
