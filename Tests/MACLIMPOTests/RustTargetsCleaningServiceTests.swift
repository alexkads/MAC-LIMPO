import XCTest
@testable import MAC_LIMPO

final class RustTargetsCleaningServiceTests: XCTestCase {
    // MARK: - hostMountPoints

    /// Caso real que falhava: projeto em bind mount e volume nomeado em
    /// `/app/target` — a pasta `backend/target` do Mac é o ponto de montagem.
    func testVolumeOverBindMountMapsToHostTargetDir() {
        let output = """
        /recordarfotos-dev-api-1|bind|/Users/me/Projects/shop/backend|/app
        /recordarfotos-dev-api-1|volume|/var/lib/docker/volumes/dev_cargo-target/_data|/app/target
        /recordarfotos-dev-api-1|volume|/var/lib/docker/volumes/dev_uploads/_data|/data/uploads
        """
        let mounts = RustTargetsCleaningService.hostMountPoints(fromInspect: output)
        XCTAssertEqual(mounts, ["/Users/me/Projects/shop/backend/target": "recordarfotos-dev-api-1"])
    }

    func testHostMntPrefixIsStripped() {
        let output = """
        /web|bind|/host_mnt/Users/me/Projects/shop/frontend|/app
        /web|volume|/var/lib/docker/volumes/next/_data|/app/.next
        """
        let mounts = RustTargetsCleaningService.hostMountPoints(fromInspect: output)
        XCTAssertEqual(mounts["/Users/me/Projects/shop/frontend/.next"], "web")
    }

    func testMountsFromOtherContainersAndUnrelatedPathsAreIgnored() {
        let output = """
        /a|bind|/Users/me/proj|/app
        /b|volume|/var/lib/docker/volumes/x/_data|/app/target
        /a|volume|/var/lib/docker/volumes/y/_data|/application
        garbage line
        """
        XCTAssertTrue(RustTargetsCleaningService.hostMountPoints(fromInspect: output).isEmpty)
    }

    // MARK: - hiddenCargoTargets

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("rust-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return home
    }

    private func makeFolder(_ relativePath: String, in home: URL, tag: String? = nil, rustcInfo: Bool = false) throws {
        let folder = home.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let tag { try Data(tag.utf8).write(to: folder.appendingPathComponent("CACHEDIR.TAG")) }
        if rustcInfo { try Data("{}".utf8).write(to: folder.appendingPathComponent(".rustc_info.json")) }
    }

    private let cargoTag = "Signature: 8a477f597d28d172789f06886806bc55\n# This file is a cache directory tag created by cargo.\n"

    /// O caso real: `CARGO_TARGET_DIR` de instalador, com nome livre e sem `Cargo.toml`.
    func testFindsCargoTargetsInHiddenHomeFolders() throws {
        let home = try makeHome()
        try makeFolder(".vintagelightbox/target-gpui", in: home, tag: cargoTag, rustcInfo: true)
        try makeFolder(".vintagelightbox/fonte-gpui", in: home)
        try makeFolder(".direto", in: home, tag: cargoTag, rustcInfo: true)

        let found = RustTargetsCleaningService.hiddenCargoTargets(inHome: home.path)

        XCTAssertEqual(
            Set(found.map(\.displayName)),
            [".vintagelightbox/target-gpui", ".direto"]
        )
    }

    func testIgnoresWhatIsNotACargoTargetInHiddenFolders() throws {
        let home = try makeHome()
        // Tem a tag do cargo, mas é o cache de registry (categoria Cargo/Rust).
        try makeFolder(".cargo/registry", in: home, tag: cargoTag)
        // Tag de outra ferramenta.
        try makeFolder(".gradle/daemon", in: home, tag: "Signature: 8a477f597d28d172789f06886806bc55\n", rustcInfo: true)
        // Já está na Lixeira.
        try makeFolder(".Trash/target", in: home, tag: cargoTag, rustcInfo: true)
        // Pasta visível: não é o que esta busca rasa cobre.
        try makeFolder("Documentos/target", in: home, tag: cargoTag, rustcInfo: true)
        // Fundo demais.
        try makeFolder(".app/a/b/c/d/e/target", in: home, tag: cargoTag, rustcInfo: true)

        XCTAssertTrue(RustTargetsCleaningService.hiddenCargoTargets(inHome: home.path).isEmpty)
    }

