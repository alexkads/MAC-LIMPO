import Foundation

class DevPackagesCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .devPackages

    private let cachePaths = [
        ("npm", "~/.npm"),
        ("pip", "~/Library/Caches/pip"),
        ("Homebrew", "~/Library/Caches/Homebrew"),
        ("Cargo", "~/.cargo/registry/cache"),
        ("CocoaPods", "~/Library/Caches/CocoaPods"),
        ("Yarn", "~/Library/Caches/Yarn"),
        // Yarn 2+ (Berry) guarda o cache global aqui, fora de ~/Library/Caches
        ("Yarn Berry", "~/.yarn/berry/cache"),
        ("Gradle", "~/.gradle/caches"),
        ("Gradle temp", "~/.gradle/.tmp"),
        ("Go Build", "~/Library/Caches/go-build"),
        ("TypeScript", "~/Library/Caches/typescript"),
        ("Postman Updates", "~/Library/Caches/com.postmanlabs.mac.ShipIt"),
        ("Detox", "~/Library/Detox")
    ]

    func scan(progress _: (@Sendable (String) -> Void)?) async -> ScanResult {
        // Mede todos os caches em paralelo (o duGate global limita os `du`
        // simultâneos); preserva a ordem original via índice.
        let measured: [(index: Int, name: String, size: Int64)] = await withTaskGroup(
            of: (Int, String, Int64).self
        ) { group in
            for (index, entry) in cachePaths.enumerated() {
                let expandedPath = fileHelper.expandPath(entry.1)
                guard fileHelper.fileExists(atPath: expandedPath) else { continue }
                group.addTask {
                    await (index, entry.0, self.fileHelper.sizeOfDirectoryAsync(atPath: expandedPath))
                }
            }
            var results: [(Int, String, Int64)] = []
            for await result in group {
                results.append(result)
            }
            return results.sorted { $0.0 < $1.0 }
        }

        var totalSize: Int64 = 0
        var items: [String] = []
        var pathSizes: [String: Int64] = [:]
        for entry in measured where entry.size > 0 {
            totalSize += entry.size
            pathSizes[fileHelper.expandPath(cachePaths[entry.index].1)] = entry.size
            items.append("\(entry.name): \(fileHelper.formatBytes(entry.size))")
        }

        return ScanResult(
            category: category,
            estimatedSize: totalSize,
            itemCount: items.count,
            items: items,
            pathSizes: pathSizes
        )
    }

    func clean() async -> CleaningResult {
        let startTime = Date()
        var bytesRemoved: Int64 = 0
        var filesRemoved = 0
        var errors: [String] = []

        for (name, path) in cachePaths {
            let expandedPath = fileHelper.expandPath(path)
            if fileHelper.fileExists(atPath: expandedPath) {
                let sizeBeforeRemoval = await fileHelper.sizeOfDirectoryAsync(atPath: expandedPath)
                let fileCount = fileHelper.countFiles(inDirectory: expandedPath)

                do {
                    try fileHelper.removeItem(atPath: expandedPath)
                    bytesRemoved += sizeBeforeRemoval
                    filesRemoved += fileCount
                } catch {
                    errors.append(String(localized: "Failed to clean \(name): \(error.localizedDescription)"))
                }
            }
        }

        // Limpa npm cache via comando
        if shell.checkCommandExists("npm") {
            let npmResult = await shell.executeAsync("npm cache clean --force")
            if npmResult.exitCode != 0 {
                errors.append(String(localized: "npm cache clean failed: \(npmResult.error)"))
            }
        }

        // Limpa Yarn cache via comando
        if shell.checkCommandExists("yarn") {
            let yarnResult = await shell.executeAsync("yarn cache clean")
            if yarnResult.exitCode != 0 {
                errors.append(String(localized: "yarn cache clean failed: \(yarnResult.error)"))
            }
        }

        // Limpa Go cache via comando
        if shell.checkCommandExists("go") {
            let goResult = await shell.executeAsync("go clean -cache -modcache")
            if goResult.exitCode != 0 {
                errors.append(String(localized: "go clean failed: \(goResult.error)"))
            }
        }

        // Limpa Homebrew
        if shell.checkCommandExists("brew") {
            let brewResult = await shell.executeAsync("brew cleanup -s")
            if brewResult.exitCode == 0 {
                // Tenta extrair bytes removidos do output
                let lines = brewResult.output.components(separatedBy: "\n")
                for line in lines {
                    if line.contains("freed") || line.contains("removed") {
                        // Adiciona aos removidos
                        filesRemoved += 1
                    }
                }
            }
        }

        let executionTime = Date().timeIntervalSince(startTime)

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
