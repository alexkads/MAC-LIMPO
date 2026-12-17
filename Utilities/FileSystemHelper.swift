import Foundation
import os.log

/// Singleton imutável (só mantém um FileManager) — seguro para usar entre threads.
final class FileSystemHelper: @unchecked Sendable {
    static let shared = FileSystemHelper()
    private let fileManager = FileManager.default

    /// Tamanho ocupado por uma pasta (ou arquivo), como o `du -sk`: medido no
    /// processo pelo `DirectorySizer`, com todos os núcleos. Bloqueia quem
    /// chama; de código `async` use `sizeOfDirectoryAsync`.
    @available(*, noasync, message: "Bloqueia a thread; use await sizeOfDirectoryAsync(atPath:)")
    func sizeOfDirectory(atPath path: String, cancellation: CancellationFlag? = nil) -> Int64 {
        DirectorySizer.shared.sizesBlocking(of: [path], cancellation: cancellation)[path] ?? 0
    }

    /// Mede vários caminhos de uma vez (os que não existem ficam de fora).
    /// Bloqueia quem chama; de código `async` use `sizesOfDirectoriesAsync`.
    @available(*, noasync, message: "Bloqueia a thread; use await sizesOfDirectoriesAsync(atPaths:)")
    func sizesOfDirectories(atPaths paths: [String], cancellation: CancellationFlag? = nil) -> [String: Int64] {
        DirectorySizer.shared.sizesBlocking(of: paths, cancellation: cancellation)
    }

    /// Tamanho de uma pasta sem prender a thread de quem chama. Cancelar a
    /// `Task` abandona a leitura.
    func sizeOfDirectoryAsync(atPath path: String) async -> Int64 {
        await DirectorySizer.shared.sizes(of: [path])[path] ?? 0
    }

    /// Vários caminhos de uma vez, sem prender thread: todos entram na mesma
    /// fila do `DirectorySizer`, e as pastas grandes se espalham pelos núcleos.
    ///
    /// Com `reuseUnchanged`, pastas cuja data de modificação não mudou desde a
    /// última medição (e medidas há menos de `sizeCacheLifetime`) não são lidas
    /// de novo — ver `DirectorySizeCache`.
    func sizesOfDirectoriesAsync(atPaths paths: [String], reuseUnchanged: Bool = false) async -> [String: Int64] {
        guard !paths.isEmpty else { return [:] }

        var sizes: [String: Int64] = [:]
        var toMeasure = paths
        var stamps: [String: Date] = [:]
        if reuseUnchanged {
            toMeasure = []
            for path in paths {
                guard let stamp = Self.modificationDate(ofPath: path) else { continue }
                if let cached = Self.sizeCache.size(for: path, modifiedAt: stamp) {
                    sizes[path] = cached
                } else {
                    stamps[path] = stamp
                    toMeasure.append(path)
                }
            }
            guard !toMeasure.isEmpty else { return sizes }
        }

        if Task.isCancelled { return sizes }
        for (path, size) in await DirectorySizer.shared.sizes(of: toMeasure) {
            sizes[path] = size
            if let stamp = stamps[path] {
                Self.sizeCache.store(size, for: path, modifiedAt: stamp)
            }
        }
        return sizes
    }

    /// Medições reaproveitadas entre scans (`sizesOfDirectoriesAsync(reuseUnchanged:)`).
    static let sizeCache = DirectorySizeCache()

    /// Data de modificação do próprio diretório (nil se não existir).
    static func modificationDate(ofPath path: String) -> Date? {
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate
    }

    /// Soma dos tamanhos de `paths`. Conveniência para os services que só
    /// querem o total de um alvo com muitos paths concretos.
    func totalSizeOfDirectoriesAsync(atPaths paths: [String]) async -> Int64 {
        await sizesOfDirectoriesAsync(atPaths: paths).values.reduce(0, +)
    }

    /// Remove diretório ou arquivo com fallback para rm -rf
    func removeItem(atPath path: String) throws {
        do {
            try fileManager.removeItem(atPath: path)
        } catch {
            // Se falhar (ex: permissão ou locked), tenta forçar via rm.
            // Path como argumento (sem shell) — seguro para aspas/espaços.
            let result = ShellExecutor.shared.run("/bin/rm", ["-rf", path])

            if result.exitCode != 0 {
                // Se ambos falharem, retorna o erro original
                throw error
            }
        }
    }