    /// Worktrees de agentes na home ficam mais fundo que a busca antiga alcançava.
    func testFindsCargoTargetsInAgentWorktreesUnderHiddenHomeFolders() throws {
        let home = try makeHome()
        try makeFolder(".codex/worktrees/migracao/target", in: home, tag: cargoTag, rustcInfo: true)
        try makeFolder(".codex/worktrees/outra/crates/app/target", in: home, tag: cargoTag, rustcInfo: true)
        try makeFolder(".codex/worktrees/outra/node_modules/x/target", in: home, tag: cargoTag, rustcInfo: true)

        XCTAssertEqual(
            Set(RustTargetsCleaningService.hiddenCargoTargets(inHome: home.path).map(\.displayName)),
            [".codex/worktrees/migracao/target", ".codex/worktrees/outra/crates/app/target"]
        )
    }

    /// Scratchpads do Claude Code: só os parados há mais de uma hora entram.
    func testScratchpadTargetsNeedToBeIdle() throws {
        let tmp = try makeHome()
        let claude = tmp.appendingPathComponent("claude-501")
        try makeFolder("claude-501/proj/s1/scratchpad/target", in: tmp, tag: cargoTag, rustcInfo: true)
        try makeFolder("claude-501/proj/s2/scratchpad/cargo-target", in: tmp, tag: cargoTag, rustcInfo: true)
        try makeFolder("claude-501/proj/s2/scratchpad/cargo-target/debug/deps", in: tmp)
        let old = Date().addingTimeInterval(-7200)
        for path in ["proj/s1/scratchpad/target"] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: claude.appendingPathComponent(path).path)
        }
        let projects = try makeHome()
        let service = RustTargetsCleaningService(useTrash: false, projectRoot: projects.path, home: projects.path,
                                                 agentTempRoot: claude.path)

        let found = service.discoverTargetDirectories().map(\.path)

        let canonical = claude.resolvingSymlinksInPath().path
        XCTAssertEqual(found, [canonical + "/proj/s1/scratchpad/target"])
    }

    func testWorktreeManifestsInsideHiddenAgentFoldersAreDiscovered() throws {
        let root = try makeHome()
        for path in ["app/Cargo.toml", "app/.claude/worktrees/feat/Cargo.toml", "app/.codex/worktrees/x/Cargo.toml",
                     "app/.hidden/Cargo.toml"] {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("[package]\n".utf8).write(to: url)
        }
        let canonical = root.resolvingSymlinksInPath().path

        XCTAssertEqual(Set(RustTargetsCleaningService.projectManifests(under: root.path)), [
            canonical + "/app/Cargo.toml",
            canonical + "/app/.claude/worktrees/feat/Cargo.toml",
            canonical + "/app/.codex/worktrees/x/Cargo.toml"
        ])
        XCTAssertTrue(RustTargetsCleaningService.isInsideWorktreeContainer(
            canonical + "/app/.claude/worktrees/feat/target", under: canonical))
        XCTAssertFalse(RustTargetsCleaningService.isInsideWorktreeContainer(canonical + "/app/target", under: canonical))
    }

    func testDoesNotFollowSymlinksOutOfHiddenFolders() throws {
        let home = try makeHome()
        let elsewhere = try makeHome()
        try makeFolder("target", in: elsewhere, tag: cargoTag, rustcInfo: true)
        try makeFolder(".app", in: home)
        try FileManager.default.createSymbolicLink(
            at: home.appendingPathComponent(".app/target"),
            withDestinationURL: elsewhere.appendingPathComponent("target")
        )

        XCTAssertTrue(RustTargetsCleaningService.hiddenCargoTargets(inHome: home.path).isEmpty)
    }

    // MARK: - isBuildInProgress

    // MARK: - Worktrees e build-dir global

    private func age(_ path: String, days: Double) throws {
        let old = Date().addingTimeInterval(-days * 24 * 3600)
        let inside = try FileManager.default.subpathsOfDirectory(atPath: path).map { path + "/" + $0 }
        for item in inside + [path] { try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: item) }
    }

    /// Worktree apagada sem `cargo clean`: a pasta do hash fica para sempre.
    func testOrphanBuildDirectoriesAreFoundOnlyWhenUnknownAndIdle() throws {
        let home = try makeHome()
        for path in ["build/aa/00000000000001", "build/aa/00000000000002", "build/bb/00000000000003", "build/xyz/00000000000004"] {
            try makeFolder(path, in: home, tag: cargoTag, rustcInfo: true)
        }
        try makeFolder("build/aa/00000000000005", in: home)
        let build = home.path + "/build"
        for path in ["/aa/00000000000001", "/aa/00000000000002", "/xyz/00000000000004", "/aa/00000000000005"] {
            try age(build + path, days: 20)
        }
        let known = URL(fileURLWithPath: build + "/aa/00000000000002").resolvingSymlinksInPath().path

        let found = RustTargetsCleaningService.orphanBuildDirectories(cargoHome: home.path, known: [known], idleFor: 14 * 24 * 3600)

        XCTAssertEqual(found, [build + "/aa/00000000000001"], "in use, recent, not a hash or not a Cargo cache")
    }

    /// `git worktree add` numa pasta oculta (`RecordarFotos/.wt-vlb-projetor-63`):
    /// sem varrê-la, o build-dir dela ficava sem dono e sumia por 14 dias.
    func testHiddenGitWorktreesAreDiscoveredAndTreatedAsWorktrees() throws {
        let root = try makeHome()
        for path in ["app/Cargo.toml", "app/.wt-feature/Cargo.toml", "app/.hidden/Cargo.toml", "app-worktrees/x/Cargo.toml"] {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("[package]\n".utf8).write(to: url)
        }
        for checkout in ["app/.wt-feature", "app-worktrees/x"] {
            try Data("gitdir: /repo/.git/worktrees/x\n".utf8).write(to: root.appendingPathComponent(checkout + "/.git"))
        }
        let canonical = root.resolvingSymlinksInPath().path

        XCTAssertEqual(Set(RustTargetsCleaningService.projectManifests(under: root.path)), [
            canonical + "/app/Cargo.toml",
            canonical + "/app/.wt-feature/Cargo.toml",
            canonical + "/app-worktrees/x/Cargo.toml"
        ])
        XCTAssertTrue(RustTargetsCleaningService.isInsideWorktreeContainer(canonical + "/app/.wt-feature/target", under: canonical))
        XCTAssertTrue(RustTargetsCleaningService.isInsideWorktreeContainer(canonical + "/app-worktrees/x/target", under: canonical))
        XCTAssertFalse(RustTargetsCleaningService.isInsideWorktreeContainer(canonical + "/app/target", under: canonical))
    }

    /// O que fica de fora aparece com o motivo, em vez de sumir da lista.
    func testRecentUnclaimedBuildDirectoryIsReportedAsKept() throws {
        let cargoHome = try makeHome()
        let projects = try makeHome()
        try makeFolder("build/aa/00000000000001", in: cargoHome, tag: cargoTag, rustcInfo: true)
        try makeFolder("build/bb/00000000000002", in: cargoHome, tag: cargoTag, rustcInfo: true)
        try age(cargoHome.path + "/build/bb/00000000000002", days: 20)
        let service = RustTargetsCleaningService(useTrash: false, projectRoot: projects.path, home: projects.path,
                                                 agentTempRoot: projects.path + "/none",
                                                 cargoEnvironment: ["CARGO_HOME": cargoHome.path])

        let discovery = service.discover()

        XCTAssertEqual(discovery.plans.map(\.path), [cargoHome.path + "/build/bb/00000000000002"])
        XCTAssertEqual(discovery.kept.map(\.paths), [[cargoHome.path + "/build/aa/00000000000001"]])
        guard case .unclaimedRecent = discovery.kept.first?.reason else { return XCTFail("motivo errado") }
    }

    func testKeptItemsShowInTheHelpTextWithALimit() {
        var result = ScanResult(category: .rustTargets, estimatedSize: 10, itemCount: 1, items: [])
        XCTAssertNil(result.keptSummary)
        XCTAssertEqual(result.helpText(description: "desc"), "desc")

        result.keptSize = 5_000_000_000
        result.keptItems = (1...14).map { "item \($0)" }
        XCTAssertNotNil(result.keptSummary)
        let help = result.helpText(description: "desc", limit: 12)
        XCTAssertTrue(help.contains("• item 12"))
        XCTAssertFalse(help.contains("• item 13"))
        XCTAssertTrue(help.contains("2"), "resume os que não couberam")
        XCTAssertEqual(result.estimatedSize, 10, "o que fica de fora não entra no total")
    }

    func testMainCheckoutAndWorktreeAreTheSameWorkspace() throws {
        let home = try makeHome()
        for path in ["repo/.git/worktrees/feat", "repo/backend", "feat/backend", "alone/.git", "loose"] { try makeFolder(path, in: home) }
        try Data("gitdir: \(home.path)/repo/.git/worktrees/feat\n".utf8).write(to: home.appendingPathComponent("feat/.git"))
        let key = { RustTargetsCleaningService.sharedWorkspace(of: home.path + "/" + $0) }

        XCTAssertNotNil(key("repo/backend"))
        XCTAssertEqual(key("repo/backend"), key("feat/backend"))
        XCTAssertNotEqual(key("repo"), key("repo/backend"))
        XCTAssertNil(key("alone"), "without worktrees there is nothing to copy to")
        XCTAssertNil(key("loose"))
    }

    func testOnlyTheNewestRecentCacheOfEachWorkspaceIsKept() throws {
        let home = try makeHome()
        let ages: [(name: String, days: Double, key: String?)] = [
            ("main", 5, "a"), ("feat", 1, "a"), ("stale", 20, "b"), ("single", 0, nil)
        ]
        let plans = try ages.map { item -> RustTargetsCleaningService.TargetPlan in
            try makeFolder(item.name + "/debug/deps", in: home)
            try age(home.path + "/" + item.name, days: item.days)
            return .init(path: home.path + "/" + item.name, displayName: item.name, manifestPath: nil, workingDirectory: nil,
                         sharedWorkspace: item.key)
        }
        XCTAssertEqual(RustTargetsCleaningService.worktreeSources(among: plans, usedWithin: 14 * 24 * 3600), [home.path + "/feat"])
    }

    /// `cargo check` recente segura só o `.cargo-build-lock`.
    func testBuildLockCountsAsBuildInProgress() throws {
        let home = try makeHome()
        try makeFolder("target/instalador", in: home)
        let target = home.appendingPathComponent("target")
        let lock = target.appendingPathComponent("instalador/.cargo-build-lock")
        try Data().write(to: lock)

        let service = RustTargetsCleaningService(useTrash: false)
        XCTAssertFalse(service.isBuildInProgress(targetPath: target.path))

        let descriptor = open(lock.path, O_RDONLY)
        defer { close(descriptor) }
        XCTAssertEqual(flock(descriptor, LOCK_EX), 0)
        XCTAssertTrue(service.isBuildInProgress(targetPath: target.path))
    }

    // MARK: - emptyDirectory

    func testEmptyDirectoryKeepsFolderAndRemovesEverythingInside() throws {
        let fileManager = FileManager.default
        let target = fileManager.temporaryDirectory
            .appendingPathComponent("rust-target-\(UUID().uuidString)")
            .appendingPathComponent("target")
        try fileManager.createDirectory(at: target.appendingPathComponent("debug/deps"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: target.appendingPathComponent("debug/deps/libfoo.rlib"))
        try Data("{}".utf8).write(to: target.appendingPathComponent(".rustc_info.json"))
        try Data("Signature".utf8).write(to: target.appendingPathComponent("CACHEDIR.TAG"))
        defer { try? fileManager.removeItem(at: target.deletingLastPathComponent()) }

        let failures = RustTargetsCleaningService(useTrash: false).emptyDirectory(atPath: target.path)

        XCTAssertTrue(failures.isEmpty)
        XCTAssertTrue(fileManager.fileExists(atPath: target.path), "a pasta target/ deve continuar existindo")
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: target.path), [], "inclusive arquivos ocultos")
    }
    // MARK: - Cargo integration (temporary projects only)

    private func write(_ relative: String, _ text: String, in root: URL) throws {
        let file = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    /// `CARGO_HOME` temporário: o `~/.cargo/config.toml` de quem roda os testes
    /// (ex.: um `build-dir` global) não pode mudar onde o Cargo grava.
    private func cargoService(in root: URL, cargoHome: URL? = nil) throws -> RustTargetsCleaningService {
        let isolatedHome = try cargoHome ?? makeHome()
        let service = RustTargetsCleaningService(useTrash: false, projectRoot: root.path, home: root.path,
                                                 cargoEnvironment: ["CARGO_HOME": isolatedHome.path])
        let result = service.runCargo(["--version"], at: root.path)
        guard result.exitCode == 0 else { throw XCTSkip("Cargo is not installed: \(result.error)") }
        if ProcessInfo.processInfo.environment["CARGO_TARGET_DIR"] != nil {
            throw XCTSkip("Host overrides the test project's Cargo target directory")
        }
        return service
    }

    func testRealWorkspaceBuildScanAndCargoClean() async throws {
        let root = try makeHome().appendingPathComponent("workspace with 'quotes'")
        try write("Cargo.toml", "[workspace]\nmembers=[\"crates/one\",\"crates/two\"]\nresolver=\"2\"\n", in: root)
        for name in ["one", "two"] {
            try write("crates/\(name)/Cargo.toml", "[package]\nname=\"\(name)\"\nversion=\"0.1.0\"\nedition=\"2021\"\n", in: root)
            try write("crates/\(name)/src/main.rs", "fn main() { println!(\"ok\"); }", in: root)
        }
        try write(".cargo/config.toml", "[build]\ntarget-dir=\"custom-output\"\n", in: root)
        let service = try cargoService(in: root)
        let built = service.runCargo(["build", "--offline"], at: root.path, timeout: 60)
        XCTAssertEqual(built.exitCode, 0, built.error)
        let lockfile = try Data(contentsOf: root.appendingPathComponent("Cargo.lock"))
        let source = try Data(contentsOf: root.appendingPathComponent("crates/one/src/main.rs"))
        let plans = service.discoverTargetDirectories()
        XCTAssertEqual(plans.count, 1, "workspace members must share one cleanup")
        let plan = try XCTUnwrap(plans.first)
        XCTAssertEqual(plan.path, root.appendingPathComponent("custom-output").resolvingSymlinksInPath().path)
        XCTAssertNotNil(plan.manifestPath)
        let scan = await service.scan(progress: nil)
        XCTAssertGreaterThan(scan.estimatedSize, 0)
        XCTAssertLessThan(scan.estimatedSize, 50 * 1024 * 1024, "small builds must also be visible")
        XCTAssertEqual(scan.pathSizes.count, 1)

        let buildLock = root.appendingPathComponent("custom-output/debug/.cargo-build-lock")
        if !FileManager.default.fileExists(atPath: buildLock.path) { try Data().write(to: buildLock) }
        let descriptor = open(buildLock.path, O_RDONLY)
        defer { close(descriptor) }
        XCTAssertEqual(flock(descriptor, LOCK_EX), 0)
        let busyScan = await service.scan(progress: nil)
        XCTAssertEqual(busyScan.estimatedSize, 0, "busy build must not inflate cleanable total")
        let busyClean = await service.clean()
        XCTAssertFalse(busyClean.success)
        XCTAssertTrue(FileManager.default.fileExists(atPath: plan.path))
        flock(descriptor, LOCK_UN)

        let cleaned = await service.clean()
        XCTAssertTrue(cleaned.success, cleaned.errors.joined(separator: "\n"))
        XCTAssertGreaterThan(cleaned.bytesRemoved, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plan.path), "real cargo clean removes its output directory")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Cargo.lock")), lockfile)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("crates/one/src/main.rs")), source)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(".cargo/config.toml").path))
    }

    /// Layout do `build-dir` global (`{cargo-cache-home}/build/{workspace-path-hash}`):
    /// o peso fica em `$CARGO_HOME/build/<hash>` e o `target/` só tem os produtos
    /// finais. As duas pastas são um item só, travado por um build em qualquer
    /// uma delas, e um `cargo clean` limpa as duas.
    func testGlobalBuildDirIsCleanedTogetherWithTarget() async throws {
        let cargoHome = try makeHome()
        try write("config.toml", "[build]\nbuild-dir = \"{cargo-cache-home}/build/{workspace-path-hash}\"\n", in: cargoHome)
        let root = try makeHome().appendingPathComponent("app")
        try write("Cargo.toml", "[workspace]\nmembers=[\"crates/one\",\"crates/two\"]\nresolver=\"2\"\n", in: root)
        for name in ["one", "two"] {
            try write("crates/\(name)/Cargo.toml", "[package]\nname=\"\(name)\"\nversion=\"0.1.0\"\nedition=\"2021\"\n", in: root)
            try write("crates/\(name)/src/main.rs", "fn main() { println!(\"ok\"); }", in: root)
        }
        let service = try cargoService(in: root, cargoHome: cargoHome)
        let built = service.runCargo(["build", "--offline"], at: root.path, timeout: 60)
        XCTAssertEqual(built.exitCode, 0, built.error)

        let plans = service.discoverTargetDirectories()
        XCTAssertEqual(plans.count, 1, "target/ and build-dir are one workspace")
        let plan = try XCTUnwrap(plans.first)
        let cargoBuild = cargoHome.appendingPathComponent("build").resolvingSymlinksInPath().path
        XCTAssertEqual(plan.path, root.appendingPathComponent("target").resolvingSymlinksInPath().path)
        let buildPath = try XCTUnwrap(plan.buildPath, "build-dir must be part of the plan")
        XCTAssertTrue(ScanResult.containsPath(buildPath, in: cargoBuild), buildPath)
        XCTAssertTrue(plan.usesCargoClean)

        let scan = await service.scan(progress: nil)
        XCTAssertEqual(Set(scan.pathSizes.keys), Set([plan.path, buildPath]))
        XCTAssertGreaterThan(scan.pathSizes[buildPath] ?? 0, 0, "the heavy part lives in build-dir")

        // `cargo check` com build-dir trava só o lock do build-dir.
        let buildLock = URL(fileURLWithPath: buildPath).appendingPathComponent("debug/.cargo-build-lock")
        if !FileManager.default.fileExists(atPath: buildLock.path) { try Data().write(to: buildLock) }
        let descriptor = open(buildLock.path, O_RDONLY)
        defer { close(descriptor) }
        XCTAssertEqual(flock(descriptor, LOCK_EX), 0)
        let busyScan = await service.scan(progress: nil)
        XCTAssertEqual(busyScan.estimatedSize, 0, "a build in build-dir makes the whole workspace busy")
        let busyClean = await service.clean()
        XCTAssertFalse(busyClean.success)
        XCTAssertTrue(FileManager.default.fileExists(atPath: plan.path), "target/ must survive a build running in build-dir")
        flock(descriptor, LOCK_UN)

        let cleaned = await service.clean()
        XCTAssertTrue(cleaned.success, cleaned.errors.joined(separator: "\n"))
        XCTAssertEqual(cleaned.filesRemoved, 1, "one cleanup for the workspace")
        XCTAssertFalse(FileManager.default.fileExists(atPath: plan.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: buildPath), "cargo clean removes the build-dir too")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("crates/one/src/main.rs").path))
    }

    func testCleanPinsOutputEvenWhenConfigurationChanges() throws {
        let root = try makeHome()
        try write("Cargo.toml", "[package]\nname=\"pin_outputs\"\nversion=\"0.1.0\"\nedition=\"2021\"\n", in: root)
        try write("src/main.rs", "fn main() {}", in: root)
        try write(".cargo/config.toml", "[build]\ntarget-dir=\"unmeasured\"\nbuild-dir=\"unmeasured\"\n", in: root)
        try makeFolder("selected", in: root, tag: cargoTag, rustcInfo: true)
        try write("selected/debug/artifact", "regenerable", in: root)
        try makeFolder("unmeasured", in: root, tag: cargoTag, rustcInfo: true)
        try write("unmeasured/preserve", "not selected by scan", in: root)
        let service = try cargoService(in: root)
        let result = service.cleanWithCargo(targetPath: root.appendingPathComponent("selected").path,
            manifestPath: root.appendingPathComponent("Cargo.toml").path, workingDirectory: root.path)
        XCTAssertEqual(result.exitCode, 0, result.error)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("selected/debug/artifact").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("unmeasured/preserve").path))
    }

    func testSourceDirectoryAndInvalidCachesAreNeverCleaned() throws {
        let root = try makeHome()
        try write("Cargo.toml", "[package]\nname=\"keep_source\"\nversion=\"0.1.0\"\nedition=\"2021\"\n", in: root)
        try write("src/main.rs", "fn main() {}", in: root)
        try write(".cargo/config.toml", "[build]\ntarget-dir=\".\"\n", in: root)
        try write("CACHEDIR.TAG", cargoTag, in: root)
        let service = try cargoService(in: root)
        XCTAssertTrue(service.discoverTargetDirectories().isEmpty)
        try makeFolder("src", in: root, tag: cargoTag, rustcInfo: true)
        let sourceResult = service.cleanWithCargo(targetPath: root.appendingPathComponent("src").path,
            manifestPath: root.appendingPathComponent("Cargo.toml").path, workingDirectory: root.path)
        XCTAssertNotEqual(sourceResult.exitCode, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("src/main.rs").path))
        let invalid = root.appendingPathComponent("unmarked")
        try write("unmarked/keep", "source", in: root)
        let result = service.cleanWithCargo(targetPath: invalid.path,
            manifestPath: root.appendingPathComponent("Cargo.toml").path, workingDirectory: root.path)
        XCTAssertNotEqual(result.exitCode, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: invalid.appendingPathComponent("keep").path))
    }

    func testManifestDiscoverySkipsDependenciesBuildsAndSymlinks() throws {
        let root = try makeHome()
        try write("Cargo.toml", "root", in: root)
        try write("web/src-tauri/Cargo.toml", "tauri", in: root)
        try write("node_modules/dependency/Cargo.toml", "dependency", in: root)
        try write("target/generated/Cargo.toml", "generated", in: root)
        let elsewhere = try makeHome()
        try write("Cargo.toml", "outside", in: elsewhere)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked"), withDestinationURL: elsewhere)
        let manifests = RustTargetsCleaningService.projectManifests(under: root.path)
        XCTAssertEqual(Set(manifests), [root.appendingPathComponent("Cargo.toml").resolvingSymlinksInPath().path,
                                      root.appendingPathComponent("web/src-tauri/Cargo.toml").resolvingSymlinksInPath().path])
    }

    func testRootLevelCargoLockProtectsCache() throws {
        let root = try makeHome()
        try write("target/.cargo-artifact-lock", "", in: root)
        let lock = root.appendingPathComponent("target/.cargo-artifact-lock")
        let descriptor = open(lock.path, O_RDONLY)
        defer { close(descriptor) }
        XCTAssertEqual(flock(descriptor, LOCK_EX), 0)
        XCTAssertTrue(RustTargetsCleaningService(useTrash: false).isBuildInProgress(targetPath: root.appendingPathComponent("target").path))
    }

    func testUnavailableToolchainKeepsConventionalCacheVisibleWithoutInstalling() async throws {
        let root = try makeHome()
        let service = try cargoService(in: root)
        try write("Cargo.toml", "[package]\nname=\"missing_toolchain\"\nversion=\"0.1.0\"\nedition=\"2021\"\n", in: root)
        try write("src/main.rs", "fn main() {}", in: root)
        try write("rust-toolchain.toml", "[toolchain]\nchannel=\"maclimpo-unavailable-toolchain\"\n", in: root)
        try makeFolder("target", in: root, tag: cargoTag, rustcInfo: true)
        try write("target/debug/artifact", "regenerable", in: root)
        let plans = service.discoverTargetDirectories()
        XCTAssertEqual(plans.count, 1)
        XCTAssertNil(plans.first?.manifestPath, "unavailable Cargo must use the reversible fallback")
        let scan = await service.scan(progress: nil)
        XCTAssertGreaterThan(scan.estimatedSize, 0)
    }

    func testCancelledDiscoveryDoesNotInvokeCargo() throws {
        let root = try makeHome()
        try write("Cargo.toml", "irrelevant", in: root)
        let flag = CancellationFlag()
        flag.cancel()
        XCTAssertTrue(RustTargetsCleaningService(useTrash: false, projectRoot: root.path, home: root.path)
            .discoverTargetDirectories(cancellation: flag).isEmpty)
    }

    func testSeparateBuildDirectoryJoinsTargetWithoutRustcInfo() throws {
        let root = try makeHome()
        try write("Cargo.toml", "[package]\nname=\"split_cache\"\nversion=\"0.1.0\"\nedition=\"2021\"\n", in: root)
        try write("src/main.rs", "fn main() {}", in: root)
        try write(".cargo/config.toml", "[build]\ntarget-dir=\"output\"\nbuild-dir=\"intermediate\"\n", in: root)
        let service = try cargoService(in: root)
        let result = service.runCargo(["metadata", "--offline", "--no-deps", "--format-version", "1"], at: root.path)
        let json = try JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any]
        guard let buildDirectory = json?["build_directory"] as? String,
              buildDirectory.hasSuffix("/intermediate") else { throw XCTSkip("This Cargo does not expose separate build directories") }
        try makeFolder("output", in: root, tag: cargoTag, rustcInfo: true)
        try makeFolder("intermediate", in: root, tag: cargoTag)
        let plans = service.discoverTargetDirectories()
        XCTAssertEqual(plans.count, 1, "target-dir and build-dir are one cleanup")
        XCTAssertEqual(Set(plans.flatMap(\.paths)),
                       Set(["output", "intermediate"].map { root.appendingPathComponent($0).resolvingSymlinksInPath().path }))
    }

    func testLegacyCacheWithoutTagIsVisibleAndUsesContentsCleanup() async throws {
        let root = try makeHome()
        try write("Cargo.toml", "[package]\nname=\"legacy_build\"\nversion=\"0.1.0\"\nedition=\"2021\"\n", in: root)
        try write("src/main.rs", "fn main() {}", in: root)
        try write("target/.rustc_info.json", #"{"rustc_fingerprint":123,"outputs":{}}"#, in: root)
        try write("target/debug/deps/old.rlib", "regenerable", in: root)
        let service = try cargoService(in: root)
        let plans = service.discoverTargetDirectories()
        XCTAssertEqual(plans.count, 1)
        XCTAssertNotNil(plans.first?.manifestPath)
        XCTAssertFalse(try XCTUnwrap(plans.first).usesCargoClean)
        let scan = await service.scan(progress: nil)
        XCTAssertGreaterThan(scan.estimatedSize, 0)
        let result = await service.clean()
        XCTAssertTrue(result.success, result.errors.joined(separator: "\n"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("target").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("target/debug/deps/old.rlib").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("target/CACHEDIR.TAG").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("src/main.rs").path))
    }

}
