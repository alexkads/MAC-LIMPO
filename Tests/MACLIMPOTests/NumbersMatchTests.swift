import XCTest
@testable import MAC_LIMPO

/// O número, o rótulo e o aviso de cada categoria dizem o que a limpeza faz (#46).
final class NumbersMatchTests: XCTestCase {
    private let fm = FileManager.default

    private func temporaryFolder() throws -> URL {
        let folder = fm.temporaryDirectory.appendingPathComponent("maclimpo-numeros-\(UUID().uuidString)").resolvingSymlinksInPath()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func write(_ url: URL, daysAgo: Double) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 8192).write(to: url)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-daysAgo * 86400)], ofItemAtPath: url.path)
    }

    // MARK: - Logs

    /// A idade é a de cada arquivo: a pasta de um log em uso tem data antiga
    /// (ela só muda quando entra ou sai arquivo) e saía inteira.
    func testLogsAreJudgedFileByFileAndTheTotalIsWhatGoes() async throws {
        let root = try temporaryFolder()
        try write(root.appendingPathComponent("App/velho.log"), daysAgo: 40)
        try write(root.appendingPathComponent("App/em-uso.log"), daysAgo: 0)
        try write(root.appendingPathComponent("solto.log"), daysAgo: 90)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-60 * 86400)],
                             ofItemAtPath: root.appendingPathComponent("App").path)
        let service = LogsCleaningService(roots: [root.path])

        let scan = await service.scan(progress: nil)
        XCTAssertEqual(scan.itemCount, 2)
        XCTAssertEqual(Set(scan.pathSizes.keys), [root.path + "/App", root.path + "/solto.log"])

        let result = await service.clean()
        XCTAssertTrue(result.success)
        XCTAssertEqual(result.filesRemoved, 2)
        XCTAssertEqual(result.bytesRemoved, scan.estimatedSize)
        XCTAssertTrue(fm.fileExists(atPath: root.path + "/App/em-uso.log"))
        XCTAssertFalse(fm.fileExists(atPath: root.path + "/App/velho.log"))
        let after = await service.scan(progress: nil)
        XCTAssertEqual(after.estimatedSize, 0)
    }

    // MARK: - Docker

    func testOnlyUntaggedImagesAreCountedOutsideAggressiveMode() {
        let found = DockerCleaningService.danglingImages(fromSizes: "1.2GB\n300MB\n\n")
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found.bytes, 1_500_000_000)
        XCTAssertEqual(DockerCleaningService.danglingImages(fromSizes: "").count, 0)
    }

    // MARK: - O que o scan contava e a limpeza não tocava

    private func targets(of category: CleaningCategory) throws -> [String] {
        let service = try XCTUnwrap(CleaningServiceRegistry.shared.services[category] as? PathBasedCleaningService,
                                    "\(category.rawValue) usa a lista única do PathBasedCleaningService")
        return service.targets.map(\.path)
    }

    func testCountedOnlyFoldersAreGone() throws {
        XCTAssertEqual(try targets(of: .messagesAttachments), ["~/Library/Messages/Cache"])
        XCTAssertFalse(try targets(of: .appCache).contains { $0.contains("Envelope Index") })
        let creative = try targets(of: .creativeApps)
        XCTAssertFalse(creative.contains { $0.contains("com.canva.affinity") || $0.contains("CCLibrary") })
        XCTAssertTrue(creative.contains("~/Library/Caches/Blender"))
        XCTAssertFalse(CleaningServiceRegistry.shared.services[.tempFiles] is PathBasedCleaningService)
    }

    /// As toolchains superadas não ficam numa lista feita ao abrir o app.
    func testCargoToolchainsAreLookedUpEachTime() throws {
        let cargo = try XCTUnwrap(CleaningServiceRegistry.shared.services[.cargo] as? PathBasedCleaningService)
        XCTAssertFalse(cargo.targets.contains { $0.path.contains("toolchains") })
        XCTAssertTrue(cargo.currentTargets().count >= cargo.targets.count)
    }

    // MARK: - Rótulos

    func testRemovalLabelSaysWhatHappens() {
        // Os SDKs do sistema saem com `rm -rf` de administrador.
        XCTAssertEqual(CleaningCategory.dotnetSdks.removal, .permanent)
        // O /tmp vai para a Lixeira, e é só o que Temp Files leva.
        XCTAssertEqual(CleaningCategory.tempFiles.removal, .trash)
        for category: CleaningCategory in [.messagesAttachments, .creativeApps, .appCache] {
            XCTAssertEqual(category.removal, .trash, category.rawValue)
        }
    }

    // MARK: - Modo agressivo

    func testAggressiveNotesNameWhatEachCategoryAdds() {
        let notes = CleaningCategory.aggressiveNotes(for: [.logs, .docker, .aiModels, .browserCache])
        XCTAssertEqual(notes.count, 2)
        XCTAssertTrue(notes[0].contains("Docker"))
        XCTAssertTrue(notes[1].contains("created or imported"))
        XCTAssertTrue(CleaningCategory.aggressiveNotes(for: [.logs, .browserCache]).isEmpty)
        XCTAssertTrue(CleaningCategory.aggressiveNotes(for: [.systemData])[0].contains("Time Machine"))
    }

    func testConfirmationOnlyMentionsAggressiveModeWhenItChangesSomething() {
        func message(_ categories: [CleaningCategory], aggressive: Bool) -> String {
            CleaningCategory.confirmationMessage(for: categories, sizeText: "1 GB", aggressiveMode: aggressive, dockerWipe: false)
        }
        XCTAssertTrue(message([.docker], aggressive: true).contains("Aggressive mode"))
        XCTAssertFalse(message([.docker], aggressive: false).contains("Aggressive mode"))
        XCTAssertFalse(message([.logs], aggressive: true).contains("Aggressive mode"))
    }
}
