import Foundation

struct CleaningResult {
    var category: CleaningCategory
    var bytesRemoved: Int64
    var filesRemoved: Int
    var errors: [String]
    var executionTime: TimeInterval
    var success: Bool

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: bytesRemoved, countStyle: .file)
    }

    init(
        category: CleaningCategory,
        bytesRemoved: Int64 = 0,
        filesRemoved: Int = 0,
        errors: [String] = [],
        executionTime: TimeInterval = 0,
        success: Bool = true
    ) {
        self.category = category
        self.bytesRemoved = bytesRemoved
        self.filesRemoved = filesRemoved
        self.errors = errors
        self.executionTime = executionTime
        self.success = success
    }
}

/// Um item que a pessoa marca um a um (um emulador do Android).
struct CleaningChoice: Identifiable, Equatable, Sendable {
    /// Caminho do item, ou outro identificador do serviço ("runtime:…").
    let id: String
    let name: String
    let detail: String
    let size: Int64
    /// Por que não pode ser marcado agora; nil = pode.
    let blockedReason: String?
}

struct ScanResult {
    var category: CleaningCategory
    var estimatedSize: Int64
    var itemCount: Int
    var items: [String]

    /// Medições concretas incluídas na estimativa. Valores vindos de ferramentas
    /// (Docker/brew) permanecem no restante sem caminho, sem estimativas inventadas.
    var pathSizes: [String: Int64] = [:]

    /// O que a categoria achou mas deixa de fora de propósito (fora do total),
    /// uma linha por item com o motivo. Mostrado na dica da categoria.
    var keptSize: Int64 = 0
    var keptItems: [String] = []

    /// Os itens a escolher, nas categorias com `requiresItemChoice`.
    var choices: [CleaningChoice] = []

    /// Guarda `paths` (caminho → tamanho) como em uso, com o nome de quem usa.
    mutating func keepInUse(_ paths: [String: Int64], activity: Activity) {
        for (path, size) in paths.sorted(by: { $0.value > $1.value }) where size > 0 {
            let name = (path as NSString).abbreviatingWithTildeInPath
            let text = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
            keptSize += size
            keptItems.append(String(localized: "\(name) (\(text)) — in use by \(activity.user(of: path) ?? "?")"))
        }
    }

    /// O resultado só com as escolhas de `ids` que podem sair.
    func limited(to ids: Set<String>) -> ScanResult {
        let chosen = choices.filter { ids.contains($0.id) && $0.blockedReason == nil }
        return ScanResult(
            category: category,
            estimatedSize: chosen.reduce(0) { $0 + $1.size },
            itemCount: chosen.count,
            items: chosen.map(\.name),
            pathSizes: Dictionary(chosen.filter { $0.id.hasPrefix("/") }.map { ($0.id, $0.size) }, uniquingKeysWith: max)
        )
    }

    /// "75 GB kept" para a linha da categoria; nil se nada ficou de fora.
    var keptSummary: String? {
        keptSize > 0 ? String(localized: "\(ByteCountFormatter.string(fromByteCount: keptSize, countStyle: .file)) kept") : nil
    }

    /// Dica da categoria: a descrição e, se houver, o que ficou de fora.
    /// Mostra os `limit` primeiros (em ordem de tamanho) e resume o resto.
    func helpText(description: String, limit: Int = 12) -> String {
        guard !keptItems.isEmpty else { return description }
        var lines = keptItems.prefix(limit).map { "• " + $0 }
        if keptItems.count > limit {
            lines.append(String(localized: "…and \(keptItems.count - limit) more"))
        }
        return description + "\n\n" + String(localized: "Kept, not counted in the total:") + "\n"
            + lines.joined(separator: "\n")
    }

    init(
        category: CleaningCategory,
        estimatedSize: Int64,
        itemCount: Int,
        items: [String],
        pathSizes: [String: Int64] = [:]
    ) {
        self.category = category
        self.itemCount = itemCount
        self.items = items
        var normalized: [String: Int64] = [:]
        for (path, size) in pathSizes {
            let canonical = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
            normalized[canonical] = max(normalized[canonical] ?? 0, size)
        }
        self.pathSizes = normalized
        self.estimatedSize = max(0, estimatedSize - pathSizes.values.reduce(0, +)) + Self.uniquePathSize(normalized)
    }

    static func containsPath(_ path: String, in parent: String) -> Bool {
        path == parent || path.hasPrefix(parent == "/" ? "/" : parent + "/")
    }

    static func uniquePathSize(_ sizes: [String: Int64]) -> Int64 {
        var roots: [String] = []
        var total: Int64 = 0
        for path in sizes.keys.sorted(by: { $0.count == $1.count ? $0 < $1 : $0.count < $1.count }) {
            guard let size = sizes[path], size > 0,
                  !roots.contains(where: { containsPath(path, in: $0) }) else { continue }
            roots.append(path)
            total += size
        }
        return total
    }

    /// União dos caminhos: pai e filho (ou o mesmo cache em duas categorias)
    /// contribuem uma vez. Não altera a estimativa individual de cada card.
    static func totalEstimatedSize(_ results: [ScanResult]) -> Int64 {
        var sizes: [String: Int64] = [:]
        var remainder: Int64 = 0
        for result in results {
            remainder += max(0, result.estimatedSize - uniquePathSize(result.pathSizes))
            for (path, size) in result.pathSizes {
                sizes[path] = max(sizes[path] ?? 0, size)
            }
        }
        return remainder + uniquePathSize(sizes)
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: estimatedSize, countStyle: .file)
    }
}
