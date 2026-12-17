import Foundation

/// Service to clean development project artifacts.
///
/// Uma pasta só entra com o marcador do ecossistema ao lado, que prova que ela
/// é saída de ferramenta: `node_modules` com `package.json`, `build` de Gradle
/// ou Flutter, `dist` de pacote Python. `build`/`dist` de projeto JavaScript
/// ficam — o electron-builder guarda ícones e entitlements versionados em
/// `build/`, e há bibliotecas que versionam o `dist/`. Tudo vai para a Lixeira.
/// Next.js, .NET e produtos Swift exigem manifesto e projeto sem processo ativo.
/// Rust `target/` dirs live in `RustTargetsCleaningService` — they dwarf everything
/// else here, so they get their own category instead of hiding inside this total.
class ProjectCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .development

    /// Pastas varridas. Nil = `ProjectRoots.current()` a cada scan, para valer
    /// o que a pessoa mudou em Ajustes; os testes fixam uma home falsa.
    private let fixedRoots: [String]?

    init(projectRoots: [String]? = nil) {
        fixedRoots = projectRoots
    }

    private func roots() -> [String] {
        fixedRoots.map { $0.map(ProjectRoots.canonical) } ?? ProjectRoots.current()
    }

    /// Artefatos em todas as raízes, sem repetir.
    static func artifactFolders(underRoots roots: [String], activeProjectPaths: Set<String> = []) -> [String] {
        Array(Set(roots.flatMap { artifactFolders(under: $0, activeProjectPaths: activeProjectPaths) })).sorted()
    }

    /// Apenas saídas comprovadas pelo manifesto do ecossistema.
    static let artifactMarkers: [String: Set<String>] = [
        "node_modules": ["package.json"],
        "build": ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts", "pubspec.yaml"],
        "dist": ["pyproject.toml", "setup.py", "setup.cfg"],
        ".next": ["package.json"],
        ".build": ["Package.swift"]
    ]

    static let minimumSize: Int64 = 50 * 1024 * 1024

    /// Pastas ocultas só entram quando reconhecidas explicitamente. Links nunca
    /// são seguidos, e saídas encontradas não são percorridas novamente.
    static func artifactFolders(under root: String, activeProjectPaths: Set<String> = []) -> [String] {
        let fm = FileManager.default
        let enumerator = fm.enumerator(
            at: URL(fileURLWithPath: root),
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsPackageDescendants]
        )
        var folders: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            if Task.isCancelled { break }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isSymbolicLink != true else {
                enumerator?.skipDescendants()
                continue
            }
            guard values?.isDirectory == true else { continue }
            let name = url.lastPathComponent
            guard artifactMarkers[name] != nil || ["bin", "obj"].contains(name) else {
                if name.hasPrefix(".") { enumerator?.skipDescendants() }
                continue
            }
            let project = url.deletingLastPathComponent()
            let siblings = Set(FileSystemHelper.shared.contentsOfDirectory(atPath: project.path).filter {
                let marker = project.appendingPathComponent($0)
                let attrs = try? marker.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                return attrs?.isRegularFile == true && attrs?.isSymbolicLink != true
            })
            let isDotnet = ["bin", "obj"].contains(name) && siblings.contains {
                ["csproj", "fsproj", "vbproj"].contains(($0 as NSString).pathExtension.lowercased())
            }
            let recognized = isDotnet || artifactMarkers[name].map { !$0.isDisjoint(with: siblings) } == true
            guard recognized else {
                if name.hasPrefix(".") { enumerator?.skipDescendants() }
                continue
            }
            enumerator?.skipDescendants()
            let newArtifact = isDotnet || name == ".next" || name == ".build"
            if newArtifact {
                let projectPath = project.resolvingSymlinksInPath().path
                guard !activeProjectPaths.contains(where: {
                    ScanResult.containsPath($0, in: projectPath) || ScanResult.containsPath(projectPath, in: $0)
                }) else { continue }
            }
            if name == ".next" {
                guard isNextProject(at: project),
                      !fm.fileExists(atPath: url.appendingPathComponent("dev/lock").path),
                      !fm.fileExists(atPath: url.appendingPathComponent("lock").path)
                else { continue }
            }
            if name == ".build" {
                // Não leva checkouts, editables, repositories ou workspace-state:
                // dependências locais podem conter alterações não publicadas.
                folders.append(contentsOf: swiftBuildProducts(in: url))
            } else {
                folders.append(url.path)
            }
        }
        return folders.sorted()
    }

    private static func isNextProject(at project: URL) -> Bool {
        guard let data = try? Data(contentsOf: project.appendingPathComponent("package.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return ["dependencies", "devDependencies"].contains {
            (json[$0] as? [String: Any])?["next"] != nil
        }
    }

    private static func swiftBuildProducts(in build: URL) -> [String] {
        let fm = FileManager.default
        func realDirectory(_ url: URL) -> Bool {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return values?.isDirectory == true && values?.isSymbolicLink != true
        }
        let children = (try? fm.contentsOfDirectory(at: build, includingPropertiesForKeys: nil)) ?? []
        var products: [String] = []
        for child in children where realDirectory(child) {
            if ["debug", "release"].contains(child.lastPathComponent) {
                products.append(child.path)
            } else if ["arm64-", "x86_64-", "aarch64-"].contains(where: child.lastPathComponent.hasPrefix) {
                for configuration in ["debug", "release"] {
                    let output = child.appendingPathComponent(configuration)
                    if realDirectory(output) { products.append(output.path) }
                }
            }
        }
        return products
    }

    /// CWDs de processos do usuário, obtidos sem shell. Se a inspeção falhar,
    /// preserva os novos artefatos nesta rodada (falha conservadora).
    private func activeProjectPaths(roots: [String]) async -> Set<String>? {
        let result = await runBlocking {
            self.shell.run("/usr/sbin/lsof", ["-nP", "-a", "-u", String(getuid()), "-d", "cwd", "-Fn"], timeout: 15)
        }
        guard result.exitCode == 0 else { return nil }
        return Set(result.output.split(separator: "\n").compactMap { line in
            guard line.first == "n" else { return nil }
            let path = URL(fileURLWithPath: String(line.dropFirst())).resolvingSymlinksInPath().path
            return roots.contains { ScanResult.containsPath(path, in: $0) } ? path : nil
        })
    }

    /// O que a limpeza leva: as pastas de artefato acima do tamanho mínimo.
    private func candidates(roots: [String], progress: (@Sendable (String) -> Void)? = nil) async -> [(path: String, size: Int64)] {
        let active = await activeProjectPaths(roots: roots)
        let folders = await runBlocking { Self.artifactFolders(underRoots: roots, activeProjectPaths: active ?? Set(roots)) }
        progress?(String(localized: "Measuring \(folders.count) paths…"))
        // Reaproveita a medição de pastas que não mudaram desde o último scan:
        // são centenas de `node_modules`, e remedi-las todas a cada refresh
        // mantinha o SSD ocupado sem necessidade.
        let sizes = await fileHelper.sizesOfDirectoriesAsync(atPaths: folders, reuseUnchanged: true)
        return folders.compactMap { path in
            let size = sizes[path] ?? 0
            return size > Self.minimumSize ? (path, size) : nil
        }
    }

    func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        Logger.shared.log("Scanning projects for build artifacts...", level: .info)

        let found = await candidates(roots: roots(), progress: progress)
        let items = found
            .map { "\(($0.path as NSString).abbreviatingWithTildeInPath) (\(fileHelper.formatBytes($0.size)))" }

        return ScanResult(
            category: category,
            estimatedSize: found.reduce(0) { $0 + $1.size },
            itemCount: items.count,
            items: items,
            pathSizes: Dictionary(uniqueKeysWithValues: found.map { ($0.path, $0.size) })
        )
    }

    func clean() async -> CleaningResult {
        let startTime = Date()
        var bytesRemoved: Int64 = 0
        var filesRemoved = 0
        var errors: [String] = []

        let roots = roots()
        let measured = await candidates(roots: roots)
        // A medição pode demorar: verifica uso e marcadores novamente antes de mover.
        let active = await activeProjectPaths(roots: roots)
        let eligible = await runBlocking { Set(Self.artifactFolders(underRoots: roots, activeProjectPaths: active ?? Set(roots))) }
        for (path, size) in measured where eligible.contains(path) {
            if fileHelper.trashItem(atPath: path) {
                bytesRemoved += size
                filesRemoved += 1
                Logger.shared.log("Cleaned project artifact: \(path)", level: .info)
            } else {
                errors.append(String(localized: "Could not move \((path as NSString).lastPathComponent) to the Trash."))
            }
        }

        return CleaningResult(
            category: category,
            bytesRemoved: bytesRemoved,
            filesRemoved: filesRemoved,
            errors: errors,
            executionTime: Date().timeIntervalSince(startTime),
            success: errors.isEmpty
        )
    }
}
