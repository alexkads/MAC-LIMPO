import Foundation

class IDECacheCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .ideCache

    // Caches de IDEs - JetBrains, VS Code, Cursor

    /// JetBrains - versões antigas podem ser removidas com segurança
    private func getJetBrainsPaths() -> [String] {
        var paths: [String] = []
        let jetBrainsPath = fileHelper.expandPath("~/Library/Application Support/JetBrains")

        if fileHelper.fileExists(atPath: jetBrainsPath) {
            let contents = fileHelper.contentsOfDirectory(atPath: jetBrainsPath)

            // Agrupar por produto para identificar versões antigas
            var productVersions: [String: [(version: String, path: String)]] = [:]

            for dir in contents {
                // Extrair nome do produto e versão (ex: Rider2024.3 -> Rider, 2024.3)
                if dir.range(of: #"^([A-Za-z]+)(\d+\.\d+)$"#, options: .regularExpression) != nil {
                    let fullPath = (jetBrainsPath as NSString).appendingPathComponent(dir)
                    let product = String(dir[dir.startIndex ..< dir.index(dir.startIndex, offsetBy: dir.count - 6)])
                    let version = String(dir.suffix(6))

                    if productVersions[product] == nil {
                        productVersions[product] = []
                    }
                    productVersions[product]?.append((version, fullPath))
                }
            }

            // Para cada produto, manter apenas a versão mais recente
            for (_, versions) in productVersions {
                let sorted = versions.sorted { $0.version > $1.version }
                if sorted.count > 1 {
                    // Adicionar todas exceto a mais recente
                    for i in 1 ..< sorted.count {
                        paths.append(sorted[i].path)
                    }
                }
            }
        }

        // Caches específicos do JetBrains (seguros de limpar)
        let jetBrainsCaches = [
            "~/Library/Caches/JetBrains",
            "~/Library/Logs/JetBrains"
        ]
        paths.append(contentsOf: jetBrainsCaches)

        return paths
    }

    /// VS Code. O workspaceStorage não entra aqui: tem regra própria
    /// (`orphanedWorkspaceStorage`).
    private let vscodePaths = [
        // Cache de extensões antigas
        "~/Library/Application Support/Code/CachedExtensionVSIXs",
        // Cache de dados
        "~/Library/Application Support/Code/Cache",
        "~/Library/Application Support/Code/CachedData",
        // Logs
        "~/Library/Application Support/Code/logs",
        // Crashpad
        "~/Library/Application Support/Code/Crashpad",
        // GPU Cache
        "~/Library/Application Support/Code/GPUCache",
        // WebStorage
        "~/Library/Application Support/Code/WebStorage"
    ]

    /// Cursor - similar ao VS Code
    private let cursorPaths = [
        "~/Library/Application Support/Cursor/CachedExtensionVSIXs",
        "~/Library/Application Support/Cursor/Cache",
        "~/Library/Application Support/Cursor/CachedData",
        "~/Library/Application Support/Cursor/logs",
        "~/Library/Application Support/Cursor/Crashpad",
        "~/Library/Application Support/Cursor/GPUCache"
    ]

    /// Outros IDEs
    private let otherIDEPaths = [
        // Zed
        "~/Library/Application Support/Zed/logs",
        "~/Library/Caches/dev.zed.Zed",
        // Visual Studio for Mac
        "~/Library/Caches/VisualStudio",
        "~/Library/Logs/VisualStudio",
        // Sublime Text
        "~/Library/Caches/com.sublimetext.4",
        // Atom (se ainda existir)
        "~/Library/Application Support/Atom/Cache",
        "~/.atom/cache",
        // Warp terminal - pasta de autoupdate pode ficar grande
        "~/Library/Application Support/dev.warp.Warp-Stable/autoupdate",
        "~/Library/Caches/dev.warp.Warp-Stable",
        // Lapce editor
        "~/Library/Application Support/dev.lapce.Lapce-Stable/logs",
        "~/Library/Caches/dev.lapce.Lapce-Stable"
    ]

    // MARK: - Extensões obsoletas e histórico local

    /// Pastas de extensões dos editores baseados em VS Code. Cada uma tem um
    /// `.obsolete` (JSON `{ "<publisher.ext-versão>": true }`) onde o próprio
    /// editor anota versões substituídas que ainda não conseguiu apagar.
    private let extensionDirs = [
        "~/.vscode/extensions",
        "~/.vscode-insiders/extensions",
        "~/.cursor/extensions",
        "~/.trae/extensions",
        "~/.antigravity/extensions",
        "~/.antigravity-ide/extensions",
        "~/.windsurf/extensions",
        "~/.kiro/extensions"
    ]

    /// Histórico local por arquivo (Timeline → Local History). Cresce sem
    /// limite; só entradas sem toque há mais de 90 dias são removidas.
    private let localHistoryDirs = [
        "~/Library/Application Support/Code/User/History",
        "~/Library/Application Support/Cursor/User/History"
    ]

    static let localHistoryMaxAgeDays = 90

    /// Estado por projeto (histórico de chat, buscas, layout). Antes era apagado
    /// inteiro, de vez; agora só sai o de projeto que não existe mais.
    private let workspaceStorageDirs = [
        "~/Library/Application Support/Code/User/workspaceStorage",
        "~/Library/Application Support/Cursor/User/workspaceStorage"
    ]

    static let workspaceStorageMaxAgeDays = 60

    /// Entradas de `storageDir` cujo `workspace.json` aponta para uma pasta ou
    /// `.code-workspace` local que não existe mais e que estão paradas há
    /// `maxAgeDays`. Remoto, sem `workspace.json`, ilegível ou num volume
    /// desmontado fica: sem prova de que o projeto sumiu, o estado é do usuário.
    static func orphanedWorkspaceStorage(
        in storageDir: String,
        maxAgeDays: Int = workspaceStorageMaxAgeDays,
        now: Date = Date()
    ) -> [String] {
        let helper = FileSystemHelper.shared
        let expanded = helper.expandPath(storageDir)
        let cutoff = now.addingTimeInterval(-Double(maxAgeDays) * 86400)
        return helper.contentsOfDirectory(atPath: expanded)
            .map { (expanded as NSString).appendingPathComponent($0) }
            .filter { entry in
                guard let project = workspaceProjectPath(entry),
                      !helper.fileExists(atPath: project) else { return false }
                return !isOnUnmountedVolume(project) && !helper.hasModifications(since: cutoff, atPath: entry)
            }
            .sorted()
    }

    /// O projeto local de uma entrada do workspaceStorage (`folder` ou
    /// `workspace` em file://), ou `nil` se não houver um.
    private static func workspaceProjectPath(_ entry: String) -> String? {
        let manifest = (entry as NSString).appendingPathComponent("workspace.json")
        guard let data = FileManager.default.contents(atPath: manifest),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let uri = (json["folder"] ?? json["workspace"]) as? String,
              let url = URL(string: uri), url.isFileURL
        else { return nil }
        return url.path
    }

    /// `/Volumes/<disco>/…` com o disco fora — o projeto pode voltar com ele.
    private static func isOnUnmountedVolume(_ path: String) -> Bool {
        let components = (path as NSString).pathComponents
        guard components.count > 2, components[1] == "Volumes" else { return false }
        return !FileManager.default.fileExists(atPath: "/Volumes/\(components[2])")
    }

    private func orphanedWorkspaceStorage() -> [String] {
        workspaceStorageDirs.flatMap { Self.orphanedWorkspaceStorage(in: $0) }
    }

    /// Extensões marcadas em `.obsolete` que ainda existem em disco. Só o que o
    /// editor já decidiu descartar — nunca inferimos por versão.
    static func obsoleteExtensionPaths(extensionsDir: String) -> [String] {
        let helper = FileSystemHelper.shared
        let expanded = helper.expandPath(extensionsDir)
        let marker = (expanded as NSString).appendingPathComponent(".obsolete")
        guard let data = FileManager.default.contents(atPath: marker),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }

        return json.keys
            .filter { !$0.isEmpty && !$0.contains("/") && $0 != "." && $0 != ".." }
            .map { (expanded as NSString).appendingPathComponent($0) }
            .filter { helper.fileExists(atPath: $0) }
            .sorted()
    }

    /// Entradas de histórico local sem modificação há mais de `maxAgeDays`.
    static func staleLocalHistoryPaths(historyDir: String, maxAgeDays: Int = localHistoryMaxAgeDays) -> [String] {
        let helper = FileSystemHelper.shared
        let expanded = helper.expandPath(historyDir)
        guard helper.fileExists(atPath: expanded) else { return [] }
        let cutoff = Double(maxAgeDays) * 86400
        return helper.contentsOfDirectory(atPath: expanded)
            .map { (expanded as NSString).appendingPathComponent($0) }
            .filter { path in
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                      let modDate = attrs[.modificationDate] as? Date else { return false }
                return Date().timeIntervalSince(modDate) > cutoff
            }
    }

    private func obsoleteExtensionPaths() -> [String] {
        extensionDirs.flatMap { Self.obsoleteExtensionPaths(extensionsDir: $0) }
    }

    private func staleLocalHistoryPaths() -> [String] {
        localHistoryDirs.flatMap { Self.staleLocalHistoryPaths(historyDir: $0) }
    }

    /// Mede extensões obsoletas e histórico local antigo para o relatório.
    private func scanObsoleteExtensionsAndHistory() async -> (size: Int64, items: [String]) {
        var size: Int64 = 0
        var items: [String] = []

        let obsoleteExtensions = obsoleteExtensionPaths()
        if !obsoleteExtensions.isEmpty {
            let extensionsSize = await fileHelper.totalSizeOfDirectoriesAsync(atPaths: obsoleteExtensions)
            size += extensionsSize
            items.append("Obsolete extensions: \(obsoleteExtensions.count) (\(fileHelper.formatBytes(extensionsSize)))")
        }

        let staleHistory = staleLocalHistoryPaths()
        let historySize = await fileHelper.totalSizeOfDirectoriesAsync(atPaths: staleHistory)
        if historySize > 0 {
            size += historySize
            items.append(
                "Local history older than \(Self.localHistoryMaxAgeDays) days: \(fileHelper.formatBytes(historySize))"
            )
        }
        return (size, items)
    }

    private func cleanObsoleteExtensionsAndHistory(
        bytesRemoved: inout Int64, filesRemoved: inout Int, errors: inout [String]
    ) async {
        for path in obsoleteExtensionPaths() + staleLocalHistoryPaths() {
            let size = await fileHelper.sizeOfDirectoryAsync(atPath: path)
            if trashOrRemove(path) {
                bytesRemoved += size
                filesRemoved += 1
            } else {
                errors.append(String(localized: "Failed to clean \((path as NSString).lastPathComponent)"))
            }
        }
    }

    /// Mede o workspaceStorage órfão para o relatório.
    private func scanOrphanedWorkspaceStorage() async -> (size: Int64, items: [String]) {
        let orphans = orphanedWorkspaceStorage()
        let size = await fileHelper.totalSizeOfDirectoriesAsync(atPaths: orphans)
        guard size > 0 else { return (0, []) }
        return (size, ["Orphaned workspace storage: \(orphans.count) (\(fileHelper.formatBytes(size)))"])
    }

    /// Só Lixeira, nunca de vez: o workspaceStorage guarda histórico de chat.
    private func cleanOrphanedWorkspaceStorage(
        bytesRemoved: inout Int64, filesRemoved: inout Int, errors: inout [String]
    ) async {
        for path in orphanedWorkspaceStorage() {
            let size = await fileHelper.sizeOfDirectoryAsync(atPath: path)
            if fileHelper.trashItem(atPath: path) {
                bytesRemoved += size
                filesRemoved += 1
            } else {
                errors.append(String(localized: "Could not move \((path as NSString).lastPathComponent) to the Trash."))
            }
        }
    }

    /// Lixeira primeiro (reversível); remoção direta só se a Lixeira recusar.
    private func trashOrRemove(_ path: String) -> Bool {
        if fileHelper.trashItem(atPath: path) { return true }
        do {
            try fileHelper.removeItem(atPath: path)
            return true
        } catch {
            logger.log("Falha ao remover: \(path)", level: .error)
            return false
        }
    }

    func scan(progress _: (@Sendable (String) -> Void)?) async -> ScanResult {
        var totalSize: Int64 = 0
        var pathSizes: [String: Int64] = [:]
        var items: [String] = []

        logger.log("Iniciando escaneamento de caches de IDEs", level: .info)

        // Extensões obsoletas (marcadas pelo próprio editor) e histórico local antigo
        let extras = await scanObsoleteExtensionsAndHistory()
        totalSize += extras.size
        items.append(contentsOf: extras.items)

        // workspaceStorage de projetos que não existem mais
        let orphans = await scanOrphanedWorkspaceStorage()
        totalSize += orphans.size
        items.append(contentsOf: orphans.items)

        // JetBrains - versões antigas
        let jetBrainsPaths = getJetBrainsPaths()
        var jetBrainsSize: Int64 = 0
        var jetBrainsOldVersions: [String] = []

        for path in jetBrainsPaths {
            let expandedPath = path.hasPrefix("~") ? fileHelper.expandPath(path) : path
            if fileHelper.fileExists(atPath: expandedPath) {
                let size = await fileHelper.sizeOfDirectoryAsync(atPath: expandedPath)
                if size > 0 {
                    jetBrainsSize += size
                    pathSizes[expandedPath] = size
                    let name = (expandedPath as NSString).lastPathComponent
                    if !name.contains("Caches"), !name.contains("Logs") {
                        jetBrainsOldVersions.append(name)
                    }
                }
            }
        }

        if jetBrainsSize > 0 {
            totalSize += jetBrainsSize
            var description = "JetBrains: \(fileHelper.formatBytes(jetBrainsSize))"
            if !jetBrainsOldVersions.isEmpty {
                description += " (\(jetBrainsOldVersions.count) versões antigas)"
            }
            items.append(description)
            logger.log(
                "JetBrains: \(fileHelper.formatBytes(jetBrainsSize)) - \(jetBrainsOldVersions.joined(separator: ", "))",
                level: .debug
            )
        }

        // VS Code
        var vscodeSize: Int64 = 0
        for path in vscodePaths {
            let expandedPath = fileHelper.expandPath(path)
            if fileHelper.fileExists(atPath: expandedPath) {
                let size = await fileHelper.sizeOfDirectoryAsync(atPath: expandedPath)
                vscodeSize += size
                pathSizes[expandedPath] = size
            }
        }
        if vscodeSize > 0 {
            totalSize += vscodeSize
            items.append("VS Code: \(fileHelper.formatBytes(vscodeSize))")
            logger.log("VS Code: \(fileHelper.formatBytes(vscodeSize))", level: .debug)
        }

        // Cursor
        var cursorSize: Int64 = 0
        for path in cursorPaths {
            let expandedPath = fileHelper.expandPath(path)
            if fileHelper.fileExists(atPath: expandedPath) {
                let size = await fileHelper.sizeOfDirectoryAsync(atPath: expandedPath)
                cursorSize += size
                pathSizes[expandedPath] = size
            }
        }
        if cursorSize > 0 {
            totalSize += cursorSize
            items.append("Cursor: \(fileHelper.formatBytes(cursorSize))")
            logger.log("Cursor: \(fileHelper.formatBytes(cursorSize))", level: .debug)
        }

        // Outros IDEs
        var otherSize: Int64 = 0
        for path in otherIDEPaths {
            let expandedPath = fileHelper.expandPath(path)
            if fileHelper.fileExists(atPath: expandedPath) {
                let size = await fileHelper.sizeOfDirectoryAsync(atPath: expandedPath)
                otherSize += size
                pathSizes[expandedPath] = size
            }
        }
        if otherSize > 0 {
            totalSize += otherSize
            items.append("Outros IDEs: \(fileHelper.formatBytes(otherSize))")
            logger.log("Outros IDEs: \(fileHelper.formatBytes(otherSize))", level: .debug)
        }

        logger.log("Escaneamento de IDEs concluído: \(fileHelper.formatBytes(totalSize))", level: .info)

        return ScanResult(
            category: category,
            estimatedSize: totalSize,
            itemCount: items.count,
            items: items,
            pathSizes: pathSizes
        )
    }

    func clean() async -> CleaningResult {
        var bytesRemoved: Int64 = 0
        var filesRemoved = 0
        var errors: [String] = []

        logger.log("Iniciando limpeza de caches de IDEs", level: .info)
        let startTime = Date()

        // Extensões obsoletas e histórico local antigo (Lixeira)
        await cleanObsoleteExtensionsAndHistory(bytesRemoved: &bytesRemoved, filesRemoved: &filesRemoved, errors: &errors)

        // workspaceStorage de projetos que não existem mais (Lixeira)
        await cleanOrphanedWorkspaceStorage(bytesRemoved: &bytesRemoved, filesRemoved: &filesRemoved, errors: &errors)

        // Limpar JetBrains (versões antigas e caches)
        let jetBrainsPaths = getJetBrainsPaths()
        for path in jetBrainsPaths {
            let expandedPath = path.hasPrefix("~") ? fileHelper.expandPath(path) : path
            if fileHelper.fileExists(atPath: expandedPath) {
                let size = await fileHelper.sizeOfDirectoryAsync(atPath: expandedPath)
                let name = (expandedPath as NSString).lastPathComponent

                do {
                    try fileHelper.removeItem(atPath: expandedPath)
                    bytesRemoved += size
                    filesRemoved += 1
                    logger.log("Removido JetBrains \(name): \(fileHelper.formatBytes(size))", level: .debug)
                } catch {
                    errors.append(String(localized: "Failed to clean \(name)"))
                    logger.log("Falha ao remover: \(expandedPath)", level: .error)
                }
            }
        }

        // Limpar VS Code (incluindo workspaceStorage)
        for path in vscodePaths {
            let expandedPath = fileHelper.expandPath(path)
            if fileHelper.fileExists(atPath: expandedPath) {
                let size = await fileHelper.sizeOfDirectoryAsync(atPath: expandedPath)
                do {
                    try fileHelper.removeItem(atPath: expandedPath)
                    bytesRemoved += size
                    filesRemoved += 1
                    logger.log("Removido VS Code cache: \(fileHelper.formatBytes(size))", level: .debug)
                } catch {
                    logger.log("Falha ao remover VS Code cache: \(path)", level: .error)
                }
            }
        }

        // Limpar Cursor (incluindo workspaceStorage)
        for path in cursorPaths {
            let expandedPath = fileHelper.expandPath(path)
            if fileHelper.fileExists(atPath: expandedPath) {
                let size = await fileHelper.sizeOfDirectoryAsync(atPath: expandedPath)
                do {
                    try fileHelper.removeItem(atPath: expandedPath)
                    bytesRemoved += size
                    filesRemoved += 1
                    logger.log("Removido Cursor cache: \(fileHelper.formatBytes(size))", level: .debug)
                } catch {
                    logger.log("Falha ao remover Cursor cache: \(path)", level: .error)
                }
            }
        }

        // Limpar outros IDEs
        for path in otherIDEPaths {
            let expandedPath = fileHelper.expandPath(path)
            if fileHelper.fileExists(atPath: expandedPath) {
                let size = await fileHelper.sizeOfDirectoryAsync(atPath: expandedPath)
                do {
                    try fileHelper.removeItem(atPath: expandedPath)
                    bytesRemoved += size
                    filesRemoved += 1
                } catch {
                    // Ignorar erros
                }
            }
        }

        let executionTime = Date().timeIntervalSince(startTime)
        logger.log("Limpeza de IDEs concluída: \(fileHelper.formatBytes(bytesRemoved)) liberados", level: .info)

        return CleaningResult(
            category: category,
            bytesRemoved: bytesRemoved,
            filesRemoved: filesRemoved,
            errors: errors,
            executionTime: executionTime,
            success: errors.isEmpty
        )
    }
}
