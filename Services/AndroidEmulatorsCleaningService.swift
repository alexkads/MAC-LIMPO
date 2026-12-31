// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation

/// Os emuladores do Android, um a um. Guardam apps, contas e dados que não
/// voltam: ficam fora do Clean All, do MCP e dos Atalhos (`requiresItemChoice`),
/// e só saem os que a pessoa marcou, sempre para o Lixo — sem Lixo, não saem.
/// Emulador ligado não se toca.
final class AndroidEmulatorsCleaningService: BaseCleaningService, ItemChoosingService, @unchecked Sendable {
    let category: CleaningCategory = .androidEmulators

    private let fixedEnvironment: AndroidEnvironment?
    private let processes: @Sendable () -> [RunningProcess]?
    private let trash: @Sendable (String) -> Bool

    init(environment: AndroidEnvironment? = nil,
         processes: @escaping @Sendable () -> [RunningProcess]? = RunningProcess.all,
         trash: @escaping @Sendable (String) -> Bool = { FileSystemHelper.shared.trashItem(atPath: $0) }) {
        fixedEnvironment = environment
        self.processes = processes
        self.trash = trash
    }

    private func devices() -> [AndroidVirtualDevice] {
        let environment = fixedEnvironment ?? .current()
        return (AndroidVirtualDevice.all(in: environment.avdHomes, sdk: environment.sdk) ?? [])
            .filter { fileHelper.fileExists(atPath: $0.path) }
    }

    func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        progress?(String(localized: "Scanning \(category.displayName)…"))
        let devices = devices()
        let processes = devices.isEmpty ? [] : processes()
        let sizes = await fileHelper.sizesOfDirectoriesAsync(atPaths: devices.map(\.path))
        let labels = devices.map(\.displayName)
        let choices = devices.map { device in
            // Um emulador clonado repete o nome de exibição: o do `-avd` desempata.
            let repeated = labels.filter { $0 == device.displayName }.count > 1
            return CleaningChoice(
                id: device.path,
                name: repeated ? "\(device.displayName) (\(device.name))" : device.displayName,
                detail: Self.detail(of: device),
                size: sizes[device.path] ?? 0,
                blockedReason: device.isRunning(processes: processes) ? String(localized: "Running now: close it first") : nil
            )
        }.sorted { $0.size > $1.size }

        let free = choices.filter { $0.blockedReason == nil }
        let blocked = choices.filter { $0.blockedReason != nil }
        var result = ScanResult(
            category: category,
            estimatedSize: free.reduce(0) { $0 + $1.size },
            itemCount: free.count,
            items: free.map { "\($0.name) · \($0.detail) (\(fileHelper.formatBytes($0.size)))" },
            pathSizes: Dictionary(free.map { ($0.id, $0.size) }, uniquingKeysWith: max)
        )
        result.choices = choices
        result.keptSize = blocked.reduce(0) { $0 + $1.size }
        result.keptItems = blocked.map { "\($0.name) (\(fileHelper.formatBytes($0.size))) — \($0.blockedReason ?? "")" }
        return result
    }

    static func detail(of device: AndroidVirtualDevice) -> String {
        var parts: [String] = []
        if let level = device.apiLevel { parts.append(AndroidVirtualDevice.androidVersion(apiLevel: level)) }
        if let date = device.lastUsed {
            let when = date.formatted(.relative(presentation: .named))
            parts.append(String(localized: "used \(when)"))
        }
        return parts.joined(separator: " · ")
    }

    /// Sem escolha não sai nada: é o que protege os emuladores de qualquer
    /// caminho que limpe a categoria inteira.
    func clean() async -> CleaningResult {
        CleaningResult(category: category, errors: [String(localized: "Choose which emulators to remove.")], success: false)
    }

    func clean(only ids: Set<String>) async -> CleaningResult {
        guard !ids.isEmpty else { return await clean() }
        let startTime = Date()
        var bytesRemoved: Int64 = 0
        var filesRemoved = 0
        var errors: [String] = []

        for device in devices() where ids.contains(device.path) {
            let size = await fileHelper.sizeOfDirectoryAsync(atPath: device.path)
            // Conferido na hora: ele pode ter sido ligado depois do scan.
            guard !device.isRunning(processes: processes()) else {
                errors.append(String(localized: "\(device.displayName) is running: close it first."))
                continue
            }
            guard trash(device.path) else {
                errors.append(String(localized: "Could not move \(device.displayName) to the Trash."))
                continue
            }
            bytesRemoved += size
            filesRemoved += 1
            // O .ini vai junto: sozinho, o Android Studio mostra um emulador quebrado.
            if let ini = device.iniPath, !trash(ini) {
                errors.append(String(localized: "Could not move \((ini as NSString).lastPathComponent) to the Trash."))
            }
            logger.log("Emulador movido para a Lixeira: \(device.path)", level: .info)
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
