import Foundation

/// Caches do sistema e dos apps que não têm categoria própria. Só entra o que é
/// cache por convenção, e o scan e a limpeza usam a mesma lista (`plan`):
/// - pastas com nome de bundle id em `~/Library/Caches` (as que o próprio macOS
///   cria para cada app). As de outro nome (JetBrains, pypoetry, ms-playwright…)
///   misturam dado com cache e são das categorias delas;
/// - o cache dos contêineres e as ferramentas conhecidas de `~/.cache`.
///
/// Fica o cache de app aberto ou usado por um processo, e tudo do iCloud: apagar
/// o banco do iCloud Drive com a sincronização rodando pode perder o que ainda
/// não subiu.
final class SystemDataCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .systemData

    /// Nomes em `~/Library/Caches` que são cache apesar de não serem bundle id.
    static let knownCaches: Set<String> = ["SiriTTS", "GeoServices", "Metadata", "electron", "electron-builder", "node-gyp"]

    /// Ferramentas que recriam sozinhas a sua pasta em `~/.cache`. Fora da lista,
    /// fica: ali também moram token e modelos do Hugging Face, conversas do LM
    /// Studio e histórico de shell.
    static let knownToolCaches: Set<String> = [
        "uv", "pip", "yarn", "pnpm", "go-build", "node-gyp", "electron", "typescript", "pre-commit", "bazel", "ccache",
        "sccache", "act", "helm", "fontconfig", "black", "ruff", "deno", "composer", "gh", "firebase"
    ]

    /// Começos de bundle id cujo "cache" guarda estado: iCloud, downloads em
    /// andamento, HomeKit e a atualização do próprio MAC-LIMPO.
    static let statefulPrefixes = [
        "com.apple.bird", "com.apple.cloud", "com.apple.icloud", "com.apple.fileprovider", "com.apple.nsurlsession",
        "com.apple.home", "com.alexkads."
    ]

    /// `com.empresa.app`: letras no começo e pelo menos três partes.
    static func isBundleID(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z]{2,}(\.[A-Za-z0-9_-]+){2,}$"#, options: .regularExpression) != nil
    }

    struct Target: Equatable {
        let label: String
        let path: String
        /// Quem está usando agora; nil = pode sair.
        let user: String?
    }

    /// A lista única do scan e da limpeza.
    static func plan(home: String = NSHomeDirectory(), activity: Activity, hasFullDiskAccess: Bool) -> [Target] {
        let helper = FileSystemHelper.shared
        func inHome(_ path: String) -> String { (home as NSString).appendingPathComponent(path) }
        func target(_ label: String, _ path: String, app: String? = nil) -> Target {
            let open = app.flatMap { activity.isOpen($0) ? $0 : nil }
            return Target(label: label, path: path, user: open ?? activity.user(of: path))
        }
        func appCaches(_ label: String, in folder: String) -> [Target] {
            helper.contentsOfDirectory(atPath: folder).sorted().filter { name in
                let isStateful = statefulPrefixes.contains { name.lowercased().hasPrefix($0) }
                return !isStateful && (isBundleID(name) || knownCaches.contains(name))
            }.map { target(label, (folder as NSString).appendingPathComponent($0), app: isBundleID($0) ? $0 : nil) }
        }

        var targets = appCaches("App caches", in: inHome("Library/Caches"))
        targets += appCaches("System caches", in: "/Library/Caches")
        targets += helper.contentsOfDirectory(atPath: inHome(".cache")).sorted().filter(knownToolCaches.contains)
            .map { target("Tool caches (~/.cache)", inHome(".cache/" + $0)) }
        targets += [
            ("Crash reporter data", "Library/Application Support/CrashReporter"),
            // Índice do CoreSpotlight — o Spotlight reindexa depois.
            ("Spotlight index", "Library/Metadata/CoreSpotlight")
        ].map { target($0.0, inHome($0.1)) }

        // Sem Acesso Total ao Disco, encostar em `~/Library/Containers/*` abre um
        // diálogo por contêiner — centenas. Nem o glob roda.
        if hasFullDiskAccess {
            targets.append(target("Safari favicons", inHome("Library/Safari/Favicon Cache"), app: "com.apple.Safari"))
            for path in expandGlob(inHome("Library/Containers/*/Data/Library/Caches")) {
                let app = path.dropFirst(inHome("Library/Containers/").count).split(separator: "/").first.map(String.init) ?? ""
                guard !statefulPrefixes.contains(where: { app.lowercased().hasPrefix($0) }) else { continue }
                targets.append(target("App container caches", path, app: app))
            }
            targets += expandGlob(inHome("Library/Group Containers/*/Library/Caches"))
                .map { target("Group container caches", $0) }
        }
        return targets.filter { helper.fileExists(atPath: $0.path) }
    }

    /// Caches pertencentes ao root, removidos em bloco com um único pedido de
    /// senha (mesmo padrão AppleScript dos snapshots do Time Machine). Só no
    /// modo agressivo, para o prompt de senha não surpreender numa limpeza comum.
    /// Ambos são regeneráveis: o Options+ re-baixa os depots e o CoreSimulator
    /// reconstrói o dyld cache no próximo boot de simulador.
    private let rootOwnedCachePaths: [(name: String, path: String)] = [
        ("Logi Options+ depots", "/Library/Application Support/Logi/LogiOptionsPlus/depots"),
        ("Simulator dyld cache", "/Library/Developer/CoreSimulator/Caches/dyld")
    ]

    func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        progress?(String(localized: "Scanning \(category.displayName)…"))
        let activity = Activity.current()
        let hasFullDiskAccess = PermissionsHelper.hasFullDiskAccessCached()
        let targets = await runBlocking { Self.plan(activity: activity, hasFullDiskAccess: hasFullDiskAccess) }
        progress?(String(localized: "Measuring \(targets.count) paths…"))

        let sizes = await fileHelper.sizesOfDirectoriesAsync(atPaths: targets.map(\.path))
        var pathSizes: [String: Int64] = [:]
        var labels: [(name: String, size: Int64)] = []
        for target in targets where target.user == nil {
            guard let size = sizes[target.path], size > 0 else { continue }
            pathSizes[target.path] = size
            if let index = labels.firstIndex(where: { $0.name == target.label }) {
                labels[index].size += size
            } else {
                labels.append((target.label, size))
            }
        }
        var totalSize = pathSizes.values.reduce(0, +)
        var items = labels.map { "\($0.name): \(fileHelper.formatBytes($0.size))" }

        // Caches root-owned (limpos só no modo agressivo, com senha de admin)
        for (name, path) in rootOwnedCachePaths where fileHelper.fileExists(atPath: path) {
            let size = await fileHelper.sizeOfDirectoryAsync(atPath: path)
            guard size > 0 else { continue }
            if CleaningOptions.shared.aggressiveMode {
                totalSize += size
                pathSizes[path] = size
                items.append("\(name): \(fileHelper.formatBytes(size))")
            } else {
                items.append("\(name): \(fileHelper.formatBytes(size)) (aggressive mode only)")
            }
        }

        if !hasFullDiskAccess {
            items.append("App container caches skipped — grant Full Disk Access to include them")
        }

        // Adiciona informação sobre Time Machine snapshots
        if let snapshots = getTimeMachineSnapshots() {
            let note = CleaningOptions.shared.aggressiveMode ? "" : " (aggressive mode only)"
            items.append("Time Machine Snapshots: \(snapshots)\(note)")
        }

        var result = ScanResult(
            category: category,
            estimatedSize: totalSize,
            itemCount: items.count,
            items: items,
            pathSizes: pathSizes
        )
        let busy = targets.compactMap { target in target.user.map { (target, $0, sizes[target.path] ?? 0) } }
        for (target, user, size) in busy.sorted(by: { $0.2 > $1.2 }) where size > 0 {
            let name = (target.path as NSString).abbreviatingWithTildeInPath
            result.keptSize += size
            result.keptItems.append(String(localized: "\(name) (\(fileHelper.formatBytes(size))) — in use by \(user)"))
        }
        return result
    }

    func clean() async -> CleaningResult {
        let startTime = Date()
        let freeBefore = fileHelper.availableDiskSpace()
        var errors: [String] = []

        // Refeito na hora: um app pode ter aberto depois do scan. Sempre limpa o
        // CONTEÚDO, em paralelo; o cleanGate limita as remoções simultâneas.
        let hasFullDiskAccess = PermissionsHelper.hasFullDiskAccessCached()
        let targets = await runBlocking {
            Self.plan(activity: Activity.current(), hasFullDiskAccess: hasFullDiskAccess)
        }.filter { $0.user == nil }.map(\.path)

        var (bytesRemoved, filesRemoved) = await withTaskGroup(of: (Int64, Int).self) { group in
            for target in targets {
                group.addTask { await self.cleanDirectorySafelyAsync(atPath: target) }
            }
            var bytes: Int64 = 0
            var files = 0
            for await (size, count) in group {
                bytes += size
                files += count
            }
            return (bytes, files)
        }

        // Snapshots e caches do root: só no modo agressivo, com senha.
        await runBlocking { self.cleanTimeMachineSnapshotsWithSudo() }
        await cleanRootOwnedCaches(errors: &errors, bytesRemoved: &bytesRemoved)

        // Snapshots do Time Machine liberam espaço que não passa pelos
        // nossos contadores (e nada aqui vai para a Lixeira), então o delta real
        // de espaço livre é a medida honesta — usa o maior dos dois em vez das
        // estimativas fabricadas que este service somava antes.
        let freedDelta = fileHelper.availableDiskSpace() - freeBefore
        bytesRemoved = max(bytesRemoved, freedDelta)

        let executionTime = Date().timeIntervalSince(startTime)

        return CleaningResult(
            category: category,
            bytesRemoved: bytesRemoved,
            filesRemoved: filesRemoved,
            errors: errors,
            executionTime: executionTime,
            success: true // Sempre sucesso, ignoramos erros de permissão
        )
    }

    // MARK: - Helper Methods

    /// Teto de limpezas de diretório simultâneas — remoção é pesada de I/O.
    private static let cleanGate = AsyncSemaphore(value: 4)

    /// Versão assíncrona de `cleanDirectorySafely`: roda a remoção (bloqueante)
    /// no pool do GCD, com o `cleanGate` limitando a concorrência global.
    private func cleanDirectorySafelyAsync(atPath path: String) async -> (Int64, Int) {
        await Self.cleanGate.acquire()
        defer { Self.cleanGate.release() }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: self.cleanDirectorySafely(atPath: path))
            }
        }
    }

    /// Limpa o conteúdo de um diretório de forma segura. Mede cada filho de
    /// primeiro nível (enumerador com atributos pré-buscados: um stat por
    /// arquivo) e o remove de uma vez — ordens de grandeza menos syscalls que
    /// apagar arquivo por arquivo. Se a remoção do filho falhar (permissão),
    /// cai para a varredura arquivo a arquivo só nele, preservando o
    /// comportamento antigo de limpar o que der e ignorar o resto.
    private func cleanDirectorySafely(atPath path: String) -> (bytesRemoved: Int64, filesRemoved: Int) {
        var totalBytes: Int64 = 0
        var totalFiles = 0

        for child in fileHelper.contentsOfDirectory(atPath: path) {
            let childPath = (path as NSString).appendingPathComponent(child)
            let (size, count) = Self.measureFiles(atPath: childPath)
            if (try? FileManager.default.removeItem(atPath: childPath)) != nil {
                totalBytes += size
                totalFiles += count
            } else {
                let (bytes, files) = removeFilesIndividually(atPath: childPath)
                totalBytes += bytes
                totalFiles += files
            }
        }

        return (totalBytes, totalFiles)
    }

    /// Tamanho total e nº de arquivos regulares sob um path (o próprio arquivo,
    /// se não for diretório), com atributos pré-buscados na enumeração.
    private static func measureFiles(atPath path: String) -> (Int64, Int) {
        let fileManager = FileManager.default
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDir) else { return (0, 0) }

        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
        guard isDir.boolValue else {
            let attrs = try? fileManager.attributesOfItem(atPath: path)
            return ((attrs?[.size] as? Int64) ?? 0, 1)
        }

        var bytes: Int64 = 0
        var files = 0
        let enumerator = fileManager.enumerator(
            at: URL(fileURLWithPath: path),
            includingPropertiesForKeys: Array(keys)
        )
        while let fileURL = enumerator?.nextObject() as? URL {
            guard let values = try? fileURL.resourceValues(forKeys: keys),
                  values.isRegularFile == true else { continue }
            bytes += Int64(values.fileSize ?? 0)
            files += 1
        }
        return (bytes, files)
    }

    /// Fallback para diretórios parcialmente protegidos: remove arquivo a
    /// arquivo, ignorando erros de permissão silenciosamente.
    private func removeFilesIndividually(atPath path: String) -> (Int64, Int) {
        let fileManager = FileManager.default
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
        var toRemove: [(path: String, size: Int64)] = []

        let enumerator = fileManager.enumerator(
            at: URL(fileURLWithPath: path),
            includingPropertiesForKeys: Array(keys)
        )
        while let fileURL = enumerator?.nextObject() as? URL {
            guard let values = try? fileURL.resourceValues(forKeys: keys),
                  values.isRegularFile == true else { continue }
            toRemove.append((fileURL.path, Int64(values.fileSize ?? 0)))
        }

        var totalBytes: Int64 = 0
        var totalFiles = 0
        for (filePath, size) in toRemove where (try? fileManager.removeItem(atPath: filePath)) != nil {
            totalBytes += size
            totalFiles += 1
        }
        return (totalBytes, totalFiles)
    }

    /// Expande um padrão com "*" listando apenas o nível de cada curinga —
    /// nunca enumera a árvore inteira. A versão antiga enumerava recursivamente
    /// a base (ex.: ~/Library/Containers, que tem milhões de nós por causa de
    /// Docker/WhatsApp) e levava MINUTOS por padrão; a expansão rasa custa
    /// alguns readdir. Componentes parciais ("V*") casam via fnmatch.
    static func expandGlob(_ pattern: String) -> [String] {
        guard pattern.contains("*") else { return [pattern] }

        let helper = FileSystemHelper.shared
        var paths = ["/"]
        for component in pattern.split(separator: "/").map(String.init) {
            var next: [String] = []
            if component.contains("*") {
                for base in paths {
                    for child in helper.contentsOfDirectory(atPath: base)
                        where fnmatch(component, child, 0) == 0
                    {
                        next.append((base as NSString).appendingPathComponent(child))
                    }
                }
            } else {
                for base in paths {
                    let candidate = (base as NSString).appendingPathComponent(component)
                    if helper.fileExists(atPath: candidate) {
                        next.append(candidate)
                    }
                }
            }
            paths = next
            if paths.isEmpty { break }
        }
        return paths
    }

    private func getTimeMachineSnapshots() -> String? {
        let result = shell.execute("tmutil listlocalsnapshots /")
        if result.exitCode == 0, !result.output.isEmpty {
            let snapshots = result.output.components(separatedBy: "\n").filter { !$0.isEmpty }
            return "\(snapshots.count) snapshots"
        }
        return nil
    }

    // MARK: - Root-owned Caches (admin)

    private func cleanRootOwnedCaches(errors: inout [String], bytesRemoved: inout Int64) async {
        guard CleaningOptions.shared.aggressiveMode else { return }

        var toRemove: [(path: String, size: Int64)] = []
        for (_, path) in rootOwnedCachePaths where fileHelper.fileExists(atPath: path) {
            let size = await fileHelper.sizeOfDirectoryAsync(atPath: path)
            if size > 0 {
                toRemove.append((path, size))
            }
        }
        guard !toRemove.isEmpty else { return }

        // Um único `do shell script … with administrator privileges` remove
        // todos os paths com um só pedido de senha. Paths são constantes do
        // código (nunca entrada do usuário).
        let quoted = toRemove.map { "\\\"\($0.path)\\\"" }.joined(separator: " ")
        let appleScript = """
        do shell script "rm -rf \(quoted)" with administrator privileges
        """
        let result = await shell.executeAsync("osascript -e '\(appleScript)'")
        if result.exitCode == 0 {
            bytesRemoved += toRemove.reduce(0) { $0 + $1.size }
            logger.log("Caches root-owned removidos (\(toRemove.count) paths)", level: .info)
        } else if !result.error.contains("User canceled") {
            errors.append(String(localized: "Failed to clean root-owned caches"))
        }
    }

    // MARK: - Time Machine with Sudo

    /// AppleScript que apaga os snapshots locais listados por `tmutil
    /// listlocalsnapshots /`, ou `nil` se não houver o que apagar ou o modo
    /// agressivo estiver desligado. Snapshots são pontos de restauração, não
    /// cache: o macOS já os descarta sozinho quando falta espaço, e apagar pede a
    /// senha de administrador — por isso nunca numa limpeza comum.
    static func timeMachineDeletionScript(listing: String, aggressiveMode: Bool) -> String? {
        guard aggressiveMode else { return nil }
        // Só datas no formato do tmutil (2026-10-21-101010) chegam ao shell.
        let dates = listing.components(separatedBy: "\n")
            .filter { $0.contains("com.apple.TimeMachine") }
            .compactMap { snapshot -> String? in
                let components = snapshot.components(separatedBy: ".")
                guard components.count >= 4 else { return nil }
                return components[3]
            }
            .filter { $0.range(of: #"^\d{4}-\d{2}-\d{2}-\d{6}$"#, options: .regularExpression) != nil }
        guard !dates.isEmpty else { return nil }

        // Todas num único `do shell script` — um só pedido de senha.
        let deleteCommands = dates
            .map { "tmutil deletelocalsnapshots \($0)" }
            .joined(separator: "; ")
        return #"do shell script "\#(deleteCommands)" with administrator privileges"#
    }

    /// O espaço liberado entra pelo delta de espaço livre no clean().
    private func cleanTimeMachineSnapshotsWithSudo() {
        let aggressiveMode = CleaningOptions.shared.aggressiveMode
        guard aggressiveMode else { return }
        let listResult = shell.execute("tmutil listlocalsnapshots /")
        guard listResult.exitCode == 0,
              let script = Self.timeMachineDeletionScript(listing: listResult.output, aggressiveMode: aggressiveMode)
        else { return }

        let result = shell.execute("osascript -e '\(script)'")
        if result.exitCode == 0 {
            logger.log("Snapshots locais do Time Machine removidos", level: .info)
        }
    }
}
