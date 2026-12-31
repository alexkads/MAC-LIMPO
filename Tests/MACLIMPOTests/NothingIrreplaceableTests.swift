import XCTest
@testable import MAC_LIMPO

/// Só sai o que volta: o Limpar Tudo não leva dado que nenhuma ferramenta recria,
/// nem o que está em uso.
final class NothingIrreplaceableTests: XCTestCase {
    private let fm = FileManager.default
    private var home: URL!

    override func setUpWithError() throws {
        home = fm.temporaryDirectory.appendingPathComponent("maclimpo-home-\(UUID().uuidString)").resolvingSymlinksInPath()
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: home) }

    private func path(_ relative: String) -> String { home.path + "/" + relative }

    private func write(_ relative: String) throws {
        let url = home.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 8192).write(to: url)
    }

    private func node(in relative: String) -> RunningProcess {
        RunningProcess(executable: "/opt/homebrew/bin/node", arguments: ["node", path(relative)])
    }

    // MARK: - System Data

    func testSystemDataTakesOnlyCachesByConvention() throws {
        let caches = ["com.spotify.client", "SiriTTS", "com.apple.dt.Xcode"]
        let data = ["JetBrains", "Adobe InDesign", "ms-playwright-mcp", "pypoetry", "CloudKit", "com.apple.bird",
                    "com.apple.cloudd", "com.apple.nsurlsessiond", "com.alexkads.MAC-LIMPO", "MAC-LIMPO-build"]
        for name in caches + data { try write("Library/Caches/\(name)/x") }
        for name in ["uv", "huggingface", "lm-studio", "zsh"] { try write(".cache/\(name)/x") }
        for folder in ["Library/Dictionaries", "Library/Speech", "Library/Saved Application State", "Library/Mail Downloads",
                       "Library/Logs/MAC-LIMPO", "Library/Application Support/CloudDocs/session/db",
                       "Library/Developer/Xcode/DerivedData/App", "Library/Containers/com.apple.CloudDocs.x/Data/Library/Caches"] {
            try write(folder + "/x")
        }
        try write("Library/Containers/com.notas.app/Data/Library/Caches/x")
        try write("Library/Containers/com.notas.app/Data/Library/Saved Application State/x")

        let plan = SystemDataCleaningService.plan(home: home.path, activity: Activity(), hasFullDiskAccess: true)
        let found = Set(plan.map(\.path).filter { $0.hasPrefix(home.path) }.map { String($0.dropFirst(home.path.count + 1)) })
        XCTAssertEqual(found, Set(caches.map { "Library/Caches/" + $0 }
                + [".cache/uv", "Library/Containers/com.notas.app/Data/Library/Caches"]))
        let locked = SystemDataCleaningService.plan(home: home.path, activity: Activity(), hasFullDiskAccess: false)
        XCTAssertFalse(locked.contains { $0.path.contains("/Containers/") })
    }

    func testSystemDataKeepsOpenAppsAndRunningTools() throws {
        for name in ["com.spotify.client", "com.fechado.app"] { try write("Library/Caches/\(name)/x") }
        try write(".cache/uv/archive/bin/python")
        let activity = Activity(
            apps: ["com.spotify.client.helper"],
            processes: [RunningProcess(executable: path(".cache/uv/archive/bin/python"), arguments: ["python"])]
        )
        let plan = SystemDataCleaningService.plan(home: home.path, activity: activity, hasFullDiskAccess: false)
            .filter { $0.path.hasPrefix(home.path) }
        XCTAssertEqual(plan.filter { $0.user == nil }.map { ($0.path as NSString).lastPathComponent }, ["com.fechado.app"])
        XCTAssertEqual(plan.filter { $0.user != nil }.count, 2)
    }

    // MARK: - Em uso

    func testPathBasedServicesKeepWhatAProcessUses() async throws {
        try write("cache/livre/x")
        try write("cache/usado/x")
        let running = node(in: "cache/usado/servidor.js")
        let service = PathBasedCleaningService(
            category: .playwright, targets: [CleanTarget(path("cache"), strategy: .removeContents)], useTrash: false,
            activity: { Activity(processes: [running]) }
        )
        let scan = await service.scan(progress: nil)
        XCTAssertEqual(Array(scan.pathSizes.keys), [path("cache/livre")])
        XCTAssertEqual(scan.keptItems.count, 1)
        XCTAssertTrue(scan.keptItems[0].contains("node"), scan.keptItems[0])
        let result = await service.clean()
        XCTAssertEqual(result.bytesRemoved, scan.estimatedSize)
        XCTAssertTrue(fm.fileExists(atPath: path("cache/usado/x")))
        XCTAssertFalse(fm.fileExists(atPath: path("cache/livre")))
    }

    func testAShellThatOnlyMentionsAPathDoesNotUseIt() {
        let script = RunningProcess(executable: "/bin/zsh", arguments: ["zsh", "-c", "ls /a/cache/x"])
        XCTAssertFalse(script.uses("/a/cache"))
        XCTAssertTrue(RunningProcess(executable: "/a/cache/bin/x", arguments: []).uses("/a/cache"))
        XCTAssertTrue(RunningProcess(executable: "/b", arguments: ["--dir=/a/cache"]).uses("/a/cache"))
        XCTAssertFalse(RunningProcess(executable: "/b", arguments: ["/a/cache2/x"]).uses("/a/cache"))
        XCTAssertNotNil(Activity(processes: nil).user(of: "/a"), "sem lista de processos, tudo conta como em uso")
    }

    func testDerivedDataStaysDuringABuild() {
        let build = Activity(processes: [RunningProcess(executable: "/usr/bin/xcodebuild", arguments: ["test"])])
        XCTAssertNotNil(XcodeCacheCleaningService.user(of: "/h/Xcode/DerivedData", activity: build))
        XCTAssertNil(XcodeCacheCleaningService.user(of: "/h/Xcode/DerivedData", activity: Activity()))
    }

    // MARK: - Dados que pareciam cache

    func testDataFoldersAreNotTargets() {
        let services = CleaningServiceRegistry.shared.services.values.compactMap { $0 as? PathBasedCleaningService }
        let targets = services.flatMap(\.targets).map(\.path)
        XCTAssertFalse(targets.isEmpty)
        for data in ["podcasts/Documents", "Postman/Partitions", "Insomnia/Partitions", "Slack/Local Storage", "Claude/vm_bundles",
                     ".gemini/antigravity-backup", ".tabnine", "Application Support/github-copilot",
                     "Application Support/Codeium", "Application Support/Amazon Q", "Caches/ms-playwright"] {
            XCTAssertFalse(targets.contains { $0.hasSuffix(data) }, data)
        }
    }

    func testJetBrainsKeepsSettingsAndLocalHistory() throws {
        try write("Library/Application Support/JetBrains/WebStorm2025.1/scratches/a.sql")
        try write("Library/Application Support/JetBrains/WebStorm2026.1/x")
        try write("Library/Caches/JetBrains/WebStorm2026.1/LocalHistory/changes")
        try write("Library/Caches/JetBrains/WebStorm2026.1/caches/x")
        XCTAssertEqual(IDECacheCleaningService.jetBrainsPaths(home: home.path, activity: Activity()),
                       [path("Library/Caches/JetBrains/WebStorm2026.1/caches")])
        XCTAssertEqual(IDECacheCleaningService.jetBrainsPaths(home: home.path, activity: Activity(apps: ["com.jetbrains.webstorm"])), [])
    }

    func testNodeVersionWithGlobalPackagesIsKept() throws {
        for package in ["npm", "corepack", "vercel"] { try write("v22/lib/node_modules/\(package)/package.json") }
        try write("v20/lib/node_modules/npm/package.json")
        func packages(_ name: String) -> [String] {
            NodeVersionManagers.globalPackages(.init(manager: .nvm, name: name, path: path(name)))
        }
        XCTAssertEqual(packages("v22"), ["vercel"])
        XCTAssertEqual(packages("v20"), [])
    }

    // MARK: - Docker e jobs

    func testDockerOnlyRunsOnThisMac() {
        XCTAssertTrue(DockerCleaningService.isLocal(endpoint: "unix:///var/run/docker.sock"))
        for remote in ["ssh://servidor", "tcp://10.0.0.2:2376", "", nil] {
            XCTAssertFalse(DockerCleaningService.isLocal(endpoint: remote), remote ?? "nil")
        }
    }

    func testJobWildcardCannotReachProtectedFolders() {
        func reaches(_ path: String) -> Bool {
            CleaningJob.protectedSubtrees.contains {
                CleaningJob.pattern(path.split(separator: "/").map(String.init), reaches: $0)
            }
        }
        XCTAssertTrue(reaches("Library/*"))
        XCTAssertTrue(reaches("Library/M*/V10"))
        XCTAssertTrue(reaches("Library/Group*/x/Data"))
        XCTAssertFalse(reaches("Library/Caches/*"))
        XCTAssertFalse(reaches("Projects/*/build"))
    }
}
