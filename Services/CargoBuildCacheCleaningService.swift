import Foundation

/// Limpa o `build-dir` do Cargo em `~/.cargo/build/<2 hex>/<14 hex>`
/// (`build.build-dir = "{cargo-cache-home}/build/{workspace-path-hash}"`, Cargo
/// 1.91+): dependências compiladas, incremental e build scripts de todos os
/// projetos Rust, uma pasta por workspace e por worktree. Costuma ser a maior
/// pasta do disco (100 GB aqui) e ficava escondida dentro de Rust Targets, que é
/// sobre as pastas `target/` dos projetos.
///
/// Tudo é reconstruído no próximo build. A remoção é definitiva, como num
/// `cargo clean`: na Lixeira não liberaria espaço. Fica de fora a pasta com build
/// agora (lock do Cargo preso) ou na última hora — entre um build e outro o lock
/// fica livre, e uma sessão pode estar compilando ali.
final class CargoBuildCacheCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .cargoBuildCache

    private let cargoHome: String
    private let idleInterval: TimeInterval
    /// Só para o teste dos locks do Cargo, que já está lá.
    private let locks = RustTargetsCleaningService()

    init(cargoHome: String = ProcessInfo.processInfo.environment["CARGO_HOME"] ?? "~/.cargo",
         idleInterval: TimeInterval = 3600) {
        self.cargoHome = cargoHome
        self.idleInterval = idleInterval
    }

    /// Por que uma pasta fica de fora.
    enum KeepReason: Equatable {
        case buildRunning
        case builtRecently(Date)
    }

    /// Pastas de build do Cargo, cada uma com o motivo de ficar, se houver.
    func folders() -> [(path: String, keep: KeepReason?)] {
        let home = fileHelper.expandPath(cargoHome)
        return RustTargetsCleaningService.cargoBuildDirectories(cargoHome: home).map { path in
            if locks.isBuildInProgress(targetPath: path) { return (path, .buildRunning) }
            let lastBuild = RustTargetsCleaningService.lastUse(path)
            if lastBuild >= Date().addingTimeInterval(-idleInterval) { return (path, .builtRecently(lastBuild)) }
            return (path, nil)
        }
    }

    static func describe(_ path: String, size: String, keep: KeepReason) -> String {
        let name = (path as NSString).abbreviatingWithTildeInPath
        switch keep {
        case .buildRunning:
            return String(localized: "\(name) (\(size)) — a Cargo build is running")
        case let .builtRecently(date):
            let when = date.formatted(.relative(presentation: .named))
            return String(localized: "\(name) (\(size)) — built \(when)")
        }
    }

    func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        progress?(String(localized: "Scanning Cargo build cache…"))
        let found = await runBlocking { self.folders() }
        let sizes = await fileHelper.sizesOfDirectoriesAsync(atPaths: found.map(\.path))
        let measured = found.map { (path: $0.path, keep: $0.keep, size: sizes[$0.path] ?? 0) }
            .filter { $0.size > 0 }
            .sorted { $0.size > $1.size }
        let cleanable = measured.filter { $0.keep == nil }
        let kept = measured.filter { $0.keep != nil }

        var result = ScanResult(
            category: category,
            estimatedSize: cleanable.reduce(0) { $0 + $1.size },
            itemCount: cleanable.count,
            items: cleanable.map { "\(($0.path as NSString).abbreviatingWithTildeInPath) (\(fileHelper.formatBytes($0.size)))" },
            pathSizes: Dictionary(cleanable.map { ($0.path, $0.size) }, uniquingKeysWith: max)
        )
        result.keptSize = kept.reduce(0) { $0 + $1.size }
        result.keptItems = kept.compactMap { item in
            item.keep.map { Self.describe(item.path, size: fileHelper.formatBytes(item.size), keep: $0) }
        }
        logger.log("Cache de build do Cargo: \(fileHelper.formatBytes(result.estimatedSize)) limpáveis, "
            + "\(fileHelper.formatBytes(result.keptSize)) em uso", level: .info)
        return result
    }

    func clean() async -> CleaningResult {
        let startTime = Date()
        var bytesRemoved: Int64 = 0
        var filesRemoved = 0
        var errors: [String] = []

        // Refeito na hora: um build pode ter começado depois do scan.
        let targets = await runBlocking { self.folders() }.filter { $0.keep == nil }.map(\.path)
        for path in targets {
            let size = await fileHelper.sizeOfDirectoryAsync(atPath: path)
            let removed: Bool = await runBlocking {
                // Confere de novo logo antes de apagar.
                guard !self.locks.isBuildInProgress(targetPath: path) else { return false }
                do {
                    try self.fileHelper.removeItem(atPath: path)
                    return true
                } catch {
                    logger.log("Falha ao remover \(path): \(error.localizedDescription)", level: .error)
                    return false
                }
            }
            if removed {
                bytesRemoved += size
                filesRemoved += 1
                logger.log("Removido cache de build do Cargo: \(path)", level: .info)
            } else {
                errors.append(String(localized: "Could not remove \((path as NSString).abbreviatingWithTildeInPath)"))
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
