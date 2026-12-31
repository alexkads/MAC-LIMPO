import Foundation

/// Descreve um alvo de limpeza baseado em path para `PathBasedCleaningService`.
struct CleanTarget {
    enum Strategy {
        /// Remove o próprio path (arquivo ou diretório inteiro).
        case removeItem
        /// Preserva o diretório e remove apenas os filhos (útil p/ caches
        /// dentro de pastas que o app espera continuar existindo).
        case removeContents
    }

    let path: String
    /// Rótulo amigável para relatório; default = último componente do path.
    let label: String?
    let strategy: Strategy
    /// Se definido, só considera itens modificados há mais de N dias.
    let olderThanDays: Int?
    /// Se `true`, só é considerado quando o modo agressivo está ligado
    /// (cache grande mas regenerável, custoso de reconstruir).
    let aggressive: Bool
    /// Com `.removeContents`: preserva os N filhos modificados mais recentemente
    /// (versões instaladas de uma ferramenta: só as antigas saem). Também nunca
    /// remove o filho para onde aponta um link da pasta ou da pasta-mãe
    /// (`current -> releases/0.169.0`).
    let keepNewest: Int?

    init(
        _ path: String,
        label: String? = nil,
        strategy: Strategy = .removeItem,
        olderThanDays: Int? = nil,
        aggressive: Bool = false,
        keepNewest: Int? = nil
    ) {
        self.path = path
        self.label = label
        self.strategy = strategy
        self.olderThanDays = olderThanDays
        self.aggressive = aggressive
        self.keepNewest = keepNewest
    }
}

