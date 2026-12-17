import Foundation

/// Service to clean development project artifacts.
///
/// Uma pasta só entra com o marcador do ecossistema ao lado, que prova que ela
/// é saída de ferramenta: `node_modules` com `package.json`, `build` de Gradle
/// ou Flutter, `dist` de pacote Python. `build`/`dist` de projeto JavaScript
/// ficam — o electron-builder guarda ícones e entitlements versionados em
/// `build/`, e há bibliotecas que versionam o `dist/`. Tudo vai para a Lixeira.
/// Next.js, .NET, produtos Swift, caches de Gradle/Kotlin/Dart e de frameworks JS
/// exigem manifesto e projeto sem processo ativo (um `next dev`, o daemon do
/// Gradle ou o analisador do Dart rodando ali deixam a pasta em paz).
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
        ".build": ["Package.swift"],
        // Flutter/Dart: refeito pelo `flutter pub get`, que o `flutter run` chama.
        ".dart_tool": ["pubspec.yaml"],
        // Gradle/Kotlin: caches de configuração e de compilação do projeto.
        ".gradle": gradleMarkers,
        ".kotlin": gradleMarkers,
        // Caches de frameworks JavaScript, refeitos no próximo build.
        ".turbo": ["package.json", "turbo.json"],
        ".angular": ["angular.json"],
        ".svelte-kit": ["svelte.config.js", "svelte.config.ts"],
        ".nuxt": ["nuxt.config.ts", "nuxt.config.js"],
        ".parcel-cache": ["package.json"]
    ]

    private static let gradleMarkers: Set<String> = [
        "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"
    ]

    /// Artefatos que só saem com o projeto parado (sem processo com a pasta
    /// como diretório de trabalho). `node_modules`, `build` e `dist` seguem a
    /// regra de sempre.
    static let requiresIdleProject: Set<String> = [
        ".next", ".build", ".dart_tool", ".gradle", ".kotlin", ".turbo", ".angular", ".svelte-kit", ".nuxt",
        ".parcel-cache"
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
            let newArtifact = isDotnet || requiresIdleProject.contains(name)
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

    /// CWDs de processos do usuário sob as raízes, obtidos sem shell. Se a
    /// inspeção falhar, devolve nil e quem chama preserva os novos artefatos
    /// (falha conservadora). `ignoring` tira processos que não estão usando o
    /// projeto de verdade — o servidor MCP e o agente que o abriu nascem com o
    /// diretório do projeto e, sem isso, bloqueariam a própria limpeza.
    func activeProjectPaths(roots: [String], ignoring pids: Set<Int32> = []) async -> Set<String>? {
        let result = await runBlocking {
            // Roda a partir de `/`: herdando o diretório de quem chama (o
            // servidor MCP nasce dentro do projeto), o lsof se listaria.
            self.shell.run(
                "/usr/sbin/lsof",
                ["-nP", "-a", "-u", String(getuid()), "-d", "cwd", "-Fpn"],
                timeout: 15,
                workingDirectory: URL(fileURLWithPath: "/")
            )
        }
        guard result.exitCode == 0 else { return nil }
        return Self.parseWorkingDirectories(result.output, roots: roots, ignoring: pids)
    }

    static func parseWorkingDirectories(_ output: String, under root: String, ignoring pids: Set<Int32>) -> Set<String> {
        parseWorkingDirectories(output, roots: [root], ignoring: pids)
    }

    /// Lê a saída `-Fpn` do lsof (`p<pid>` seguido de `n<cwd>`).
    static func parseWorkingDirectories(
        _ output: String,
        roots: [String],
        ignoring pids: Set<Int32>
    ) -> Set<String> {
        let resolvedRoots = roots.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        var pid: Int32?
        var paths: Set<String> = []
        for line in output.split(separator: "\n") {
            switch line.first {
            case "p":
                pid = Int32(line.dropFirst())
            case "n":
                if let pid, pids.contains(pid) { continue }
                let path = URL(fileURLWithPath: String(line.dropFirst())).resolvingSymlinksInPath().path
                // Só o que está dentro de uma raiz: um terminal aberto em `~`
                // não segura todos os projetos.
                if resolvedRoots.contains(where: { ScanResult.containsPath(path, in: $0) }) {
                    paths.insert(path)
                }
            default:
                continue
            }
        }
        return paths
    }

    /// Os artefatos das raízes acima de `minimumSize`, com o tamanho.
    func artifacts(
        in roots: [String],
        minimumSize: Int64 = ProjectCleaningService.minimumSize,
        ignoring pids: Set<Int32> = [],
        progress: (@Sendable (String) -> Void)? = nil
    ) async -> [(path: String, size: Int64)] {
        let active = await activeProjectPaths(roots: roots, ignoring: pids)
        let folders = await runBlocking { Self.artifactFolders(underRoots: roots, activeProjectPaths: active ?? Set(roots)) }
        progress?(String(localized: "Measuring \(folders.count) paths…"))
        // Reaproveita a medição de pastas que não mudaram desde o último scan:
        // são centenas de `node_modules`, e remedi-las todas a cada refresh
        // mantinha o SSD ocupado sem necessidade.
        let sizes = await fileHelper.sizesOfDirectoriesAsync(atPaths: folders, reuseUnchanged: true)
        return folders.compactMap { path in
            let size = sizes[path] ?? 0
            return size > minimumSize ? (path, size) : nil
        }
    }

    /// Manda para o Lixo os artefatos das raízes (só os de `only`, se dado).
    /// A medição pode demorar: confere uso e marcadores de novo antes de mover.
    func cleanArtifacts(
        in roots: [String],
        only: Set<String>? = nil,
        minimumSize: Int64 = ProjectCleaningService.minimumSize,
        ignoring pids: Set<Int32> = []
    ) async -> CleaningResult {
        let startTime = Date()
        var bytesRemoved: Int64 = 0
        var filesRemoved = 0
        var errors: [String] = []

        let measured = await artifacts(in: roots, minimumSize: minimumSize, ignoring: pids)
        let active = await activeProjectPaths(roots: roots, ignoring: pids)
        let eligible = await runBlocking { Set(Self.artifactFolders(underRoots: roots, activeProjectPaths: active ?? Set(roots))) }
        for (path, size) in measured where eligible.contains(path) && (only?.contains(path) ?? true) {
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

    func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        Logger.shared.log("Scanning projects for build artifacts...", level: .info)

        let found = await artifacts(in: roots(), progress: progress)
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
        await cleanArtifacts(in: roots())
    }
}
