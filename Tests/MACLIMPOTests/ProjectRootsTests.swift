import XCTest
@testable import MAC_LIMPO

/// Pastas de projeto descobertas, não fixas em `~/Projects` (#31). Cada teste
/// monta uma home falsa organizada de outro jeito ("Mac de outra pessoa").
final class ProjectRootsTests: XCTestCase {
    private let fm = FileManager.default
    private var home: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUpWithError() throws {
        home = fm.temporaryDirectory.appendingPathComponent("maclimpo-otherhome-\(UUID().uuidString)")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        home = home.resolvingSymlinksInPath()
        suite = "maclimpo-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: home)
        defaults.removePersistentDomain(forName: suite)
    }

    private var roots: ProjectRoots { ProjectRoots(home: home.path, defaults: defaults) }

    private func folder(_ path: String) throws -> URL {
        let url = home.appendingPathComponent(path)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ path: String, _ text: String = "x") throws {
        let url = home.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func path(_ relative: String) -> String { home.appendingPathComponent(relative).path }

    // MARK: - Critérios de aceite

    /// Projeto Node em `~/Developer/web` (`package.json` + 60 MB de
    /// `node_modules`), numa home sem `~/Projects`: o Project Builds acha.
    func testProjectBuildsFindsNodeProjectInDeveloper() async throws {
        try write("Developer/web/package.json", "{}")
        try folder("Developer/web/node_modules/big")
        try Data(count: 60 * 1024 * 1024).write(to: home.appendingPathComponent("Developer/web/node_modules/big/blob"))
        XCTAssertFalse(fm.fileExists(atPath: path("Projects")))

        XCTAssertEqual(roots.paths(), [path("Developer")])
        let result = await ProjectCleaningService(projectRoots: roots.paths()).scan(progress: nil)
        XCTAssertEqual(result.pathSizes.keys.map(ProjectRoots.canonical), [path("Developer/web/node_modules")])
        XCTAssertGreaterThan(result.estimatedSize, ProjectCleaningService.minimumSize)
    }

    /// Projeto em `~/Documents/GitHub/app` (padrão do GitHub Desktop) com
    /// `Cargo.toml` + `target/`: o Rust Targets acha.
    func testRustTargetsFindsCrateInDocumentsGitHub() throws {
        try write("Documents/GitHub/app/Cargo.toml", "[package]\nname = \"app\"\nversion = \"0.1.0\"\nedition = \"2021\"\n")
        try write("Documents/GitHub/app/src/main.rs", "fn main() {}\n")
        try write("Documents/GitHub/app/target/CACHEDIR.TAG",
                  "Signature: 8a477f597d28d172789f06886806bc55\n# This file is a cache directory tag created by cargo.\n")
        try write("Documents/GitHub/app/target/.rustc_info.json", "{}")
        try folder("Documents/GitHub/app/target/debug")
        let cargoHome = try folder(".cargo-isolated")

        XCTAssertEqual(roots.paths(), [path("Documents/GitHub")])
        let service = RustTargetsCleaningService(useTrash: false, projectRoots: roots.paths(), home: home.path,
                                                 agentTempRoot: path("no-agents"),
                                                 cargoEnvironment: ["CARGO_HOME": cargoHome.path])
        XCTAssertEqual(service.discoverTargetDirectories().map { ProjectRoots.canonical($0.path) },
                       [path("Documents/GitHub/app/target")])
    }

    /// Pasta acrescentada entra; tirada sai; a escolha persiste ao reabrir.
    func testAddedAndRemovedFoldersPersist() throws {
        try folder("Work/client")
        try folder("Developer")
        XCTAssertEqual(roots.paths(), [path("Developer")])

        XCTAssertNil(roots.add(path("Work")))
        XCTAssertEqual(roots.paths(), [path("Developer"), path("Work")])
        XCTAssertEqual(roots.roots().first { $0.path == path("Work") }?.source, .user)

        roots.remove(path("Developer"))
        // "Reabrir": outra instância lendo os mesmos ajustes.
        let reopened = ProjectRoots(home: home.path, defaults: UserDefaults(suiteName: suite)!)
        XCTAssertEqual(reopened.paths(), [path("Work")])

        // Acrescentar de novo desfaz a remoção.
        XCTAssertNil(reopened.add(path("Developer")))
        XCTAssertEqual(reopened.paths(), [path("Developer"), path("Work")])
    }

    /// Recusa: a home inteira, `/`, `~/Library` e pastas do sistema.
    func testBroadFoldersAreRefusedWithAMessage() throws {
        try folder("Library/Caches")
        XCTAssertEqual(roots.add(home.path), .wholeHome)
        XCTAssertEqual(roots.add("/"), .wholeHome)
        XCTAssertEqual(roots.add(home.deletingLastPathComponent().path), .wholeHome)
        XCTAssertEqual(roots.add(path("Library")), .library)
        XCTAssertEqual(roots.add(path("Library/Caches")), .library)
        XCTAssertEqual(roots.add("/System/Library"), .systemFolder)
        XCTAssertEqual(roots.add(path("missing")), .notAFolder)
        for refusal in [ProjectRoots.Refusal.wholeHome, .library, .systemFolder, .notAFolder] {
            XCTAssertFalse(refusal.message.isEmpty)
        }
        XCTAssertTrue(roots.added.isEmpty)
        XCTAssertTrue(roots.paths().isEmpty)
    }

    /// `node_modules` no Desktop: sem `package.json` nada sai; com ele, o
    /// Project Builds acha (e a categoria manda para o Lixo).
    func testDesktopNodeModulesNeedTheirManifest() throws {
        try folder("Desktop/loose/node_modules/x")
        XCTAssertEqual(roots.paths(), [path("Desktop")])
        XCTAssertEqual(ProjectCleaningService.artifactFolders(underRoots: roots.paths()), [])

        try write("Desktop/app/package.json", "{}")
        try folder("Desktop/app/node_modules/x")
        XCTAssertEqual(ProjectCleaningService.artifactFolders(underRoots: roots.paths()).map(ProjectRoots.canonical),
                       [path("Desktop/app/node_modules")])
        XCTAssertEqual(CleaningCategory.development.removal, .trash)
    }

    // MARK: - Descoberta

    func testProjectsOpenedByOtherAppsAreDiscovered() throws {
        try folder("Clients/acme/ios")
        try folder("Clients/acme/web")
        try folder("Clients/beta/api")
        try folder("Clients/gamma")
        try folder("Clients/delta")

        // Xcode: DerivedData/<proj>/info.plist com o WorkspacePath.
        let info = try PropertyListSerialization.data(
            fromPropertyList: ["WorkspacePath": path("Clients/acme/ios/App.xcodeproj")], format: .xml, options: 0
        )
        try folder("Library/Developer/Xcode/DerivedData/App-abc")
        try info.write(to: home.appendingPathComponent("Library/Developer/Xcode/DerivedData/App-abc/info.plist"))
        // Cursor (família VS Code): workspaceStorage/<id>/workspace.json.
        try write("Library/Application Support/Cursor/User/workspaceStorage/1/workspace.json",
                  #"{"folder":"\#(URL(fileURLWithPath: path("Clients/acme/web")).absoluteString)"}"#)
        // JetBrains: recentProjects.xml com $USER_HOME$.
        try write("Library/Application Support/JetBrains/IntelliJIdea2026.3/options/recentProjects.xml",
                  #"<application><component><option name="additionalInfo"><map><entry key="$USER_HOME$/Clients/beta/api" /></map></option></component></application>"#)
        // git safe.directory.
        try write(".gitconfig", "[user]\n  name = X\n[safe]\n  directory = ~/Clients/gamma\n  directory = *\n")
        // Projeto recente que já não existe: ignorado.
        try write("Library/Application Support/Code/User/workspaceStorage/2/workspace.json",
                  #"{"folder":"file:///nowhere/at/all"}"#)

        let found = Dictionary(uniqueKeysWithValues: roots.roots().map { ($0.path, $0.source) })
        XCTAssertEqual(found, [
            path("Clients/acme/ios"): .xcode,
            path("Clients/acme/web"): .vscode,
            path("Clients/beta/api"): .jetbrains,
            path("Clients/gamma"): .git
        ])
    }

    /// Uma pasta dentro de outra da lista não é varrida duas vezes, e um
    /// projeto recente aberto na própria home não vira raiz.
    func testNestedRootsCollapseAndHomeIsNeverDiscovered() throws {
        try folder("Developer/web")
        try write("Library/Application Support/Code/User/workspaceStorage/1/workspace.json",
                  #"{"folder":"\#(URL(fileURLWithPath: path("Developer/web")).absoluteString)"}"#)
        try write("Library/Application Support/Code/User/workspaceStorage/2/workspace.json",
                  #"{"folder":"\#(home.absoluteString)"}"#)
        XCTAssertEqual(roots.roots(), [ProjectRoots.Root(path: path("Developer"), source: .common)])
    }

    /// Pasta de configuração da home aberta num editor não vira pasta de projeto.
    func testHiddenHomeFoldersOpenedInEditorsAreSkipped() throws {
        try folder(".config/nvim")
        try write("Library/Application Support/Code/User/workspaceStorage/1/workspace.json",
                  #"{"folder":"\#(URL(fileURLWithPath: path(".config/nvim")).absoluteString)"}"#)
        XCTAssertEqual(roots.paths(), [])
        XCTAssertNil(roots.add(path(".config/nvim")), "acrescentar à mão continua valendo")
        XCTAssertEqual(roots.paths(), [path(".config/nvim")])
    }

    /// Tirar uma pasta comum também tira os projetos descobertos dentro dela.
    func testRemovingAFolderAlsoHidesWhatWasDiscoveredInside() throws {
        try folder("Developer/web")
        try write("Library/Application Support/Code/User/workspaceStorage/1/workspace.json",
                  #"{"folder":"\#(URL(fileURLWithPath: path("Developer/web")).absoluteString)"}"#)
        roots.remove(path("Developer"))
        XCTAssertEqual(roots.paths(), [])
    }

    /// .NET lê os projetos das mesmas pastas.
    func testDotnetReadsProjectsFromTheSameRoots() throws {
        try write("source/repos/Api/Api.csproj", #"<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net9.0-ios</TargetFramework></PropertyGroup></Project>"#)
        XCTAssertEqual(roots.paths(), [path("source")])
        XCTAssertTrue(DotnetSdkCleaningService(projectRoots: roots.paths()).projectUsage().usesMobile)
        XCTAssertFalse(DotnetSdkCleaningService(projectRoots: []).projectUsage().usesMobile)
    }
}
