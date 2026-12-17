import XCTest
@testable import MAC_LIMPO

/// Snapshots locais do Time Machine são pontos de restauração: só o modo
/// agressivo os apaga.
final class TimeMachineSnapshotTests: XCTestCase {
    private let listing = """
    Snapshots for disk /:
    com.apple.TimeMachine.2026-10-20-101010.local
    com.apple.TimeMachine.2026-10-21-111111.local
    """

    func testSnapshotsAreKeptOutsideAggressiveMode() {
        XCTAssertNil(SystemDataCleaningService.timeMachineDeletionScript(listing: listing, aggressiveMode: false))
    }

    func testAggressiveModeDeletesThemWithOnePasswordPrompt() throws {
        let script = try XCTUnwrap(SystemDataCleaningService.timeMachineDeletionScript(listing: listing, aggressiveMode: true))
        XCTAssertEqual(
            script,
            #"do shell script "tmutil deletelocalsnapshots 2026-10-20-101010; tmutil deletelocalsnapshots 2026-10-21-111111" with administrator privileges"#
        )
    }

    func testNothingToDeleteGivesNoScript() {
        XCTAssertNil(SystemDataCleaningService.timeMachineDeletionScript(listing: "Snapshots for disk /:\n", aggressiveMode: true))
    }

    /// Só datas no formato do tmutil chegam ao shell.
    func testUnexpectedNamesNeverReachTheShell() {
        let hostile = "com.apple.TimeMachine.2026-10-20-101010; rm -rf ~.local\n"
        XCTAssertNil(SystemDataCleaningService.timeMachineDeletionScript(listing: hostile, aggressiveMode: true))
    }
}

/// System Data não mexe em `node_modules` (#31): ele apagava de vez, sem o
/// `package.json` ao lado e montando um `find` com o caminho no shell. Esse
/// lixo é do Project Builds, que exige o marcador e manda para o Lixo.
final class SystemDataNodeModulesTests: XCTestCase {
    private static let source: String = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("Services/SystemDataCleaningService.swift")
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }()

    func testSystemDataNoLongerRemovesNodeModules() {
        XCTAssertFalse(Self.source.isEmpty)
        let code = Self.source.split(separator: "\n").filter {
            !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//")
        }.joined(separator: "\n")
        XCTAssertFalse(code.contains("node_modules"), "node_modules é do Project Builds, não do System Data")
        XCTAssertFalse(code.contains("cleanNodeModules"))
    }

    /// Nenhum `find` com caminho interpolado chega ao shell.
    func testNoInterpolatedFindReachesTheShell() {
        XCTAssertNil(Self.source.range(of: #""find \\("#, options: .regularExpression))
    }

    /// `node_modules` solto (sem `package.json`) no Desktop fica; com o
    /// manifesto, quem o acha é o Project Builds — que move para o Lixo.
    func testLooseNodeModulesStayAndProjectBuildsOwnsTheRest() throws {
        let fm = FileManager.default
        let desktop = fm.temporaryDirectory.appendingPathComponent("maclimpo-desktop-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: desktop) }
        try fm.createDirectory(at: desktop.appendingPathComponent("loose/node_modules/x"), withIntermediateDirectories: true)
        XCTAssertEqual(ProjectCleaningService.artifactFolders(under: desktop.path), [])
        try fm.createDirectory(at: desktop.appendingPathComponent("app/node_modules/x"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: desktop.appendingPathComponent("app/package.json"))
        XCTAssertEqual(
            ProjectCleaningService.artifactFolders(under: desktop.path).map { URL(fileURLWithPath: $0).lastPathComponent },
            ["node_modules"]
        )
        XCTAssertEqual(CleaningCategory.development.removal, .trash)
    }
}
