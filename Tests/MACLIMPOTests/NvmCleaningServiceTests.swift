import XCTest
@testable import MAC_LIMPO

/// Node Versions com qualquer gerenciador (#31): nvm (com `NVM_DIR`), fnm,
/// volta, asdf, mise e n. Fica a padrão e a mais nova de cada major.
final class NvmCleaningServiceTests: XCTestCase {
    private var home: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        home = fm.temporaryDirectory.appendingPathComponent("maclimpo-node-\(UUID().uuidString)")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: home)
    }

    private func managers(_ environment: [String: String] = [:]) -> NodeVersionManagers {
        NodeVersionManagers(home: home.path,
                            tools: ToolPaths(home: home.path, environment: environment, readsLoginShell: false))
    }

    private func versions(_ names: [String], in relative: String) throws {
        for name in names {
            try fm.createDirectory(at: home.appendingPathComponent("\(relative)/\(name)/bin"), withIntermediateDirectories: true)
            try Data(count: 1024).write(to: home.appendingPathComponent("\(relative)/\(name)/bin/node"))
        }
    }

    private func write(_ relative: String, _ text: String) throws {
        let url = home.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// "gerenciador/versão" de cada alvo.
    private func obsolete(_ environment: [String: String] = [:]) -> [String] {
        managers(environment).installations().flatMap { installation in
            NodeVersionManagers.obsoleteVersions(installation).map { "\($0.manager.rawValue)/\($0.name)" }
        }.sorted()
    }

    // MARK: - nvm

    func testNvmKeepsNewestPerMajorRemovesRest() throws {
        try versions(["v18.19.1", "v18.20.8", "v20.11.1", "v20.19.0", "v22.9.0", "v22.23.2"], in: ".nvm/versions/node")
        try write(".nvm/alias/default", "22\n")
        XCTAssertEqual(obsolete(), ["nvm/v18.19.1", "nvm/v20.11.1", "nvm/v22.9.0"])
    }

    func testNumericMajorOrderingBeatsLexicographic() throws {
        try versions(["v22.9.0", "v22.10.0"], in: ".nvm/versions/node")
        XCTAssertEqual(obsolete(), ["nvm/v22.9.0"])
    }

    func testExactAndPartialDefaultAliasesAreProtected() throws {
        try versions(["v20.11.1", "v20.19.0"], in: ".nvm/versions/node")
        try write(".nvm/alias/default", "v20.11.1")
        XCTAssertEqual(obsolete(), [])
        try versions(["v20.11.0"], in: ".nvm/versions/node")
        try write(".nvm/alias/default", "20.11")
        XCTAssertEqual(obsolete(), ["nvm/v20.11.0"])
    }

    /// `NVM_DIR` fora do padrão (ex.: instalação em `~/.config/nvm` ou outra).
    func testNvmRespectsNvmDir() throws {
        try versions(["v16.20.0", "v16.20.2"], in: "tools/nvm/versions/node")
        XCTAssertEqual(obsolete(), [])
        XCTAssertEqual(obsolete(["NVM_DIR": home.appendingPathComponent("tools/nvm").path]), ["nvm/v16.20.0"])
    }

    // MARK: - Outros gerenciadores

    /// fnm no padrão do macOS; a padrão (link `aliases/default`) nunca sai,
    /// mesmo não sendo a mais nova do major.
    func testFnmVersionsAppearAndTheDefaultStays() throws {
        let base = "Library/Application Support/fnm"
        try versions(["v18.17.0", "v18.20.0", "v20.10.0", "v20.18.0"], in: "\(base)/node-versions")
        try fm.createDirectory(at: home.appendingPathComponent("\(base)/aliases"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: home.appendingPathComponent("\(base)/aliases/default").path,
                                  withDestinationPath: home.appendingPathComponent("\(base)/node-versions/v18.17.0/installation").path)
        XCTAssertEqual(obsolete(), ["fnm/v20.10.0"])
    }

    func testVoltaVersionsAppearAndTheDefaultStays() throws {
        try versions(["16.14.0", "16.20.2", "20.11.1", "20.12.0"], in: ".volta/tools/image/node")
        try write(".volta/tools/user/platform.json", #"{"node":{"runtime":"16.14.0","npm":null}}"#)
        XCTAssertEqual(obsolete(), ["volta/20.11.1"])
    }

    func testAsdfUsesToolVersions() throws {
        try versions(["18.1.0", "18.2.0"], in: ".asdf/installs/nodejs")
        try write(".tool-versions", "python 3.12.1\nnodejs 18.1.0\n")
        XCTAssertEqual(obsolete(), [])
        try write(".tool-versions", "nodejs 18.2.0\n")
        XCTAssertEqual(obsolete(), ["asdf/18.1.0"])
    }

    /// mise cria links (`20 -> 20.11.1`, `latest`): não são versões.
    func testMiseIgnoresAliasLinksAndReadsConfig() throws {
        try versions(["20.10.0", "20.11.1", "22.1.0"], in: ".local/share/mise/installs/node")
        try fm.createSymbolicLink(atPath: home.appendingPathComponent(".local/share/mise/installs/node/20").path,
                                  withDestinationPath: "20.11.1")
        try fm.createSymbolicLink(atPath: home.appendingPathComponent(".local/share/mise/installs/node/latest").path,
                                  withDestinationPath: "22.1.0")
        try write(".config/mise/config.toml", "[env]\nFOO = \"1\"\n[tools]\nnode = \"20.10\"\n")
        XCTAssertEqual(obsolete(), [])
        try write(".config/mise/config.toml", "[tools]\nnode = \"22\"\n")
        XCTAssertEqual(obsolete(), ["mise/20.10.0"])
    }

    func testNVersionsUnderNPrefix() throws {
        try versions(["14.21.0", "14.21.3"], in: "n/n/versions/node")
        XCTAssertEqual(obsolete(["N_PREFIX": home.appendingPathComponent("n").path]), ["n/14.21.0"])
    }

    func testNoManagerYieldsNoTargets() {
        XCTAssertTrue(managers().installations().isEmpty)
    }

    // MARK: - Serviço

    /// Scan mostra as antigas de cada gerenciador; a limpeza tira só essas.
    func testServiceScansAndCleansEveryManager() async throws {
        try versions(["v18.17.0", "v18.20.0"], in: "Library/Application Support/fnm/node-versions")
        try versions(["16.0.0", "16.1.0"], in: ".volta/tools/image/node")
        let managers = managers()
        let service = NvmCleaningService(managers: { managers }, useTrash: false)

        let scan = await service.scan(progress: nil)
        XCTAssertEqual(Set(scan.pathSizes.keys.map { ($0 as NSString).lastPathComponent }), ["v18.17.0", "16.0.0"])
        XCTAssertGreaterThan(scan.estimatedSize, 0)

        _ = await service.clean()
        XCTAssertFalse(fm.fileExists(atPath: home.appendingPathComponent("Library/Application Support/fnm/node-versions/v18.17.0").path))
        XCTAssertTrue(fm.fileExists(atPath: home.appendingPathComponent("Library/Application Support/fnm/node-versions/v18.20.0").path))
        XCTAssertTrue(fm.fileExists(atPath: home.appendingPathComponent(".volta/tools/image/node/16.1.0").path))
        XCTAssertEqual(CleaningCategory.nvmVersions.removal, .trash)
    }
}

/// O PATH único das ferramentas (#31).
final class ToolPathsTests: XCTestCase {
    private var home: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        home = fm.temporaryDirectory.appendingPathComponent("maclimpo-path-\(UUID().uuidString)")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: home)
    }

    func testKnownManagerDirectoriesThatExistAreIncluded() throws {
        for folder in [".asdf/shims", ".local/share/mise/shims", ".dotnet", ".volta/bin", "fvm/default/bin", ".cargo/bin",
                       ".nvm/versions/node/v20.1.0/bin", "Library/Application Support/fnm/aliases/default/bin"] {
            try fm.createDirectory(at: home.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let tools = ToolPaths(home: home.path, environment: ["PATH": "/usr/bin:/custom/bin"], readsLoginShell: false)
        let path = tools.path.split(separator: ":").map(String.init)
        for folder in [".asdf/shims", ".local/share/mise/shims", ".dotnet", ".volta/bin", "fvm/default/bin", ".cargo/bin",
                       ".nvm/versions/node/v20.1.0/bin", "Library/Application Support/fnm/aliases/default/bin"] {
            XCTAssertTrue(path.contains(home.appendingPathComponent(folder).path), folder)
        }
        XCTAssertTrue(path.contains("/custom/bin"))
        XCTAssertEqual(path.count, Set(path).count, "sem repetições")
        XCTAssertFalse(path.contains(home.appendingPathComponent("flutter/bin").path), "só o que existe")
    }

    func testCargoHomeFromTheEnvironmentWins() throws {
        try fm.createDirectory(at: home.appendingPathComponent("rust/cargo/bin"), withIntermediateDirectories: true)
        let tools = ToolPaths(home: home.path, environment: ["CARGO_HOME": home.appendingPathComponent("rust/cargo").path],
                              readsLoginShell: false)
        XCTAssertTrue(tools.path.contains(home.appendingPathComponent("rust/cargo/bin").path))
    }

    /// O `.zshrc` de muita gente imprime coisas: só vale o que está entre marcadores.
    func testParsesEnvironmentBetweenMarkersIgnoringNoise() {
        let output = "Welcome!\nPATH=/wrong\n\(ToolPaths.startMarker)PATH=/a:/b\nNVM_DIR=/x/nvm\nSECRET=nope\nODD\n\(ToolPaths.endMarker)bye"
        XCTAssertEqual(ToolPaths.parseEnvironment(output), ["PATH": "/a:/b", "NVM_DIR": "/x/nvm"])
        XCTAssertEqual(ToolPaths.parseEnvironment("no markers"), [:])
    }

    /// Lê o PATH e o `NVM_DIR` de um shell de login de verdade (um `.zshrc`
    /// barulhento numa home falsa).
    func testReadsTheLoginShell() throws {
        try Data("echo 'oi do zshrc'\nexport PATH=\"/from/zshrc:$PATH\"\nexport NVM_DIR=\"$HOME/meu-nvm\"\n".utf8)
            .write(to: home.appendingPathComponent(".zshrc"))
        let environment = ToolPaths.readLoginShell(shell: "/bin/zsh",
                                                   environment: ["ZDOTDIR": home.path, "HOME": home.path])
        XCTAssertTrue(environment["PATH"]?.hasPrefix("/from/zshrc:") == true, String(describing: environment["PATH"]))
        XCTAssertEqual(environment["NVM_DIR"], home.path + "/meu-nvm")
    }

    /// Um shell que não termina não prende o app.
    func testLoginShellTimesOut() throws {
        try Data("sleep 30\n".utf8).write(to: home.appendingPathComponent(".zshrc"))
        let start = Date()
        let environment = ToolPaths.readLoginShell(shell: "/bin/zsh", timeout: 1,
                                                   environment: ["ZDOTDIR": home.path, "HOME": home.path])
        XCTAssertEqual(environment, [:])
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
    }

    func testProcessEnvironmentWinsOverLoginShell() {
        let tools = ToolPaths(home: home.path, environment: ["NVM_DIR": "/proc"], readsLoginShell: false)
        XCTAssertEqual(tools.value("NVM_DIR"), "/proc")
        XCTAssertNil(tools.value("FNM_DIR"))
    }
}
