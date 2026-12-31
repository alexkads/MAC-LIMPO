import XCTest
@testable import MAC_LIMPO

/// Que pastas de projeto contam como artefato de build.
final class ProjectCleaningServiceTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("maclimpo-projects-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    private func make(_ relPath: String) throws {
        let url = root.appendingPathComponent(relPath)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    /// "pai/pasta" de cada artefato encontrado.
    private func artifacts() -> [String] {
        ProjectCleaningService.artifactFolders(under: root.path).map { path in
            let url = URL(fileURLWithPath: path)
            return "\(url.deletingLastPathComponent().lastPathComponent)/\(url.lastPathComponent)"
        }
    }

    func testOnlyFoldersProvenByTheirEcosystemMarker() throws {
        try make("web/package.json")
        try make("web/node_modules/left-pad/index.js")
        try make("web/node_modules/left-pad/node_modules/inner/index.js")
        // electron-builder: recursos versionados em build/; libs que versionam dist/
        try make("web/build/icon.icns")
        try make("web/dist/bundle.js")
        try make("android/app/build.gradle")
        try make("android/app/build/outputs/app.apk")
        try make("mobile/pubspec.yaml")
        try make("mobile/build/ios/Runner.app.zip")
        try make("py/pyproject.toml")
        try make("py/dist/pkg-1.0.whl")
        try make("loose/node_modules/x/index.js")
        try make("cmake/build/CMakeCache.txt")

        XCTAssertEqual(
            artifacts().sorted(),
            ["app/build", "mobile/build", "py/dist", "web/node_modules"]
        )
    }

    func testNextRequiresDependencyAndSkipsLockedBuilds() throws {
        try make("next/package.json")
        try Data(#"{"dependencies":{"next":"16"}}"#.utf8).write(to: root.appendingPathComponent("next/package.json"))
        try make("next/.next/cache/data")
        try make("plain/package.json")
        try make("plain/.next/cache/data")
        XCTAssertEqual(artifacts(), ["next/.next"])
        try make("next/.next/dev/lock")
        XCTAssertEqual(artifacts(), [])
    }

    func testDotnetRequiresProjectFileAndDoesNotSelectArbitraryBinFolders() throws {
        try make("api/Api.csproj")
        try make("api/bin/Debug/app.dll")
        try make("api/obj/project.assets.json")
        try make("scripts/bin/tool")
        try make("loose/obj/data")
        try make("fake/Fake.csproj/file") // diretório não é manifesto
        try make("fake/bin/data")
        XCTAssertEqual(artifacts().sorted(), ["api/bin", "api/obj"])
    }

    func testSwiftOnlySelectsProductsAndPreservesDependencySources() throws {
        try make("swift/Package.swift")
        try make("swift/.build/arm64-apple-macosx/debug/App")
        try make("swift/.build/arm64-apple-macosx/release/App")
        try make("swift/.build/checkouts/Dependency/local-edit.swift")
        try make("swift/.build/editables/Dependency/local-edit.swift")
        try make("swift/.build/workspace-state.json")
        try make("swift/Packages/Dependency/local-edit.swift")
        let paths = ProjectCleaningService.artifactFolders(under: root.path)
        XCTAssertEqual(paths.map { URL(fileURLWithPath: $0).lastPathComponent }.sorted(), ["debug", "release"])
        XCTAssertTrue(FileManager.default
            .fileExists(atPath: root.appendingPathComponent("swift/.build/checkouts/Dependency/local-edit.swift").path))
    }

    func testActiveProjectsAndMonoreposArePreserved() throws {
        try make("mono/api/Api.csproj")
        try make("mono/api/bin/app.dll")
        let mono = root.appendingPathComponent("mono").resolvingSymlinksInPath().path
        XCTAssertEqual(ProjectCleaningService.artifactFolders(under: root.path, activeProjectPaths: [mono]), [])
        XCTAssertEqual(
            ProjectCleaningService.artifactFolders(under: root.path, activeProjectPaths: [mono + "/api/bin"]),
            []
        )
        XCTAssertEqual(
            ProjectCleaningService.artifactFolders(under: root.path, activeProjectPaths: [mono + "-other"]).count,
            1
        )
    }

    func testSymlinksAndHiddenUnrelatedTreesAreNotFollowed() throws {
        try make("actual/Package.swift")
        try make("external/release/user-file")
        try fm.createDirectory(at: root.appendingPathComponent("actual/.build"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: root.appendingPathComponent("actual/.build/debug"),
            withDestinationURL: root.appendingPathComponent("external/release")
        )
        try make(".hidden/api/Api.csproj")
        try make(".hidden/api/bin/app.dll")
        XCTAssertEqual(artifacts(), [])
    }

    func testDartGradleKotlinAndJavaScriptCaches() throws {
        try make("flutter/pubspec.yaml")
        try make("flutter/.dart_tool/package_config.json")
        try make("kmp/settings.gradle.kts")
        try make("kmp/.gradle/9.1/fileHashes/a.bin")
        try make("kmp/.kotlin/sessions/a")
        try make("mono/package.json")
        try make("mono/turbo.json")
        try make("mono/.turbo/cache/a")
        try make("ng/angular.json")
        try make("ng/.angular/cache/a")
        // Sem o manifesto, a pasta oculta é do usuário e fica.
        try make("solto/.gradle/a")
        try make("solto/.dart_tool/a")
        XCTAssertEqual(
            artifacts().sorted(),
            ["flutter/.dart_tool", "kmp/.gradle", "kmp/.kotlin", "mono/.turbo", "ng/.angular"]
        )
    }

    /// Com um processo dentro do projeto (daemon do Gradle, analisador do Dart),
    /// tudo dele fica: tirar o `node_modules` derruba um servidor aberto.
    func testArtifactsWaitForTheProjectToStop() throws {
        try make("kmp/settings.gradle")
        try make("kmp/.gradle/a")
        try make("kmp/app/node_modules/x/i.js")
        try make("kmp/app/package.json")
        let active: Set<String> = [root.appendingPathComponent("kmp").resolvingSymlinksInPath().path]
        let found = ProjectCleaningService.artifactFolders(under: root.path, activeProjectPaths: active)
            .map { URL(fileURLWithPath: $0).lastPathComponent }
        XCTAssertEqual(found, [])
    }

    func testLsofParsingIgnoresOwnProcessesAndOutsideFolders() {
        let output = "p10\nfcwd\nn/Users/a/Projects/web\np11\nfcwd\nn/Users/a\np12\nfcwd\nn/Users/a/Projects/api/src\n"
        let paths = ProjectCleaningService.parseWorkingDirectories(output, under: "/Users/a/Projects", ignoring: [12])
        XCTAssertEqual(paths, ["/Users/a/Projects/web"])
    }
}
