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

struct ScanResult {
    var category: CleaningCategory
    var estimatedSize: Int64
    var itemCount: Int
    var items: [String]

    /// Medições concretas incluídas na estimativa. Valores vindos de ferramentas
    /// (Docker/brew) permanecem no restante sem caminho, sem estimativas inventadas.
    var pathSizes: [String: Int64] = [:]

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
