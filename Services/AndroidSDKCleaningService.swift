import Foundation
import Synchronization

/// O que ninguém usa dentro do Android SDK: imagens de sistema sem emulador e
/// NDKs antigos que nenhum projeto pede. O SDK Manager baixa de novo. O que está
/// em uso aparece como guardado, com o nome de quem usa, fora do total.
///
/// Nunca saem: platform-tools (adb), build-tools, platforms, o NDK mais novo.
/// Os emuladores são da categoria Android Emulators e o Gradle, da Gradle Cache.
final class AndroidSDKCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .androidSDK

    private let fixedEnvironment: AndroidEnvironment?
    private let fixedRoots: [String]?
    private let processes: @Sendable () -> [RunningProcess]?

    init(environment: AndroidEnvironment? = nil, projectRoots: [String]? = nil,
         processes: @escaping @Sendable () -> [RunningProcess]? = RunningProcess.all) {
        fixedEnvironment = environment
        fixedRoots = projectRoots
        self.processes = processes
    }

    /// Uma imagem ou NDK e, se fica, por quê.
    struct Item: Equatable {
        let label: String
        let path: String
        let keep: String?
    }

    /// A lista única do scan e do `clean`.
    func items() -> [Item] {
        let environment = fixedEnvironment ?? .current()
        return images(environment) + ndks(environment)
    }

    // MARK: - Imagens de sistema

    private func images(_ environment: AndroidEnvironment) -> [Item] {
        let paths = Self.systemImages(sdk: environment.sdk)
        guard !paths.isEmpty else { return [] }
        let devices = AndroidVirtualDevice.all(in: environment.avdHomes, sdk: environment.sdk)

        // Sem saber o que cada emulador usa, nenhuma imagem sai: pasta ilegível,
        // `config.ini` quebrado ou um emulador ligado que não está nas pastas conhecidas.
        var unknown: String?
        if !environment.shellWasRead {
            unknown = Self.shellNotRead
        } else if let devices {
            if let broken = devices.first(where: \.systemImages.isEmpty) {
                unknown = String(localized: "can't tell what \(broken.displayName) uses")
            } else {
                let known = Set(devices.map { $0.name.lowercased() })
                let running = processes().map(AndroidVirtualDevice.runningNames)
                if running.map({ !$0.isSubset(of: known) }) ?? true {
                    unknown = String(localized: "an emulator from another folder may use it")
                }
            }
        } else {
            unknown = String(localized: "the emulators folder can't be read")
        }

        return paths.map { path in
            let canonical = ProjectRoots.canonical(path)
            let users = (devices ?? []).filter { device in
                device.systemImages.map(ProjectRoots.canonical).contains {
                    ScanResult.containsPath($0, in: canonical) || ScanResult.containsPath(canonical, in: $0)
                }
            }
            let relative = path.dropFirst((environment.sdk as NSString).appendingPathComponent("system-images").count + 1)
            return Item(
                label: "System image \(relative)",
                path: path,
                keep: users.isEmpty ? unknown : Self.usedBy(users.map(\.displayName))
            )
        }
    }

    /// `system-images/<android-N>/<variante>/<abi>`; as antigas não têm variante.
    static func systemImages(sdk: String) -> [String] {
        let fm = FileManager.default
        func folders(_ path: String) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
                .map { (path as NSString).appendingPathComponent($0) }
                .filter {
                    (try? fm.attributesOfItem(atPath: $0))?[.type] as? FileAttributeType == .typeDirectory
                }
        }
        return folders((sdk as NSString).appendingPathComponent("system-images")).flatMap { platform in
            folders(platform).flatMap { variant -> [String] in
                let isImage = ["system.img", "source.properties"].contains {
                    fm.fileExists(atPath: (variant as NSString).appendingPathComponent($0))
                }
                return isImage ? [variant] : folders(variant)
            }
        }
    }

    // MARK: - NDKs

    private func ndks(_ environment: AndroidEnvironment) -> [Item] {
        let folder = (environment.sdk as NSString).appendingPathComponent("ndk")
        let old = Self.oldNdkVersions(atPath: folder)
        // Sem NDK antigo não há por que percorrer os projetos.
        guard !old.isEmpty else { return [] }
        var (users, unreadable) = Self.ndkUsers(of: old, roots: fixedRoots ?? ProjectRoots.current())
        for (name, text) in environment.ndkReferences {
            for version in Self.versions(old, namedIn: text) { users[version, default: []].insert(name) }
        }
        // Sem ver tudo, não dá para afirmar que ninguém usa.
        let unknown: String? = if !environment.shellWasRead {
            Self.shellNotRead
        } else if let folder = unreadable.min() {
            String(localized: "can't read \((folder as NSString).abbreviatingWithTildeInPath) to see who uses it")
        } else {
            nil
        }
        return old.map { version in
            Item(
                label: "NDK \(version)",
                path: (folder as NSString).appendingPathComponent(version),
                keep: users[version].map { Self.usedBy($0.sorted()) } ?? unknown
            )
        }
    }

    private static var shellNotRead: String {
        String(localized: "your shell didn't answer, so custom folders are unknown")
    }

    /// As versões citadas em `text`: o número inteiro ou a pasta `ndk/27.*`, que
    /// scripts usam para pegar qualquer revisão de uma versão.
    static func versions(_ versions: [String], namedIn text: String) -> [String] {
        let folders = text.matches(of: /ndk\/([0-9][0-9.]*)/).map { String($0.1) }
        return versions.filter { version in
            text.contains(version) || folders.contains { (version + ".").hasPrefix($0.hasSuffix(".") ? $0 : $0 + ".") }
        }
    }

    /// Versões do NDK que não são a mais nova. Os diretórios têm nomes
    /// numéricos ("27.1.12297006"); comparação por componente numérico.
    static func oldNdkVersions(atPath ndkPath: String) -> [String] {
        let helper = FileSystemHelper.shared
        guard helper.fileExists(atPath: ndkPath) else { return [] }

        let versions = helper.contentsOfDirectory(atPath: ndkPath)
            .filter { $0.first?.isNumber == true }

        func numbers(_ version: String) -> [Int] {
            version.split(separator: ".").map { Int($0) ?? 0 }
        }
        guard let newest = versions.max(by: { numbers($0).lexicographicallyPrecedes(numbers($1)) })
        else { return [] }

        return versions.filter { $0 != newest }.sorted()
    }

    /// Pastas que não guardam a configuração de um projeto.
    private static let skippedFolders: Set<String> = ["node_modules", "build", "Pods", "target", "dist", "DerivedData"]
    private static let buildFiles: Set<String> = [
        "gradle.properties", "local.properties", "Makefile", "makefile", "justfile", "Justfile", ".envrc"
    ]
    /// Pastas ocultas onde ferramentas guardam worktrees.
    private static let worktreeHolders: Set<String> = [".claude", ".codex", ".cursor", ".worktrees"]

    /// Quais projetos de `roots` pedem cada versão. Procura o número da versão, e
    /// não só `ndkVersion = "…"`: ele também mora no catálogo de versões, no
    /// `gradle.properties`, no `buildSrc`, em script de build (`cargo ndk`), no
    /// `.cargo/config.toml` e, em projeto Flutter ou React Native, dentro do
    /// próprio framework. `unreadable` são as pastas que não deu para abrir.
    static func ndkUsers(of versions: [String], roots: [String])
        -> (users: [String: Set<String>], unreadable: Set<String>) {
        let unreadable = Mutex<Set<String>>([])
        let users = Mutex<[String: Set<String>]>([:])
        let flutterProjects = Mutex<Set<String>>([])
        let flutterSDKs = Mutex<Set<String>>([])

        @Sendable func matches(_ text: String) -> [String] { Self.versions(versions, namedIn: text) }
        @Sendable func record(_ found: [String], _ project: String) {
            guard !found.isEmpty else { return }
            users.withLock { users in found.forEach { users[$0, default: []].insert(project) } }
        }

        for root in roots {
            ParallelTreeWalker.walk(root) { directory, entries in
                if entries.isEmpty, isUnreadable(directory, isRoot: directory == root) {
                    unreadable.withLock { _ = $0.insert(directory) }
                }
                for entry in entries where entry.kind == .file && isBuildSource(entry.name, in: directory) {
                    let path = (directory as NSString).appendingPathComponent(entry.name)
                    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
                    record(matches(text), projectName(of: directory, root: root))
                    if text.contains("flutter.ndkVersion") {
                        flutterProjects.withLock { _ = $0.insert(projectName(of: directory, root: root)) }
                    }
                    if entry.name == "local.properties",
                       let sdk = AndroidVirtualDevice.properties(atPath: path)["flutter.sdk"] {
                        flutterSDKs.withLock { _ = $0.insert(sdk) }
                    }
                }
                if entries.contains(where: { $0.name == ".cargo" && $0.kind == .directory }) {
                    let config = (directory as NSString).appendingPathComponent(".cargo/config.toml")
                    if let text = try? String(contentsOfFile: config, encoding: .utf8) {
                        record(matches(text), projectName(of: directory, root: root))
                    }
                }
                // Modelos do React Native e do Expo leem a versão daqui.
                if entries.contains(where: { $0.name == "package.json" }) {
                    let catalog = (directory as NSString).appendingPathComponent("node_modules/react-native/gradle/libs.versions.toml")
                    if let text = try? String(contentsOfFile: catalog, encoding: .utf8) {
                        record(matches(text), projectName(of: directory, root: root))
                    }
                }
                return entries.filter { entry in
                    guard entry.kind == .directory, !skippedFolders.contains(entry.name) else { return false }
                    return !entry.name.hasPrefix(".") || worktreeHolders.contains(entry.name)
                }.map { (directory as NSString).appendingPathComponent($0.name) }
            }
        }

        let projects = flutterProjects.withLock { $0 }
        if !projects.isEmpty {
            if let flutter = ToolPaths.shared.which("flutter") {
                let binary = URL(fileURLWithPath: flutter).resolvingSymlinksInPath()
                flutterSDKs.withLock { _ = $0.insert(binary.deletingLastPathComponent().deletingLastPathComponent().path) }
            }
            for sdk in flutterSDKs.withLock({ $0 }) {
                for file in [
                    "src/main/kotlin/FlutterExtension.kt", "src/main/groovy/flutter.groovy", "flutter.gradle"
                ] {
                    let path = (sdk as NSString).appendingPathComponent("packages/flutter_tools/gradle/\(file)")
                    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
                    for project in projects { record(matches(text), project) }
                }
            }
        }
        return (users.withLock { $0 }, unreadable.withLock { $0 })
    }

    /// A pasta existe mas não abre? Dentro de um projeto só conta a recusa do
    /// macOS (sem permissão para Documentos, por exemplo): pasta de outro dono,
    /// como o volume de um contêiner, não guarda configuração.
    private static func isUnreadable(_ folder: String, isRoot: Bool) -> Bool {
        let descriptor = open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor < 0 else {
            close(descriptor)
            return false
        }
        return errno == EPERM || (isRoot && errno == EACCES)
    }

    /// Arquivo que pode escolher um NDK.
    private static func isBuildSource(_ name: String, in directory: String) -> Bool {
        if name.hasSuffix(".gradle") || name.hasSuffix(".gradle.kts") || name.hasSuffix(".versions.toml") { return true }
        if name.hasSuffix(".sh") || buildFiles.contains(name) { return true }
        return [".kt", ".java", ".groovy"].contains(where: name.hasSuffix)
            && ["/buildSrc/", "/build-logic/"].contains(where: (directory + "/").contains)
    }

    /// O nome do repositório; sem git, o da pasta mais alta com manifesto.
    static func projectName(of directory: String, root: String) -> String {
        let fm = FileManager.default
        func has(_ names: [String], _ folder: String) -> Bool {
            names.contains { fm.fileExists(atPath: (folder as NSString).appendingPathComponent($0)) }
        }
        var folder = directory
        var best = directory
        while ScanResult.containsPath(folder, in: root) {
            if has([".git"], folder) { best = folder; break }
            if has(["settings.gradle", "settings.gradle.kts", "package.json", "pubspec.yaml"], folder) { best = folder }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return (best as NSString).lastPathComponent
    }

    static func usedBy(_ names: [String]) -> String {
        let shown = names.prefix(3).joined(separator: ", ")
        return names.count > 3
            ? String(localized: "used by \(shown) and \(names.count - 3) more")
            : String(localized: "used by \(shown)")
    }

    // MARK: - CleaningService

    func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        progress?(String(localized: "Scanning \(category.displayName)…"))
        let items = await runBlocking { self.items() }
        let sizes = await fileHelper.sizesOfDirectoriesAsync(atPaths: items.map(\.path))
        let measured = items.map { (item: $0, size: sizes[$0.path] ?? 0) }
            .filter { $0.size > 0 }
            .sorted { $0.size > $1.size }
        let unused = measured.filter { $0.item.keep == nil }
        let kept = measured.filter { $0.item.keep != nil }

        var result = ScanResult(
            category: category,
            estimatedSize: unused.reduce(0) { $0 + $1.size },
            itemCount: unused.count,
            items: unused.map { "\($0.item.label) (\(fileHelper.formatBytes($0.size)))" },
            pathSizes: Dictionary(unused.map { ($0.item.path, $0.size) }, uniquingKeysWith: max)
        )
        result.keptSize = kept.reduce(0) { $0 + $1.size }
        result.keptItems = kept.map { "\($0.item.label) (\(fileHelper.formatBytes($0.size))) — \($0.item.keep ?? "")" }
        return result
    }

    func clean() async -> CleaningResult {
        let startTime = Date()
        var bytesRemoved: Int64 = 0
        var filesRemoved = 0
        var errors: [String] = []

        // Refeito na hora: um emulador ou projeto novo pode ter passado a usar.
        for item in await runBlocking({ self.items() }) where item.keep == nil {
            let size = await fileHelper.sizeOfDirectoryAsync(atPath: item.path)
            do {
                try fileHelper.removeItem(atPath: item.path)
                bytesRemoved += size
                filesRemoved += 1
                logger.log("Removido do Android SDK: \(item.path) (\(fileHelper.formatBytes(size)))", level: .info)
            } catch {
                errors.append(String(localized: "Failed to clean \(item.label)"))
                logger.log("Falha ao remover \(item.path): \(error.localizedDescription)", level: .error)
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
