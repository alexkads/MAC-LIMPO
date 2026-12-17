// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation

/// Categoria "Seus jobs": os jobs com acesso pelo popover entram no scan e na
/// Revisão como as outras categorias. Cada job é uma linha nos itens.
final class JobsCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .customJobs
    private let store: JobStore
    private let runner: JobRunner

    init(store: JobStore = JobStore(), runner: JobRunner = JobRunner()) {
        self.store = store
        self.runner = runner
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var permanent = false

    /// Algum job da categoria apaga de vez ou roda comando? (A Revisão mostra
    /// "Sai de vez".) Atualizado a cada scan.
    static var removalHint: RemovalMethod {
        lock.lock()
        defer { lock.unlock() }
        return permanent ? .permanent : .trash
    }

    private static func updateHint(_ jobs: [CleaningJob]) {
        lock.lock()
        permanent = jobs.contains { $0.removal != .trash }
        lock.unlock()
    }

    func popoverJobs() -> [CleaningJob] {
        store.jobs().filter(\.access.popover)
    }

    func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        store.installMigratedTemplates()
        let jobs = popoverJobs()
        Self.updateHint(jobs)
        progress?(String(localized: "Measuring \(jobs.count) jobs…"))
        var items: [String] = []
        var sizes: [String: Int64] = [:]
        var kept: [String] = []
        for job in jobs {
            let preview = await runner.preview(job)
            if let blocked = preview.blocked {
                kept.append("\(job.name) — \(blocked)")
                continue
            }
            guard preview.total > 0 else { continue }
            items.append("\(job.name): \(fileHelper.formatBytes(preview.total))")
            for item in preview.items { sizes[item.path] = max(sizes[item.path] ?? 0, item.size) }
        }
        var result = ScanResult(category: category, estimatedSize: ScanResult.uniquePathSize(sizes),
                                itemCount: items.count, items: items, pathSizes: sizes)
        result.keptItems = kept
        return result
    }

    func clean() async -> CleaningResult {
        let started = Date()
        var freed: Int64 = 0
        var removed = 0
        var errors: [String] = []
        for job in popoverJobs() {
            let result = await runner.run(job)
            store.record(result, jobID: job.id, by: "you")
            freed += result.bytesRemoved
            removed += result.filesRemoved
            errors += result.errors
        }
        return CleaningResult(category: category, bytesRemoved: freed, filesRemoved: removed, errors: errors,
                              executionTime: Date().timeIntervalSince(started), success: errors.isEmpty)
    }
}