/// Base concreta que implementa `scan`/`clean` uma única vez para os ~25 services
/// que apenas medem e removem uma lista de paths. Subclasses só fornecem os alvos:
///
/// ```swift
/// final class HomebrewCleaningService: PathBasedCleaningService {
///     init() { super.init(category: .homebrew, targets: [CleanTarget("~/Library/Caches/Homebrew")]) }
/// }
/// ```
class PathBasedCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory
    let targets: [CleanTarget]
    /// Se `true` (produção), remoções vão para a Lixeira (reversível). Testes usam
    /// `false` para apagar direto em diretório temporário sem poluir a Lixeira real.
    let useTrash: Bool
    /// O que está aberto agora: o que um processo usa fica (`Activity`).
    private let activity: @Sendable () -> Activity

    init(category: CleaningCategory, targets: [CleanTarget], useTrash: Bool = true,
         activity: @escaping @Sendable () -> Activity = Activity.current) {
        self.category = category
        self.targets = targets
        self.useTrash = useTrash
        self.activity = activity
    }

    /// Alvos considerados agora: exclui os agressivos quando o modo está desligado
    /// e, sem Full Disk Access, os que ficam em áreas protegidas por TCC — tocar
    /// neles só abriria um diálogo de permissão por container.
    private var activeTargets: [CleanTarget] {
        let aggressiveOn = CleaningOptions.shared.aggressiveMode
        let hasFullDiskAccess = PermissionsHelper.hasFullDiskAccessCached()
        return currentTargets().filter { target in
            guard !target.aggressive || aggressiveOn else { return false }
            return hasFullDiskAccess || !PermissionsHelper.requiresFullDiskAccess(path: target.path)
        }
    }

    /// Os alvos de agora. Quem depende do estado do disco (versões instaladas)
    /// recalcula aqui, para o app aberto não trabalhar com uma lista velha.
    func currentTargets() -> [CleanTarget] {
        targets
    }

    // MARK: - Scan

    func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        progress?(String(localized: "Scanning \(category.displayName)…"))

        let targets = activeTargets
        let activity = activity()
        let measured = await withTaskGroup(of: (Int, [String: Int64], [String: Int64]).self) { group in
            for (index, target) in targets.enumerated() {
                group.addTask {
                    let paths = self.expandedRoots(of: target).flatMap { self.removablePaths(for: target, expanded: $0) }
                    let busy = Set(paths.filter { activity.user(of: $0) != nil })
                    let sizes = await self.fileHelper.sizesOfDirectoriesAsync(atPaths: paths)
                    return (index, sizes.filter { !busy.contains($0.key) }, sizes.filter { busy.contains($0.key) })
                }
            }
            var results: [(Int, [String: Int64], [String: Int64])] = []
            for await result in group {
                results.append(result)
            }
            return results.sorted { $0.0 < $1.0 }
        }
        var sizes: [String: Int64] = [:]
        var items: [String] = []
        var kept: [String: Int64] = [:]
        for (index, paths, busy) in measured {
            kept.merge(busy, uniquingKeysWith: max)
            sizes.merge(paths, uniquingKeysWith: max)
            let size = ScanResult.uniquePathSize(paths)
            if size > 0 {
                items.append("\(displayName(for: targets[index])): \(fileHelper.formatBytes(size))")
            }
        }
        let totalSize = sizes.values.reduce(0, +)
        var result = ScanResult(
            category: category,
            estimatedSize: totalSize,
            itemCount: items.count,
            items: items,
            pathSizes: sizes
        )
        result.keepInUse(kept, activity: activity)
        return result
    }

    // MARK: - Clean

    func clean() async -> CleaningResult {
        let startTime = Date()
        var bytesRemoved: Int64 = 0
        var filesRemoved = 0
        var errors: [String] = []

        logger.log("Iniciando limpeza de \(category.rawValue)", level: .info)

        for target in activeTargets {
            for itemPath in expandedRoots(of: target).flatMap({ removablePaths(for: target, expanded: $0) }) {
                let size = await fileHelper.sizeOfDirectoryAsync(atPath: itemPath)
                // Conferido na hora: algo pode ter aberto depois do scan.
                guard activity().user(of: itemPath) == nil else { continue }

                // Preferimos a Lixeira (reversível); só apagamos de vez se a Lixeira falhar.
                if useTrash, fileHelper.trashItem(atPath: itemPath) {
                    bytesRemoved += size
                    filesRemoved += 1
                    continue
                }

                do {
                    try fileHelper.removeItem(atPath: itemPath)
                    bytesRemoved += size
                    filesRemoved += 1
                } catch {
                    errors.append(String(localized: "Failed to clean \(itemPath)"))
                    logger.log("Falha ao remover: \(itemPath)", level: .error)
                }
            }
        }

        logger.log(
            "Limpeza \(category.rawValue) concluída: \(fileHelper.formatBytes(bytesRemoved)) liberados",
            level: .info
        )
        return CleaningResult(
            category: category,
            bytesRemoved: bytesRemoved,
            filesRemoved: filesRemoved,
            errors: errors,
            executionTime: Date().timeIntervalSince(startTime),
            success: errors.isEmpty
        )
    }

    // MARK: - Helpers (internal p/ testes)

    /// Lista concreta de paths que serão removidos para um alvo, já aplicando
    /// estratégia (item vs conteúdo) e filtro de idade.
    func removablePaths(for target: CleanTarget, expanded: String) -> [String] {
        guard fileHelper.fileExists(atPath: expanded) else { return [] }
        switch target.strategy {
        case .removeItem:
            if let days = target.olderThanDays, !isOlderThan(days, path: expanded) { return [] }
            return [expanded]
        case .removeContents:
            var children = fileHelper.contentsOfDirectory(atPath: expanded)
                .map { (expanded as NSString).appendingPathComponent($0) }
            if let keep = target.keepNewest {
                let linked = Self.linkTargets(near: expanded)
                // Ficam as N mais novas e, além delas, a apontada por um link.
                let newest = Set(children.sorted { modificationDate($0) > modificationDate($1) }.prefix(keep))
                children = children.filter {
                    !newest.contains($0) && !linked.contains(URL(fileURLWithPath: $0).resolvingSymlinksInPath().path)
                }.sorted()
            }
            return children.filter { child in
                guard let days = target.olderThanDays else { return true }
                return isOlderThan(days, path: child)
            }
        }
    }

    /// Os caminhos de `target.path`, com `*` resolvido componente a componente
    /// (`~/.claude/projects/*/*/tool-results`). Sem curinga, o próprio caminho.
    func expandedRoots(of target: CleanTarget) -> [String] {
        let expanded = fileHelper.expandPath(target.path)
        guard expanded.contains("*") else { return [expanded] }
        var paths = ["/"]
        for component in expanded.split(separator: "/").map(String.init) {
            if component.contains("*") {
                paths = paths.flatMap { parent in
                    fileHelper.contentsOfDirectory(atPath: parent)
                        .filter { fnmatch(component, $0, 0) == 0 }
                        .map { (parent as NSString).appendingPathComponent($0) }
                }
            } else {
                paths = paths.map { ($0 as NSString).appendingPathComponent(component) }
            }
        }
        return paths.filter { fileHelper.fileExists(atPath: $0) }.sorted()
    }

    /// Destinos (resolvidos) dos links simbólicos em `folder` e na pasta-mãe.
    static func linkTargets(near folder: String) -> Set<String> {
        let fileManager = FileManager.default
        let parent = (folder as NSString).deletingLastPathComponent
        return Set([folder, parent].flatMap { directory -> [String] in
            ((try? fileManager.contentsOfDirectory(atPath: directory)) ?? []).compactMap { name in
                let path = (directory as NSString).appendingPathComponent(name)
                guard (try? fileManager.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeSymbolicLink
                else { return nil }
                return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            }
        })
    }

    private func modificationDate(_ path: String) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date) ?? .distantPast
    }

    /// Tamanho estimado de um alvo (soma dos paths removíveis).
    func measuredSize(of target: CleanTarget) -> Int64 {
        expandedRoots(of: target).flatMap { removablePaths(for: target, expanded: $0) }
            .reduce(0) { $0 + fileHelper.sizeOfDirectory(atPath: $1) }
    }

    /// Igual a `measuredSize`, mas mede os paths em paralelo (fora do pool
    /// cooperativo). Usado pelo `scan` para aproveitar os núcleos do Mac.
    func measuredSizeAsync(of target: CleanTarget) async -> Int64 {
        let paths = expandedRoots(of: target).flatMap { removablePaths(for: target, expanded: $0) }
        return await withTaskGroup(of: Int64.self) { group in
            for path in paths {
                group.addTask { await self.fileHelper.sizeOfDirectoryAsync(atPath: path) }
            }
            var total: Int64 = 0
            for await size in group {
                total += size
            }
            return total
        }
    }

    func isOlderThan(_ days: Int, path: String) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let modDate = attrs[.modificationDate] as? Date else { return false }
        return Date().timeIntervalSince(modDate) > Double(days) * 86400
    }

    private func displayName(for target: CleanTarget) -> String {
        target.label ?? (target.path as NSString).lastPathComponent
    }
}
