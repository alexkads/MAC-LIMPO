import Foundation

/// O que ficou parado no `/tmp` (regra em `staleTemporaryItems`), para a
/// Lixeira. Só isso: os caches que esta categoria listava são de outras, e o
/// único que sobrava (`Webpage Previews`, do Safari) era contado no scan e
/// sempre pulado na limpeza.
class TempFilesCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .tempFiles

    func scan(progress _: (@Sendable (String) -> Void)?) async -> ScanResult {
        let stale = await runBlocking { Self.staleTemporaryItems() }
        let sizes = await fileHelper.sizesOfDirectoriesAsync(atPaths: stale).filter { $0.value > 0 }
        let total = sizes.values.reduce(0, +)
        return ScanResult(
            category: category,
            estimatedSize: total,
            itemCount: sizes.count,
            items: total > 0 ? ["tmp: \(fileHelper.formatBytes(total))"] : [],
            pathSizes: sizes
        )
    }

    func clean() async -> CleaningResult {
        let startTime = Date()
        var bytesRemoved: Int64 = 0
        var filesRemoved = 0
        var errors: [String] = []
        await cleanTmpDirectory(bytesRemoved: &bytesRemoved, filesRemoved: &filesRemoved, errors: &errors)
        return CleaningResult(
            category: category,
            bytesRemoved: bytesRemoved,
            filesRemoved: filesRemoved,
            errors: errors,
            executionTime: Date().timeIntervalSince(startTime),
            success: errors.isEmpty
        )
    }

    static let tmpMaxAgeDays = 7

    /// Itens de `folder` (o /tmp) que podem ir para a Lixeira: do usuário,
    /// arquivos ou pastas comuns, sem nada modificado dentro há mais de 7 dias e
    /// sem socket ou FIFO — é por eles que processos vivos conversam (ssh-agent,
    /// tmux, IDEs), e tirá-los derruba essas sessões. Ocultos e `com.apple.*`
    /// ficam. Nas pastas de sessões (`sessionDepth`) a idade conta por sessão.
    static func staleTemporaryItems(
        in folder: String = "/tmp",
        olderThanDays days: Int = tmpMaxAgeDays,
        now: Date = Date(),
        owner: uid_t = getuid()
    ) -> [String] {
        let helper = FileSystemHelper.shared
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        return candidates(in: folder, owner: owner)
            .filter { path in
                guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                      (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == owner,
                      let type = attributes[.type] as? FileAttributeType,
                      type == .typeRegular || type == .typeDirectory
                else { return false }
                return !helper.hasModifications(since: cutoff, atPath: path)
                    && !(type == .typeDirectory && containsSocketOrPipe(atPath: path))
            }
            .sorted()
    }

    /// Pastas do /tmp que juntam várias sessões e quase nunca ficam paradas
    /// por inteiro — e quantos níveis abaixo está cada sessão. O Claude Code
    /// guarda scratchpads em `claude-<uid>/<projeto>/<sessão>`, onde um
    /// `CARGO_TARGET_DIR` abandonado passa de 10 GB; como sempre há alguma
    /// sessão escrevendo ali, julgar a pasta inteira nunca levava nada.
    static func sessionDepth(ofTopLevel name: String, owner: uid_t) -> Int {
        name == "claude-\(owner)" ? 2 : 0
    }

    /// Os itens julgados um a um: o primeiro nível de `folder`, trocando cada
    /// pasta de sessões pelas suas sessões (arquivos soltos no caminho contam
    /// sozinhos). Só desce em pastas do próprio usuário, sem seguir links.
    private static func candidates(in folder: String, owner: uid_t) -> [String] {
        children(of: folder).filter { !$0.name.hasPrefix("com.apple.") }.flatMap { top -> [String] in
            let depth = sessionDepth(ofTopLevel: top.name, owner: owner)
            var level = [top.path]
            for _ in 0 ..< depth {
                level = level.flatMap { path in
                    isOwnedDirectory(path, owner: owner) ? children(of: path).map(\.path) : [path]
                }
            }
            return level
        }
    }

    private static func children(of folder: String) -> [(name: String, path: String)] {
        FileSystemHelper.shared.contentsOfDirectory(atPath: folder)
            .filter { !$0.hasPrefix(".") }
            .map { ($0, (folder as NSString).appendingPathComponent($0)) }
    }

    private static func isOwnedDirectory(_ path: String, owner: uid_t) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return false }
        return attributes[.type] as? FileAttributeType == .typeDirectory
            && (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == owner
    }

    /// Há socket ou FIFO dentro da pasta `path`? Na dúvida (pasta ilegível), sim.
    static func containsSocketOrPipe(atPath path: String) -> Bool {
        var unreadable = false
        guard let enumerator = FileManager.default.enumerator(
            at: URL(fileURLWithPath: path),
            includingPropertiesForKeys: [.fileResourceTypeKey],
            errorHandler: { _, _ in
                unreadable = true
                return false
            }
        ) else { return true }
        while let child = enumerator.nextObject() as? URL {
            let type = try? child.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType
            if type == .socket || type == .namedPipe { return true }
        }
        return unreadable
    }

    /// /tmp vai para a Lixeira, não é apagado de vez: o que alguém guardou ali
    /// ainda pode voltar.
    private func cleanTmpDirectory(bytesRemoved: inout Int64, filesRemoved: inout Int, errors: inout [String]) async {
        let stale = Self.staleTemporaryItems()
        for itemPath in stale {
            let size = await fileHelper.sizeOfDirectoryAsync(atPath: itemPath)
            if fileHelper.trashItem(atPath: itemPath) {
                bytesRemoved += size
                filesRemoved += 1
            } else {
                errors
                    .append(
                        String(localized: "Could not move \((itemPath as NSString).lastPathComponent) to the Trash.")
                    )
            }
        }
        Logger.shared.info("/tmp cleanup: \(stale.count) stale items")
    }
}
