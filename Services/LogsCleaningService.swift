import Foundation

/// Arquivos de log parados há mais de 30 dias, apagados de vez.
///
/// O scan e a limpeza usam a mesma lista (`oldLogFiles`), então o total mostrado
/// é o que sai. A idade é a de cada arquivo: antes valia a data da pasta, que
/// não muda quando um arquivo dentro dela cresce — uma pasta de log em uso
/// parecia velha e saía inteira. Os logs do sistema (`/var/log`,
/// `/Library/Logs`) pedem administrador e ficam de fora.
final class LogsCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .logs

    static let maxAgeDays = 30

    private let fixedRoots: [String]?

    /// Sem `roots`, as pastas de log do usuário.
    init(roots: [String]? = nil) {
        fixedRoots = roots
    }

    private func roots() -> [String] {
        if let fixedRoots { return fixedRoots }
        var roots = ["~/Library/Logs", "~/Library/Application Support/CrashReporter"].map(fileHelper.expandPath)
        // Sem Acesso Total ao Disco, listar `~/Library/Containers/*` abre um
        // diálogo de permissão por contêiner (centenas).
        if PermissionsHelper.hasFullDiskAccessCached() {
            roots += SystemDataCleaningService.expandGlob(fileHelper.expandPath("~/Library/Containers/*/Data/Library/Logs"))
        }
        return roots
    }

    struct LogFile: Equatable {
        let path: String
        let size: Int64
        /// A pasta (ou o arquivo solto) logo abaixo da raiz, para agrupar na tela.
        let group: String
    }

    /// Os arquivos de `roots` sem modificação há mais de `maxAgeDays`.
    static func oldLogFiles(in roots: [String], now: Date = Date()) -> [LogFile] {
        let cutoff = now.addingTimeInterval(-Double(maxAgeDays) * 86400)
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .totalFileAllocatedSizeKey]
        var files: [LogFile] = []
        for root in roots {
            let base = URL(fileURLWithPath: root).standardizedFileURL.path
            guard let enumerator = FileManager.default.enumerator(
                at: URL(fileURLWithPath: base), includingPropertiesForKeys: keys
            ) else { continue }
            while let url = enumerator.nextObject() as? URL {
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                      let modified = values.contentModificationDate, modified < cutoff else { continue }
                let first = url.standardizedFileURL.path.dropFirst(base.count + 1).split(separator: "/").first.map(String.init) ?? ""
                files.append(LogFile(
                    path: url.path,
                    size: Int64(values.totalFileAllocatedSize ?? 0),
                    group: (base as NSString).appendingPathComponent(first)
                ))
            }
        }
        return files
    }

    func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        progress?(String(localized: "Scanning \(category.displayName)…"))
        let roots = roots()
        let files = await runBlocking { Self.oldLogFiles(in: roots) }
        var groups: [String: Int64] = [:]
        for file in files { groups[file.group, default: 0] += file.size }
        groups = groups.filter { $0.value > 0 }
        return ScanResult(
            category: category,
            estimatedSize: groups.values.reduce(0, +),
            itemCount: files.count,
            items: groups.sorted { $0.value > $1.value }.prefix(25)
                .map { "\(($0.key as NSString).lastPathComponent): \(fileHelper.formatBytes($0.value))" },
            pathSizes: groups
        )
    }

    func clean() async -> CleaningResult {
        let startTime = Date()
        let roots = roots()
        let (bytes, removed, failed): (Int64, Int, Int) = await runBlocking {
            var bytes: Int64 = 0
            var removed = 0
            var failed = 0
            for file in Self.oldLogFiles(in: roots) {
                if (try? FileManager.default.removeItem(atPath: file.path)) != nil {
                    bytes += file.size
                    removed += 1
                } else {
                    failed += 1
                }
            }
            return (bytes, removed, failed)
        }
        return CleaningResult(
            category: category,
            bytesRemoved: bytes,
            filesRemoved: removed,
            errors: failed > 0 ? [String(localized: "Could not remove \(failed) log files")] : [],
            executionTime: Date().timeIntervalSince(startTime),
            success: failed == 0
        )
    }
}