    /// Move um item para a Lixeira (reversível). Retorna `true` em caso de sucesso.
    /// Preferível a `removeItem` para limpeza acionada pelo usuário: dá a chance de
    /// restaurar. Falha (retorna false) em volumes/paths sem suporte a Lixeira.
    @discardableResult
    func trashItem(atPath path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        do {
            try fileManager.trashItem(at: url, resultingItemURL: nil)
            return true
        } catch {
            Logger.shared.log("Falha ao mover para a Lixeira: \(path) — \(error.localizedDescription)", level: .warning)
            return false
        }
    }

    /// `true` se o item, ou qualquer coisa dentro dele, foi modificado em `cutoff`
    /// ou depois. Para na primeira modificação recente. Na dúvida (atributos ou
    /// subpastas ilegíveis) responde `true`: quem pergunta só apaga o que prova
    /// estar parado. Não segue links simbólicos.
    func hasModifications(since cutoff: Date, atPath path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let values = try? url.resourceValues(forKeys: keys),
              let modified = values.contentModificationDate else { return true }
        if modified >= cutoff { return true }
        guard values.isDirectory == true, values.isSymbolicLink != true else { return false }

        var unreadable = false
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.contentModificationDateKey],
            errorHandler: { _, _ in
                unreadable = true
                return false
            }
        ) else { return true }
        while let child = enumerator.nextObject() as? URL {
            guard let date = try? child.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  date < cutoff else { return true }
        }
        return unreadable
    }

    /// Quando o item entrou na pasta onde está (a "Data de Adição" do Finder);
    /// sem esse atributo, a data de criação.
    func dateAdded(atPath path: String) -> Date? {
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [
            .addedToDirectoryDateKey,
            .creationDateKey
        ])
        return values?.addedToDirectoryDate ?? values?.creationDate
    }

    /// Lista conteúdo de diretório
    func contentsOfDirectory(atPath path: String) -> [String] {
        do {
            return try fileManager.contentsOfDirectory(atPath: path)
        } catch {
            return []
        }
    }

    /// Verifica se path existe
    func fileExists(atPath path: String) -> Bool {
        fileManager.fileExists(atPath: path)
    }

    /// Expande ~ para home directory
    func expandPath(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }

    /// Obtém espaço disponível em disco.
    ///
    /// Usa `volumeAvailableCapacityForImportantUsage`, que no APFS reflete o espaço
    /// realmente disponível (incluindo o purgeable que o macOS libera sob demanda) —
    /// o mesmo número que o Finder mostra. Faz fallback para `.systemFreeSize`.
    func availableDiskSpace() -> Int64 {
        let homeURL = URL(fileURLWithPath: NSHomeDirectory())
        if let values = try? homeURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let importantAvailable = values.volumeAvailableCapacityForImportantUsage
        {
            return importantAvailable
        }
        do {
            let systemAttributes = try fileManager.attributesOfFileSystem(forPath: NSHomeDirectory())
            if let freeSize = systemAttributes[.systemFreeSize] as? Int64 {
                return freeSize
            }
        } catch {
            Logger.shared.log("Falha ao ler espaço livre do disco: \(error.localizedDescription)", level: .warning)
        }
        return 0
    }

    /// Obtém tamanho total do disco
    func totalDiskSpace() -> Int64 {
        do {
            let systemAttributes = try fileManager.attributesOfFileSystem(forPath: NSHomeDirectory())
            if let totalSize = systemAttributes[.systemSize] as? Int64 {
                return totalSize
            }
        } catch {
            Logger.shared.log("Falha ao ler tamanho total do disco: \(error.localizedDescription)", level: .warning)
        }
        return 0
    }

    /// Formata bytes para string legível
    func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Conta arquivos em diretório
    func countFiles(inDirectory path: String) -> Int {
        var count = 0
        if let enumerator = fileManager.enumerator(atPath: path) {
            while enumerator.nextObject() != nil {
                count += 1
            }
        }
        return count
    }
}

// MARK: - Logger movido para Services/Logger.swift
