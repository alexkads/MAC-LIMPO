import Foundation
import Synchronization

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

    /// Configurable paths to scan
    private let projectRoot = "~/Projects"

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
        // Leitura paralela da árvore (`ParallelTreeWalker`, `getattrlistbulk`):
        // cada pasta chega com a lista das entradas, então os marcadores do
        // projeto (package.json, *.csproj…) vêm de graça, sem reler a pasta.
        let found = Mutex<[String]>([])
        ParallelTreeWalker.walk(root) { directory, entries in
            let project = URL(fileURLWithPath: directory)
            let siblings = Set(entries.lazy.filter { $0.kind == .file }.map(\.name))
            var descend: [String] = []
            for entry in entries where entry.kind == .directory {
                let name = entry.name
                let url = project.appendingPathComponent(name)
                guard artifactMarkers[name] != nil || ["bin", "obj"].contains(name) else {
                    if !name.hasPrefix(".") { descend.append(url.path) }
                    continue
                }
                let isDotnet = ["bin", "obj"].contains(name) && siblings.contains {
                    ["csproj", "fsproj", "vbproj"].contains(($0 as NSString).pathExtension.lowercased())
                }
                let recognized = isDotnet || artifactMarkers[name].map { !$0.isDisjoint(with: siblings) } == true
                guard recognized else {
                    if !name.hasPrefix(".") { descend.append(url.path) }
                    continue
                }
                let newArtifact = isDotnet || name == ".next" || name == ".build"
                if newArtifact {
                    let projectPath = project.resolvingSymlinksInPath().path
                    guard !activeProjectPaths.contains(where: {
                        ScanResult.containsPath($0, in: projectPath) || ScanResult.containsPath(projectPath, in: $0)
                    }) else { continue }
                }
                if name == ".next" {
                    let fm = FileManager.default
                    guard isNextProject(at: project),
                          !fm.fileExists(atPath: url.appendingPathComponent("dev/lock").path),
                          !fm.fileExists(atPath: url.appendingPathComponent("lock").path)
                    else { continue }
                }
                // Não leva checkouts, editables, repositories ou workspace-state
                // do `.build`: dependências locais podem ter alterações não publicadas.
                let artifacts = name == ".build" ? swiftBuildProducts(in: url) : [url.path]
                found.withLock { $0.append(contentsOf: artifacts) }
            }
            return descend
        }
        return found.withLock { $0 }.sorted()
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
    private func activeProjectPaths() async -> Set<String>? {
        let result = await runBlocking {
            self.shell.run("/usr/sbin/lsof", ["-nP", "-a", "-u", String(getuid()), "-d", "cwd", "-Fn"], timeout: 15)
        }
        guard result.exitCode == 0 else { return nil }
        let root = URL(fileURLWithPath: fileHelper.expandPath(projectRoot)).resolvingSymlinksInPath().path
        return Set(result.output.split(separator: "\n").compactMap { line in
            guard line.first == "n" else { return nil }
            let path = URL(fileURLWithPath: String(line.dropFirst())).resolvingSymlinksInPath().path
            return ScanResult.containsPath(path, in: root) ? path : nil
        })
    }

    /// O que a limpeza leva: as pastas de artefato acima do tamanho mínimo.
    private func candidates(progress: (@Sendable (String) -> Void)? = nil) async -> [(path: String, size: Int64)] {
        let active = await activeProjectPaths()
        let root = fileHelper.expandPath(projectRoot)
        let folders = Self.artifactFolders(under: root, activeProjectPaths: active ?? [root])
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

        let expandedRoot = fileHelper.expandPath(projectRoot)
        let found = await candidates(progress: progress)
        let items = found
            .map { "\($0.path.replacingOccurrences(of: expandedRoot, with: "")) (\(fileHelper.formatBytes($0.size)))" }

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

        let measured = await candidates()
        // A medição pode demorar: verifica uso e marcadores novamente antes de mover.
        let root = fileHelper.expandPath(projectRoot)
        let active = await activeProjectPaths()
        let eligible = Set(Self.artifactFolders(under: root, activeProjectPaths: active ?? [root]))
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
