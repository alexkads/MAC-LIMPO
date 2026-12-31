import Foundation

class DevPackagesCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .devPackages

    private let cachePaths = [
        ("npm", "~/.npm/_cacache"),
        ("npm logs", "~/.npm/_logs"),
        ("pip", "~/Library/Caches/pip"),
        ("Homebrew", "~/Library/Caches/Homebrew"),
        ("Cargo", "~/.cargo/registry/cache"),
        ("CocoaPods", "~/Library/Caches/CocoaPods"),
        ("Yarn", "~/Library/Caches/Yarn"),
        // Yarn 2+ (Berry) guarda o cache global aqui, fora de ~/Library/Caches
        ("Yarn Berry", "~/.yarn/berry/cache"),
        ("Go Build", "~/Library/Caches/go-build"),
        ("TypeScript", "~/Library/Caches/typescript"),
        ("Postman Updates", "~/Library/Caches/com.postmanlabs.mac.ShipIt")
    ]

    private let activity: @Sendable () -> Activity

    init(activity: @escaping @Sendable () -> Activity = Activity.current) {
        self.activity = activity
    }

    /// As pastas do cache mais cada pacote do `npx`, um a um: servidores MCP
    /// rodam de lá e ficam enquanto estiverem abertos.
    private func paths() -> [(name: String, path: String)] {
        let npx = fileHelper.expandPath("~/.npm/_npx")
        return (cachePaths.map { ($0.0, fileHelper.expandPath($0.1)) }
            + fileHelper.contentsOfDirectory(atPath: npx).map { ("npx", (npx as NSString).appendingPathComponent($0)) })
            .filter { fileHelper.fileExists(atPath: $0.1) }
            .map { (name: $0.0, path: $0.1) }
    }

    func scan(progress _: (@Sendable (String) -> Void)?) async -> ScanResult {
        let activity = activity()
        let paths = paths()
        let sizes = await fileHelper.sizesOfDirectoriesAsync(atPaths: paths.map(\.path))
        let busy = sizes.filter { activity.user(of: $0.key) != nil }
        let free = sizes.filter { busy[$0.key] == nil && $0.value > 0 }
        var totals: [(name: String, size: Int64)] = []
        for entry in paths {
            guard let size = free[entry.path] else { continue }
            if let index = totals.firstIndex(where: { $0.name == entry.name }) {
                totals[index].size += size
            } else {
                totals.append((entry.name, size))
            }
        }
        var result = ScanResult(
            category: category,
            estimatedSize: free.values.reduce(0, +),
            itemCount: totals.count,
            items: totals.map { "\($0.name): \(fileHelper.formatBytes($0.size))" },
            pathSizes: free
        )
        result.keepInUse(busy, activity: activity)
        return result
    }

    /// Remove só o que o scan mostrou. Os comandos que rodavam aqui (`yarn cache
    /// clean`, `go clean -modcache`, `brew cleanup`) apagavam mais que o medido e
    /// têm categoria própria.
    func clean() async -> CleaningResult {
        let startTime = Date()
        var bytesRemoved: Int64 = 0
        var filesRemoved = 0
        var errors: [String] = []

        for (name, path) in paths() {
            let size = await fileHelper.sizeOfDirectoryAsync(atPath: path)
            let count = fileHelper.countFiles(inDirectory: path)
            guard activity().user(of: path) == nil else { continue }
            do {
                try fileHelper.removeItem(atPath: path)
                bytesRemoved += size
                filesRemoved += count
            } catch {
                errors.append(String(localized: "Failed to clean \(name): \(error.localizedDescription)"))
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
