// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation

/// Cache do Gradle (`~/.gradle`) e o de build do Android (`~/.android`): tudo
/// é baixado ou compilado de novo na próxima compilação. A remoção é definitiva
/// — na Lixeira não liberaria espaço. Das distribuições do wrapper ficam as duas
/// usadas por último.
///
/// Com qualquer processo do Gradle no ar (daemon parado incluído, que mantém os
/// índices abertos) nada é tocado: apagar o cache embaixo dele quebra o build.
final class GradleCacheCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .gradleCache

    static let distributionsToKeep = 2

    private let fixedEnvironment: AndroidEnvironment?
    private let commands: @Sendable () -> [String]?

    /// Sem `environment`, resolve o deste Mac a cada scan.
    init(environment: AndroidEnvironment? = nil,
         commands: @escaping @Sendable () -> [String]? = RunningProcesses.commands) {
        fixedEnvironment = environment
        self.commands = commands
    }

    private func environment() -> AndroidEnvironment { fixedEnvironment ?? .current() }

    /// O que o scan soma e o `clean` remove — a mesma lista para os dois.
    func targets(in environment: AndroidEnvironment) -> [(label: String, path: String)] {
        func gradle(_ path: String) -> String { (environment.gradleHome as NSString).appendingPathComponent(path) }
        func android(_ path: String) -> String { (environment.userHome as NSString).appendingPathComponent(path) }
        let fixed = [
            ("Gradle caches", gradle("caches")),
            ("Gradle daemon", gradle("daemon")),
            ("Gradle temp", gradle(".tmp")),
            ("Android build cache", android("build-cache")),
            ("Android cache", android("cache"))
        ]
        let old = Self.oldDistributions(atPath: gradle("wrapper/dists"))
            .map { (($0 as NSString).lastPathComponent, $0) }
        return (fixed + old).filter { fileHelper.fileExists(atPath: $0.1) }.map { (label: $0.0, path: $0.1) }
    }

    /// Distribuições do wrapper, menos as `distributionsToKeep` mais recentes.
    static func oldDistributions(atPath dists: String) -> [String] {
        let fm = FileManager.default
        let found = ((try? fm.contentsOfDirectory(atPath: dists)) ?? []).compactMap { name -> (path: String, date: Date)? in
            let path = (dists as NSString).appendingPathComponent(name)
            // Só pastas: o CACHEDIR.TAG que o Gradle deixa ali não é uma distribuição.
            guard let attributes = try? fm.attributesOfItem(atPath: path),
                  attributes[.type] as? FileAttributeType == .typeDirectory,
                  let date = attributes[.modificationDate] as? Date else { return nil }
            return (path, date)
        }
        return found.sorted { $0.date == $1.date ? $0.path > $1.path : $0.date > $1.date }
            .dropFirst(distributionsToKeep).map(\.path)
    }

    /// Há um processo do Gradle (cliente, daemon, worker ou o daemon do Kotlin,
    /// que roda de dentro do cache)? Só conta processo Java: um editor com um
    /// `build.gradle` aberto não segura nada.
    static func isGradleRunning(commands: [String]?, gradleHome: String) -> Bool {
        guard let commands else { return true }
        return commands.contains { command in
            guard command.contains("/bin/java ") || command.hasPrefix("java ") else { return false }
            return command.contains("org.gradle.") || command.contains("gradle-wrapper.jar")
                || command.contains(gradleHome + "/")
        }
    }

    func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        progress?(String(localized: "Scanning \(category.displayName)…"))
        let environment = environment()
        let targets = targets(in: environment)
        let sizes = await fileHelper.sizesOfDirectoriesAsync(atPaths: targets.map(\.path))
        let measured = targets.map { (label: $0.label, path: $0.path, size: sizes[$0.path] ?? 0) }
            .filter { $0.size > 0 }
            .sorted { $0.size > $1.size }
        let lines = measured.map { "\($0.label) (\(fileHelper.formatBytes($0.size)))" }
        let total = measured.reduce(Int64(0)) { $0 + $1.size }

        guard !Self.isGradleRunning(commands: commands(), gradleHome: environment.gradleHome) else {
            var result = ScanResult(category: category, estimatedSize: 0, itemCount: 0, items: [])
            result.keptSize = total
            result.keptItems = lines.map { String(localized: "\($0) — Gradle is running") }
            return result
        }
        return ScanResult(
            category: category,
            estimatedSize: total,
            itemCount: measured.count,
            items: lines,
            pathSizes: Dictionary(measured.map { ($0.path, $0.size) }, uniquingKeysWith: max)
        )
    }

    func clean() async -> CleaningResult {
        let startTime = Date()
        var bytesRemoved: Int64 = 0
        var filesRemoved = 0
        var errors: [String] = []
        let environment = environment()

        for target in targets(in: environment) {
            let size = await fileHelper.sizeOfDirectoryAsync(atPath: target.path)
            // Conferido a cada pasta: um build pode começar no meio da limpeza.
            guard !Self.isGradleRunning(commands: commands(), gradleHome: environment.gradleHome) else {
                errors.append(String(localized: "Gradle is running: its cache was left alone."))
                break
            }
            do {
                try fileHelper.removeItem(atPath: target.path)
                bytesRemoved += size
                filesRemoved += 1
                logger.log("Removido do Gradle: \(target.path) (\(fileHelper.formatBytes(size)))", level: .info)
            } catch {
                errors.append(String(localized: "Failed to clean \(target.path)"))
                logger.log("Falha ao remover \(target.path): \(error.localizedDescription)", level: .error)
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
