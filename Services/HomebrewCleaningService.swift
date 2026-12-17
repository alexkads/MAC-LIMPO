import Foundation

/// Homebrew: cache de downloads (Lixeira), `brew cleanup --prune=all` (versões
/// antigas no Cellar, downloads velhos, links quebrados) e `brew autoremove`
/// (dependências que nenhuma fórmula usa mais). Ferramentas grandes que você
/// instalou e das quais nada depende são só listadas — removê-las é decisão sua.
final class HomebrewCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .homebrew

    private let cache = PathBasedCleaningService(category: .homebrew, targets: [
        CleanTarget("~/Library/Caches/Homebrew", label: "Homebrew cache")
    ])

    /// Fórmulas pedidas por você a partir deste tamanho entram na lista informativa.
    private static let largeLeafThreshold: Int64 = 300 * 1024 * 1024
    private static let environment = "HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_INSTALL_CLEANUP=1"

    // MARK: - Parsing (testável)

    /// "This operation would free approximately 1.2GB of disk space." → bytes.
    /// O Homebrew usa unidades binárias com sufixo curto (KB, MB, GB).
    static func freedBytes(fromCleanupOutput output: String) -> Int64 {
        guard let range = output.range(of: #"free approximately ([0-9.]+)\s*([KMGT]?B)"#, options: .regularExpression)
        else { return 0 }
        let match = String(output[range])
        let parts = match.replacingOccurrences(of: "free approximately", with: "")
            .trimmingCharacters(in: .whitespaces)
        let number = Double(parts.prefix { $0.isNumber || $0 == "." }) ?? 0
        let unit = parts.drop { $0.isNumber || $0 == "." }.trimmingCharacters(in: .whitespaces)
        let multiplier: Double = switch unit {
        case "KB": 1024
        case "MB": 1024 * 1024
        case "GB": 1024 * 1024 * 1024
        case "TB": 1024 * 1024 * 1024 * 1024
        default: 1
        }
        return Int64(number * multiplier)
    }

    /// Links quebrados que o `cleanup` removeria ("Would remove (broken link): …").
    static func brokenLinks(fromCleanupOutput output: String) -> [String] {
        output.split(whereSeparator: \.isNewline)
            .filter { $0.contains("(broken link)") }
            .compactMap { $0.split(separator: ":", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) } }
            .map { ($0 as NSString).lastPathComponent }
    }

    /// Fórmulas que o `autoremove -n` removeria (as linhas depois do cabeçalho "==>").
    static func autoremovable(fromOutput output: String) -> [String] {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let header = lines.firstIndex(where: { $0.hasPrefix("==>") }) else { return [] }
        return lines[(header + 1)...].filter { !$0.isEmpty && !$0.hasPrefix("==>") }
    }

    // MARK: - Inventário

    private var hasBrew: Bool { shell.checkCommandExists("brew") }

    private func brew(_ arguments: String, timeout: TimeInterval = 120) -> (output: String, error: String, exitCode: Int32) {
        shell.execute("\(Self.environment) brew \(arguments)", timeout: timeout)
    }

    private func cellar() -> String? {
        let result = brew("--cellar", timeout: 30)
        let path = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.exitCode == 0 && !path.isEmpty ? path : nil
    }

    // MARK: - Scan

    func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        // Tudo o que não depende de nada roda ao mesmo tempo: os caches do
        // Homebrew, as simulações do `brew cleanup`/`autoremove`, a lista de
        // fórmulas e o Cellar. Em série eram ~16–20 s na primeira verificação.
        async let cachedScan = cache.scan(progress: progress)
        guard await runBlocking({ self.hasBrew }) else {
            let cached = await cachedScan
            return ScanResult(category: category, estimatedSize: cached.estimatedSize, itemCount: cached.items.count,
                              items: cached.items, pathSizes: cached.pathSizes)
        }
        progress?(String(localized: "Checking Homebrew…"))
        async let cleanupOutput = runBlocking { self.brew("cleanup --prune=all -n", timeout: 300).output }
        async let orphanNames = runBlocking { Self.autoremovable(fromOutput: self.brew("autoremove -n", timeout: 120).output) }
        async let leafNames = runBlocking {
            self.brew("leaves --installed-on-request", timeout: 60).output.split(whereSeparator: \.isNewline).map(String.init)
        }
        async let cellarPath = runBlocking { self.cellar() }

        let cached = await cachedScan
        var items = cached.items
        var estimated = cached.estimatedSize

        let cleanup = await cleanupOutput
        let cleanupBytes = Self.freedBytes(fromCleanupOutput: cleanup)
        if cleanupBytes > 0 {
            items.append("Old versions and downloads (brew cleanup): \(fileHelper.formatBytes(cleanupBytes))")
            estimated += cleanupBytes
        }
        let links = Self.brokenLinks(fromCleanupOutput: cleanup)
        if !links.isEmpty {
            items.append("\(links.count) broken links: \(links.joined(separator: ", "))")
        }

        let orphans = await orphanNames
        let leaves = await leafNames
        if let cellar = await cellarPath {
            progress?(String(localized: "Measuring Homebrew formulae…"))
            // Um lote só: as fórmulas se espalham pelos núcleos do DirectorySizer.
            let path = { (name: String) in (cellar as NSString).appendingPathComponent(name) }
            let sizes = await fileHelper.sizesOfDirectoriesAsync(atPaths: Array(Set(orphans + leaves)).map(path))
            if !orphans.isEmpty {
                let bytes = orphans.reduce(Int64(0)) { $0 + (sizes[path($1)] ?? 0) }
                items.append("\(orphans.count) unneeded dependencies (brew autoremove): \(fileHelper.formatBytes(bytes))")
                estimated += bytes
            }
            let large = leaves.compactMap { name -> (name: String, size: Int64)? in
                let size = sizes[path(name)] ?? 0
                return size >= Self.largeLeafThreshold ? (name, size) : nil
            }.sorted { $0.size > $1.size }
            if !large.isEmpty {
                items.append("ℹ︎ Large tools you installed that nothing depends on — kept; remove the ones you don't use:")
                for leaf in large {
                    items.append("    brew uninstall \(leaf.name)  (\(fileHelper.formatBytes(leaf.size)))")
                }
            }
        }

        return ScanResult(category: category, estimatedSize: estimated, itemCount: items.count, items: items, pathSizes: cached.pathSizes)
    }


    // MARK: - Clean

    func clean() async -> CleaningResult {
        let startTime = Date()
        let cached = await cache.clean()
        var bytesRemoved = cached.bytesRemoved
        var filesRemoved = cached.filesRemoved
        var errors = cached.errors

        guard await runBlocking({ self.hasBrew }) else {
            return CleaningResult(category: category, bytesRemoved: bytesRemoved, filesRemoved: filesRemoved,
                                  errors: errors, executionTime: Date().timeIntervalSince(startTime), success: errors.isEmpty)
        }

        // O próprio cleanup diz quanto vai liberar; medir o Cellar inteiro antes
        // e depois custaria mais que a limpeza.
        let preview = await runBlocking { self.brew("cleanup --prune=all -n", timeout: 300).output }
        let cleanup = await runBlocking { self.brew("cleanup --prune=all", timeout: 900) }
        if cleanup.exitCode == 0 {
            bytesRemoved += Self.freedBytes(fromCleanupOutput: preview)
            filesRemoved += preview.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("Would remove") }.count
        } else {
            errors.append(String(localized: "brew cleanup failed: \(String(cleanup.error.prefix(200)))"))
        }

        let orphans = await runBlocking { Self.autoremovable(fromOutput: self.brew("autoremove -n", timeout: 120).output) }
        if !orphans.isEmpty {
            let cellar = await runBlocking { self.cellar() }
            let bytes = orphans.reduce(Int64(0)) { total, name in
                total + (cellar.map { fileHelper.sizeOfDirectory(atPath: ($0 as NSString).appendingPathComponent(name)) } ?? 0)
            }
            let removal = await runBlocking { self.brew("autoremove", timeout: 600) }
            if removal.exitCode == 0 {
                bytesRemoved += bytes
                filesRemoved += orphans.count
            } else {
                errors.append(String(localized: "brew autoremove failed: \(String(removal.error.prefix(200)))"))
            }
        }

        logger.log("Homebrew: \(fileHelper.formatBytes(bytesRemoved)) liberados", level: .info)
        return CleaningResult(category: category, bytesRemoved: bytesRemoved, filesRemoved: filesRemoved,
                              errors: errors, executionTime: Date().timeIntervalSince(startTime), success: errors.isEmpty)
    }
}
